// Package imgproxy turns the art a media source holds into the size the page
// actually draws, on the way out.
//
// Two things make it worth doing here rather than in the browser: a source
// poster is what it is (a 267x400 JPEG of 47 KB in the catalogue this was
// written against), and a grid draws it at 180-260 CSS px, where the same art as
// WebP costs 17 KB. The browser can scale an image down but it cannot make the
// bytes smaller.
//
// The bytes of a rendered variant are kept on disk, not in memory: a library page
// asks for sixty posters and the next page asks for sixty more, and holding them
// decoded would cost far more than the disk they occupy. Memory is bounded by a
// semaphore around the decode-and-encode step — the only moment a whole image
// exists in RAM — and by a pixel cap on the source.
package imgproxy

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"image"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/gen2brain/webp"
	"golang.org/x/image/draw"

	// Decoders. WebP comes from x/image (pure Go, no wasm) because the encoder
	// below is the only thing that needs libwebp.
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"

	_ "golang.org/x/image/webp"
)

// pipelineVersion is part of every cache key: a change to the resize or the
// encoder must not serve an old variant next to a new one.
const pipelineVersion = "1"

const (
	// MaxSourcePixels refuses an image that would cost more RAM than a poster is
	// worth. A 40 MP photograph decodes to ~160 MB, which is already too much;
	// this is the ceiling, not a target.
	MaxSourcePixels = 40 << 20
	// MaxWidth is the widest variant served. A card is drawn at a few hundred
	// CSS pixels; a wider file would never be asked for.
	MaxWidth = 1200
	// DefaultQuality is tuned for posters at their drawn size. Art is line work
	// and gradients, not skin tones.
	DefaultQuality = 78
)

// ErrTooLarge is returned for a source image above MaxSourcePixels.
var ErrTooLarge = errors.New("imgproxy: source image is too large")

// Result is one rendered variant.
type Result struct {
	Body        []byte
	ContentType string
	Key         string
	// FromCache says the bytes came off disk instead of the encoder.
	FromCache bool
	// Width is the width of the variant that was produced.
	Width int
}

// Cache renders variants and keeps them on disk within a byte budget.
type Cache struct {
	dir    string
	budget int64
	// sem bounds how many images are decoded at once, which is what bounds the
	// process's peak memory.
	sem chan struct{}

	mu    sync.Mutex
	bytes int64

	now func() time.Time
}

// Open prepares dir and returns a cache that keeps at most budgetBytes of
// rendered variants. A budget of zero disables eviction (not recommended).
func Open(dir string, budgetBytes int64) (*Cache, error) {
	if err := os.MkdirAll(dir, 0o750); err != nil {
		return nil, fmt.Errorf("imgproxy: create cache dir: %w", err)
	}
	c := &Cache{dir: dir, budget: budgetBytes, now: time.Now}
	// Decoding is CPU-bound and its peak memory is a whole image: two at a time
	// on a small box, more only when there are cores to spare.
	workers := runtime.NumCPU() / 2
	if workers < 1 {
		workers = 1
	}
	if workers > 4 {
		workers = 4
	}
	c.sem = make(chan struct{}, workers)
	c.bytes, _ = dirBytes(dir)
	return c, nil
}

// Dir is where the rendered variants live.
func (c *Cache) Dir() string { return c.dir }

// Budget is the byte ceiling the cache keeps itself under.
func (c *Cache) Budget() int64 { return c.budget }

// Size is what the cache currently occupies, as last swept.
func (c *Cache) Size() int64 {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.bytes
}

func (c *Cache) path(key string) string {
	// Two levels of shard: a flat directory of tens of thousands of files is slow
	// to read and slow to sweep.
	return filepath.Join(c.dir, key[0:2], key[2:4], key+".webp")
}

func cacheKey(id string, width int) string {
	sum := sha256.Sum256([]byte(pipelineVersion + "|" + id + "|w=" + fmt.Sprint(width) + "|q=" + fmt.Sprint(DefaultQuality)))
	return hex.EncodeToString(sum[:])
}

// Render returns the variant of src at the requested width, in WebP.
//
// id identifies the source bytes (a media source, an item and its image tag, so a
// poster that changes at the source gets a new key). A width of zero, or one at
// or above the source's own, keeps the source's size: the art is never enlarged.
func (c *Cache) Render(ctx context.Context, id string, src []byte, width int) (Result, error) {
	if width < 0 {
		width = 0
	}
	if width > MaxWidth {
		width = MaxWidth
	}
	key := cacheKey(id, width)
	path := c.path(key)

	if body, err := os.ReadFile(path); err == nil {
		return Result{Body: body, ContentType: "image/webp", Key: key, FromCache: true, Width: width}, nil
	}

	select {
	case c.sem <- struct{}{}:
	case <-ctx.Done():
		return Result{}, ctx.Err()
	}
	defer func() { <-c.sem }()

	body, err := encode(src, width)
	if err != nil {
		return Result{}, err
	}
	// A cache that cannot be written is not a request that has to fail: the bytes
	// are about to be served anyway.
	if err := c.write(path, body); err != nil {
		return Result{Body: body, ContentType: "image/webp", Key: key, Width: width}, nil
	}
	c.sweep()
	return Result{Body: body, ContentType: "image/webp", Key: key, Width: width}, nil
}

// encode decodes, scales and re-encodes. Everything it allocates is released
// before it returns.
func encode(src []byte, width int) ([]byte, error) {
	cfg, _, err := image.DecodeConfig(bytes.NewReader(src))
	if err != nil {
		return nil, fmt.Errorf("imgproxy: read image header: %w", err)
	}
	if cfg.Width*cfg.Height > MaxSourcePixels {
		return nil, ErrTooLarge
	}

	img, _, err := image.Decode(bytes.NewReader(src))
	if err != nil {
		return nil, fmt.Errorf("imgproxy: decode image: %w", err)
	}

	out := img
	if width > 0 && width < cfg.Width {
		bounds := img.Bounds()
		height := bounds.Dy() * width / bounds.Dx()
		if height < 1 {
			height = 1
		}
		dst := image.NewRGBA(image.Rect(0, 0, width, height))
		// CatmullRom is the kernel that keeps line art from turning into a
		// staircase; at these sizes it costs a few milliseconds.
		draw.CatmullRom.Scale(dst, dst.Bounds(), img, bounds, draw.Src, nil)
		out = dst
	}

	var buf bytes.Buffer
	if err := webp.Encode(&buf, out, webp.Options{Quality: DefaultQuality, Method: 4}); err != nil {
		return nil, fmt.Errorf("imgproxy: encode webp: %w", err)
	}
	return buf.Bytes(), nil
}

// write stores a variant atomically: a reader either sees the whole file or none
// of it, never a half-written one.
func (c *Cache) write(path string, body []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o750); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".tmp-*")
	if err != nil {
		return err
	}
	name := tmp.Name()
	if _, err := tmp.Write(body); err != nil {
		_ = tmp.Close()
		_ = os.Remove(name)
		return err
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(name)
		return err
	}
	if err := os.Rename(name, path); err != nil {
		_ = os.Remove(name)
		return err
	}
	c.mu.Lock()
	c.bytes += int64(len(body))
	c.mu.Unlock()
	return nil
}

// sweep deletes the least recently written variants once the cache is over its
// budget, down to 80% of it so the next few hundred posters do not re-sweep.
func (c *Cache) sweep() {
	if c.budget <= 0 {
		return
	}
	c.mu.Lock()
	over := c.bytes > c.budget
	c.mu.Unlock()
	if !over {
		return
	}

	type entry struct {
		path  string
		size  int64
		mtime time.Time
	}
	var files []entry
	var total int64
	_ = filepath.WalkDir(c.dir, func(path string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() || strings.HasPrefix(d.Name(), ".tmp-") {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return nil
		}
		files = append(files, entry{path: path, size: info.Size(), mtime: info.ModTime()})
		total += info.Size()
		return nil
	})
	target := c.budget * 8 / 10
	sort.Slice(files, func(i, j int) bool { return files[i].mtime.Before(files[j].mtime) })
	for _, f := range files {
		if total <= target {
			break
		}
		if err := os.Remove(f.path); err == nil {
			total -= f.size
		}
	}

	c.mu.Lock()
	c.bytes = total
	c.mu.Unlock()
}

// dirBytes is the size of everything already in dir, so a restarted process knows
// what it is sitting on instead of rediscovering it after the first overflow.
func dirBytes(dir string) (int64, error) {
	var total int64
	err := filepath.WalkDir(dir, func(path string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return nil
		}
		total += info.Size()
		return nil
	})
	return total, err
}

// ReadFile is used by the handler to stream a cached variant without a second
// stat; kept here so the file layout stays private to this package.
func (c *Cache) ReadFile(key string) (io.ReadCloser, error) {
	return os.Open(c.path(key))
}
