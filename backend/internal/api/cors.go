package api

import (
	"fmt"
	"net/http"
	"net/url"
	"strings"
)

// AllowedOriginsEnvVar names the deployment setting for browser origins that
// may call the API from another origin. It is a comma-separated list of exact
// scheme://host[:port] origins; an empty list keeps the API same-origin only.
const AllowedOriginsEnvVar = "PLAYHEADTV_ALLOWED_ORIGINS"

// corsAllowedMethods is the fixed method list the API uses. It is returned on
// every allowed preflight; the request is still authenticated and routed as
// usual after the browser sends it.
var corsAllowedMethods = []string{
	http.MethodGet,
	http.MethodPost,
	http.MethodPut,
	http.MethodDelete,
	http.MethodOptions,
}

// corsAllowedHeaders are the request headers the browser client sends. The
// bearer token stays the only credential; no cookie header is needed or
// allowed by this list.
var corsAllowedHeaders = []string{
	"Authorization",
	"Content-Type",
	"If-None-Match",
	"Range",
}

// corsExposedHeaders are the response headers the client reads from another
// origin. X-Epg-Revision is included because the client stores the revision
// alongside the cached ETag and guide.
var corsExposedHeaders = []string{
	"ETag",
	"Content-Range",
	"Retry-After",
	"X-Epg-Revision",
}

// ParseAllowedOrigins parses PLAYHEADTV_ALLOWED_ORIGINS into canonical
// origins. Wildcards, paths other than an optional trailing slash, query
// strings, fragments and credentials are rejected and reported as warnings;
// they are never treated as an allowed origin.
func ParseAllowedOrigins(raw string) (origins []string, warnings []string) {
	if strings.TrimSpace(raw) == "" {
		return nil, nil
	}
	seen := map[string]bool{}
	for _, part := range strings.Split(raw, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		origin, err := normalizeAllowedOrigin(part)
		if err != nil {
			warnings = append(warnings, fmt.Sprintf("ignoring invalid %s entry %q: %v", AllowedOriginsEnvVar, part, err))
			continue
		}
		if seen[origin] {
			continue
		}
		seen[origin] = true
		origins = append(origins, origin)
	}
	return origins, warnings
}

// normalizeAllowedOrigin accepts only a bare http(s) scheme://host[:port]
// origin. A single trailing slash is accepted in configuration and removed so
// it matches the Origin header a browser sends.
func normalizeAllowedOrigin(raw string) (string, error) {
	if raw == "" || strings.ContainsAny(raw, " \t\r\n") {
		return "", fmt.Errorf("must be scheme://host[:port]")
	}
	if strings.Contains(raw, "*") {
		return "", fmt.Errorf("wildcards are not allowed")
	}
	u, err := url.Parse(raw)
	if err != nil {
		return "", err
	}
	if u.Scheme != "http" && u.Scheme != "https" {
		return "", fmt.Errorf("scheme must be http or https")
	}
	if u.Host == "" || u.Hostname() == "" {
		return "", fmt.Errorf("host is required")
	}
	if u.User != nil {
		return "", fmt.Errorf("credentials are not allowed")
	}
	if u.Path != "" && u.Path != "/" {
		return "", fmt.Errorf("path is not allowed")
	}
	if u.RawQuery != "" || u.Fragment != "" {
		return "", fmt.Errorf("query and fragment are not allowed")
	}
	return strings.ToLower(u.Scheme) + "://" + strings.ToLower(u.Host), nil
}

// CORS answers allowed cross-origin browser requests. It is a wrapper around
// RequireAuth so preflights are answered before authentication and a 401/403
// error response still carries the CORS headers the browser needs to expose
// the message instead of reporting a network error.
type CORS struct {
	origins map[string]struct{}
}

// NewCORS builds the middleware table from configured origins. Invalid entries
// are skipped; ParseAllowedOrigins reports them with warnings at startup.
func NewCORS(origins []string) *CORS {
	c := &CORS{origins: make(map[string]struct{}, len(origins))}
	for _, raw := range origins {
		origin, err := normalizeAllowedOrigin(raw)
		if err != nil {
			continue
		}
		c.origins[origin] = struct{}{}
	}
	return c
}

// WithCORS wraps next with the CORS policy for allowed origins.
func WithCORS(allowed []string, next http.Handler) http.Handler {
	return NewCORS(allowed).Handler(next)
}

// Handler returns next wrapped by c.
func (c *CORS) Handler(next http.Handler) http.Handler {
	if len(c.origins) == 0 {
		return next
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// Even a disallowed or absent Origin needs this response to vary by
		// Origin; otherwise a shared cache could reuse it for another caller.
		addVary(w.Header(), "Origin")

		originHeader := r.Header.Get("Origin")
		if originHeader == "" {
			next.ServeHTTP(w, r)
			return
		}
		origin, err := normalizeAllowedOrigin(originHeader)
		if err != nil {
			next.ServeHTTP(w, r)
			return
		}
		if _, ok := c.origins[origin]; !ok {
			next.ServeHTTP(w, r)
			return
		}

		h := w.Header()
		h.Set("Access-Control-Allow-Origin", origin)
		if r.Method == http.MethodOptions && r.Header.Get("Access-Control-Request-Method") != "" {
			// The browser sends the real request only after this succeeds; the
			// real request still goes through RequireAuth.
			h.Set("Access-Control-Allow-Methods", strings.Join(corsAllowedMethods, ", "))
			h.Set("Access-Control-Allow-Headers", strings.Join(corsAllowedHeaders, ", "))
			addVary(h, "Access-Control-Request-Method")
			addVary(h, "Access-Control-Request-Headers")
			w.WriteHeader(http.StatusNoContent)
			return
		}

		h.Set("Access-Control-Expose-Headers", strings.Join(corsExposedHeaders, ", "))
		next.ServeHTTP(w, r)
	})
}

// addVary adds token to Vary unless it is already present in any Vary line.
func addVary(h http.Header, token string) {
	for _, line := range h.Values("Vary") {
		for _, part := range strings.Split(line, ",") {
			if strings.EqualFold(strings.TrimSpace(part), token) {
				return
			}
		}
	}
	h.Add("Vary", token)
}
