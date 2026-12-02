package api

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// Art is the one thing a browser has to fetch without a session.
//
// A library page draws sixty covers, and an `<img src>` cannot send the
// `Authorization` header the API requires. The two ways out are to fetch the bytes
// with JavaScript and hand them back as blob URLs (one fetch per tile, no `srcset`,
// no HTTP cache) or to put a signature in the URL, which is what every image CDN
// does. That is this file: the listing signs each cover path for a few hours, the
// browser then asks for `/library/…/cover?w=320&exp=…&sig=…` and the router lets it
// through without a session.
//
// What the signature grants is narrow on purpose: the exact path, nothing else,
// for at most imageSigTTL from the moment the listing was served. It carries no
// session token, and a wider or different path fails the check.
const (
	imageSigTTL = 6 * time.Hour
	imageSigExp = "exp"
	imageSigVal = "sig"
)

// imageKey is the secret the cover paths are signed with. It is the same key the
// media-source credentials are encrypted with, so there is no second secret to
// provision or back up.
var imageKey [32]byte

// imageSigning is off until Register runs, so a test that builds handlers without
// it cannot accidentally accept an unsigned cover.
var imageSigning bool

// UseImageSigningKey sets the key cover paths are signed with (called by
// Register, which every surface goes through).
func UseImageSigningKey(key [32]byte) {
	imageKey = key
	imageSigning = true
}

func imageSignature(path string, exp int64) string {
	mac := hmac.New(sha256.New, imageKey[:])
	mac.Write([]byte("image|" + path + "|" + strconv.FormatInt(exp, 10)))
	return hex.EncodeToString(mac.Sum(nil))[:32]
}

// SignImageURL returns u with a signature and an expiry appended, or u unchanged
// when it is not a local path (nothing else has a signature to give it).
func SignImageURL(u string, now time.Time) string {
	parsed, err := url.Parse(u)
	if err != nil || !strings.HasPrefix(parsed.Path, "/") {
		return u
	}
	exp := now.Add(imageSigTTL).Unix()
	q := parsed.Query()
	q.Set(imageSigExp, strconv.FormatInt(exp, 10))
	q.Set(imageSigVal, imageSignature(parsed.Path, exp))
	parsed.RawQuery = q.Encode()
	return parsed.String()
}

// isSignedImageRequest reports whether r carries a valid signature for its own
// path. Only GET of an image route is ever accepted this way.
func isSignedImageRequest(r *http.Request) bool {
	if !imageSigning || r.Method != http.MethodGet || !isImagePath(r.URL.Path) {
		return false
	}
	q := r.URL.Query()
	exp, err := strconv.ParseInt(q.Get(imageSigExp), 10, 64)
	if err != nil || exp <= time.Now().Unix() {
		return false
	}
	return hmac.Equal(
		[]byte(imageSignature(r.URL.Path, exp)),
		[]byte(q.Get(imageSigVal)),
	)
}

// isImagePath lists the routes that serve image bytes to the grid and the guide.
func isImagePath(path string) bool {
	return strings.HasSuffix(path, "/cover") ||
		strings.HasSuffix(path, "/image") ||
		strings.HasSuffix(path, "/logo")
}

// parseImageWidth reads ?w=. Zero means "the size the source holds"; anything
// outside 1..imgproxy.MaxWidth is clamped rather than rejected, because a wrong
// width is a rendering detail, not a bad request.
func parseImageWidth(r *http.Request) int {
	raw := r.URL.Query().Get("w")
	if raw == "" {
		return 0
	}
	width, err := strconv.Atoi(raw)
	if err != nil || width <= 0 {
		return 0
	}
	if width > imgproxyMaxWidth {
		return imgproxyMaxWidth
	}
	return width
}

// acceptsWebP reports whether the client said it can take WebP. Anything that does
// not say so gets the source bytes untouched — re-encoding a JPEG the source
// already optimised would make it bigger.
func acceptsWebP(r *http.Request) bool {
	for _, part := range strings.Split(r.Header.Get("Accept"), ",") {
		if strings.HasPrefix(strings.TrimSpace(part), "image/webp") {
			return true
		}
	}
	return false
}
