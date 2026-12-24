// Command server is the Playhead TV backend entrypoint: open the database,
// apply pending migrations, run the EPG materializer (once at boot, then in
// the background), and serve the REST API and the MCP surface
// (docs/ROADMAP.md Phase 2, internal/mcpserver) alongside a health check.
package main

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	// The zone database is embedded in the binary: a weekly start_time_local
	// resolves to its channel's wall clock whatever the runtime ships. Without
	// it, an image with no /usr/share/zoneinfo makes time.LoadLocation fail and
	// every grid airs in UTC, offset early — silently, until issue #126.
	_ "time/tzdata"

	"github.com/rafaelvieiras/playheadtv/backend/internal/api"
	"github.com/rafaelvieiras/playheadtv/backend/internal/buildinfo"
	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/crypto"
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/imgproxy"
	"github.com/rafaelvieiras/playheadtv/backend/internal/logging"
	"github.com/rafaelvieiras/playheadtv/backend/internal/materializer"
	"github.com/rafaelvieiras/playheadtv/backend/internal/mcpserver"
	"github.com/rafaelvieiras/playheadtv/backend/internal/pluginhost"
	"github.com/rafaelvieiras/playheadtv/backend/internal/pullsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
	"github.com/rafaelvieiras/playheadtv/backend/internal/webui"
	"github.com/rafaelvieiras/playheadtv/backend/migrations"
)

// defaultEPGWindow is how far ahead of "now" the materializer keeps epg_entry
// populated unless PLAYHEADTV_EPG_WINDOW says otherwise. A hosted deployment
// may want longer: clients cache the window locally and can play offline for
// about that long.
const defaultEPGWindow = 48 * time.Hour

// Bounds of an accepted PLAYHEADTV_EPG_WINDOW: below the minimum a client
// could not even ride out a short outage, above the maximum a full
// regeneration and every client download grow without a real use.
const (
	minEPGWindow = time.Hour
	maxEPGWindow = 30 * 24 * time.Hour
)

// epgWindowFromEnv parses PLAYHEADTV_EPG_WINDOW (a Go duration such as "72h"),
// returning the default for an empty, invalid or out-of-bounds value, plus a
// message to log in the latter two cases.
func epgWindowFromEnv(value string) (time.Duration, string) {
	if value == "" {
		return defaultEPGWindow, ""
	}
	d, err := time.ParseDuration(value)
	if err != nil || d < minEPGWindow || d > maxEPGWindow {
		return defaultEPGWindow, "ignoring invalid PLAYHEADTV_EPG_WINDOW " + strconv.Quote(value) +
			" (want a duration between " + minEPGWindow.String() + " and " + maxEPGWindow.String() + ")"
	}
	return d, ""
}

func main() {
	// `server healthcheck` probes the local /healthz (the image has no shell
	// or curl for a container healthcheck to use).
	if len(os.Args) > 1 && os.Args[1] == "healthcheck" {
		if err := runHealthcheck(envOrDefault("PLAYHEADTV_ADDR", ":9394")); err != nil {
			log.Fatal(err)
		}
		return
	}
	// `server reset-password` mints a single-use password reset token (see
	// resetpassword.go); it works beside a running server.
	if len(os.Args) > 1 && os.Args[1] == "reset-password" {
		if err := runResetPassword(os.Args[2:], envOrDefault("PLAYHEADTV_DB_PATH", "./playheadtv.db"), os.Stdout, os.Stderr); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}
	// PLAYHEADTV_LOG_LEVEL (error, warn, info, debug, trace) filters the log;
	// unset, the output is what it always was.
	if note := logging.Setup(os.Getenv(logging.EnvVar), nil); note != "" {
		log.Print(note)
	}
	if err := run(); err != nil {
		log.Fatal(err)
	}
}

func run() error {
	dbPath := envOrDefault("PLAYHEADTV_DB_PATH", "./playheadtv.db")
	addr := envOrDefault("PLAYHEADTV_ADDR", ":9394")
	logging.Infof("playheadtv %s (api %d)", buildinfo.Version, buildinfo.APIVersion)
	if lvl, ok := logging.Configured(); ok {
		logging.Infof("log level: %s (%s)", lvl, logging.EnvVar)
	}

	db, err := storage.Open(dbPath)
	if err != nil {
		return err
	}
	defer db.Close()

	// The encryption key lives next to the database file so a backup of one
	// without the other is an incomplete backup either way — see
	// crypto.LoadOrGenerateKey for what happens on first run.
	keyPath := filepath.Join(filepath.Dir(dbPath), "encryption.key")
	encKey, err := crypto.LoadOrGenerateKey(keyPath)
	if err != nil {
		return err
	}

	// Migrations and the derived-data backfills run synchronously, before the
	// server listens, with their own generous budget: they are one-time
	// upgrade work whose duration grows with the catalog (batched, they take
	// seconds per 50k items, but a very large tenant or a slow disk must not
	// hit the short deadline below and crash-loop). Every step is resumable
	// and idempotent, so even a killed upgrade continues where it stopped.
	// Doing them before listening (rather than in the background) means no
	// request or materializer run ever sees half-filled search_text,
	// overview_norm or genre links.
	upgradeCtx, upgradeCancel := context.WithTimeout(context.Background(), upgradeBudget)
	defer upgradeCancel()
	if err := storage.RunMigrations(upgradeCtx, db, migrations.FS); err != nil {
		return err
	}
	logging.Infof("storage: migrations applied (db=%s)", dbPath)
	if err := catalogsync.BackfillSearchText(upgradeCtx, db); err != nil {
		return err
	}
	if err := catalogsync.BackfillOverviewNorm(upgradeCtx, db); err != nil {
		return err
	}
	// Convert legacy {kind, genres, year_from, year_to} criteria of dynamic
	// blocks and pools into condition trees, holding back (and recording for
	// review) any whose matched set would change.
	if _, err := catalogsync.MigrateLegacyCriteria(upgradeCtx, db); err != nil {
		return err
	}
	// Move the query of every dynamic block, filler pool and criteria item into
	// a collection (owners with identical trees share one), holding back any
	// whose matched set would change. Batched and idempotent like the
	// backfills above; rows still held for review stay held.
	if _, err := catalogsync.MigrateToCollections(upgradeCtx, db); err != nil {
		return err
	}

	// Blocks the list_mode migration switched to repeat while scheduled at
	// fixed times: logged for review (also served by GET /blocks/list-mode-review).
	if err := api.LogListModeReview(upgradeCtx, db); err != nil {
		return err
	}

	// The short deadline covers only the remaining, non-upgrade startup work.
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	// TODO: multi-tenant once Auth exists. Until then every handler in
	// internal/api operates on this one implicit tenant.
	err = db.Exec(ctx,
		"INSERT OR IGNORE INTO tenant (id, name, tier, created_at) VALUES (?, ?, ?, ?)",
		api.DefaultTenantID, "Default", string(domain.TierSelfHosted), time.Now().UnixMilli(),
	)
	if err != nil {
		return err
	}

	// Opt-in dev/debug seed: only fires when both vars are set (never true
	// for a real cloud-sync tenant's environment) and only if the tenant has
	// no app_user yet — see api.SeedAdminUser's doc comment.
	if seedEmail := os.Getenv("PLAYHEADTV_SEED_ADMIN_EMAIL"); seedEmail != "" {
		seedPassword := os.Getenv("PLAYHEADTV_SEED_ADMIN_PASSWORD")
		if seedPassword == "" {
			return errors.New("PLAYHEADTV_SEED_ADMIN_EMAIL is set but PLAYHEADTV_SEED_ADMIN_PASSWORD is not")
		}
		if err := api.SeedAdminUser(ctx, db, seedEmail, seedPassword); err != nil {
			return err
		}
		logging.Warnf("api: PLAYHEADTV_SEED_ADMIN_EMAIL is set — seeded/kept dev admin user %s (never set this in a real deployment)", seedEmail)
	}

	epgWindow, windowWarning := epgWindowFromEnv(os.Getenv("PLAYHEADTV_EPG_WINDOW"))
	if windowWarning != "" {
		logging.Warnf("materializer: %s", windowWarning)
	}
	mat := materializer.New(db, epgWindow)
	// PLAYHEADTV_EPG_FREEZE_MARGIN (a Go duration, e.g. "3h") overrides the
	// default freeze margin; an invalid value is logged and ignored.
	if v := os.Getenv("PLAYHEADTV_EPG_FREEZE_MARGIN"); v != "" {
		if d, err := time.ParseDuration(v); err == nil && d > 0 {
			mat.SetFreezeMargin(d)
		} else {
			logging.Warnf("materializer: ignoring invalid PLAYHEADTV_EPG_FREEZE_MARGIN %q", v)
		}
	}
	// Where programs are cut into segments comes from the stored cut rule sets
	// (docs/ARCHITECTURE.md "Cut points"); without a set nothing is cut.
	mat.SetCutPlanner(materializer.RuleSetCuts(db))
	// No synchronous run at boot: Start below runs one immediately in its own
	// goroutine (with the run's own budget, see materializer.runTimeout) and
	// epg_entry holds the previous materialization on disk, so GET /epg has
	// something to serve before this process even starts. Doing it here instead
	// tied the first pass to the short startup deadline above, which cut it
	// after 30 s and left most channels on the previous run (see #105).
	matCtx, matCancel := context.WithCancel(context.Background())
	defer matCancel()
	mat.Start(matCtx)

	// Unlike mat above, sync is NOT run synchronously here: SyncOne is a
	// real network round trip to a Jellyfin server, which shouldn't be
	// allowed to delay startup on a slow/unreachable one. Start's own
	// goroutine runs the first sweep immediately, just not blocking this
	// function.
	// Plugins (docs/PLUGINS.md): an out-of-process artifact that provides a
	// content source the core does not implement. Installed artifacts live next
	// to the database, like the encryption key, so one backup covers both. With
	// no registry URL configured, nothing is installable and a plugin-backed
	// source simply reports its plugin as missing.
	pluginDir := filepath.Join(filepath.Dir(dbPath), "plugins")
	plugins := pluginhost.New(db, pluginDir, os.Getenv("PLAYHEADTV_PLUGIN_REGISTRY_URL"))
	defer plugins.Close()
	if !plugins.RegistryConfigured() {
		logging.Infof("plugins: no PLAYHEADTV_PLUGIN_REGISTRY_URL configured, plugin installs are disabled")
	}

	sync := pullsync.New(db, encKey, mat, plugins)
	syncCtx, syncCancel := context.WithCancel(context.Background())
	defer syncCancel()
	sync.Start(syncCtx)

	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		w.Write([]byte("ok"))
	})
	mux.HandleFunc("GET /version", api.VersionHandler())
	api.Register(mux, db, mat, sync, encKey, plugins)

	// Rendered cover variants live next to the database, so one backup of that
	// directory still covers everything the server needs to come back. They are
	// disposable: a wipe costs re-encoding, never data.
	imageCacheDir := filepath.Join(filepath.Dir(dbPath), "images")
	if cache, err := imgproxy.Open(imageCacheDir, imageCacheBudget()); err != nil {
		logging.Warnf("server: cover resize cache disabled: %v", err)
	} else {
		api.UseImageCache(cache)
		logging.Infof("server: cover resize cache at %s, budget %d MiB", cache.Dir(), cache.Budget()>>20)
	}
	// MCP surface (docs/ROADMAP.md Phase 2): same db/mat/encKey as the REST
	// API above, mounted at /mcp. It falls into RequireAuth's default
	// session-only branch by exclusion (see internal/mcpserver's package
	// comment) — no auth.go change needed.
	mcpserver.Register(mux, db, mat, encKey)

	webuiDist, err := fs.Sub(webui.FS, "dist")
	if err != nil {
		return err
	}
	// The admin SPA (Phase 3, webui/) is served under /admin/ by the same
	// binary — no separate Node server, no CORS, same origin as the API.
	// isOpenPath in internal/api/auth.go makes GET /admin/* public so the
	// static shell (including the login screen) loads before any session
	// exists; the API calls the SPA makes still go through RequireAuth as
	// usual.
	// no-referrer keeps a reset token carried in the page URL from leaking to
	// anything the page loads or links to.
	mux.Handle("/admin/", noReferrer(http.StripPrefix("/admin/", spaFileServer(webuiDist))))

	allowedOrigins, originWarnings := api.ParseAllowedOrigins(os.Getenv(api.AllowedOriginsEnvVar))
	for _, warning := range originWarnings {
		logging.Warnf("api: %s", warning)
	}
	if len(allowedOrigins) > 0 {
		logging.Infof("api: CORS allowed origins: %s", strings.Join(allowedOrigins, ", "))
	}
	srv := &http.Server{Addr: addr, Handler: api.WithCORS(allowedOrigins, api.RequireAuth(db, mux))}

	serveErr := make(chan error, 1)
	go func() {
		logging.Infof("listening on %s", addr)
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			serveErr <- err
		}
		close(serveErr)
	}()

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)

	select {
	case err := <-serveErr:
		return err
	case <-stop:
		logging.Infof("shutting down")
		matCancel()
		syncCancel()
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		return srv.Shutdown(shutdownCtx)
	}
}

// upgradeBudget bounds the one-time upgrade work at startup (migrations and
// backfills), independent of the short deadline of the rest of startup.
const upgradeBudget = 30 * time.Minute

// imageCacheBudget is how much disk the rendered cover variants may occupy. The
// default holds several thousand posters; a box with a small appdata volume can
// lower it, and 0 turns eviction off.
func imageCacheBudget() int64 {
	raw := os.Getenv("PLAYHEADTV_IMAGE_CACHE_MB")
	if raw == "" {
		return 256 << 20
	}
	mb, err := strconv.Atoi(raw)
	if err != nil || mb < 0 {
		logging.Warnf("server: ignoring invalid PLAYHEADTV_IMAGE_CACHE_MB %q", raw)
		return 256 << 20
	}
	return int64(mb) << 20
}

func envOrDefault(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

// spaFileServer serves fsys (the SPA's dist/ directory, already stripped of
// the /admin/ prefix by the caller) and falls back to index.html for any
// path that doesn't match a real file — so a client-side route like
// /admin/channels still works on a hard reload, and React Router takes over
// from there.
func spaFileServer(fsys fs.FS) http.Handler {
	fileServer := http.FileServer(http.FS(fsys))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		p := strings.TrimPrefix(r.URL.Path, "/")
		if p == "" {
			p = "."
		}
		if _, err := fs.Stat(fsys, p); err != nil {
			r = r.Clone(r.Context())
			r.URL.Path = "/"
		}
		fileServer.ServeHTTP(w, r)
	})
}

// noReferrer sets Referrer-Policy: no-referrer on every response of next.
func noReferrer(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Referrer-Policy", "no-referrer")
		next.ServeHTTP(w, r)
	})
}
