package imgproxy

import (
	"bytes"
	"context"
	"errors"
	"image"
	"image/color"
	"image/jpeg"
	"os"
	"path/filepath"
	"testing"
)

// testJPEG is a poster-shaped source: 600x900, so there is room to downscale and
// a shape that would break a square assumption.
func testJPEG(t *testing.T, width, height int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, width, height))
	for y := 0; y < height; y++ {
		for x := 0; x < width; x++ {
			img.Set(x, y, color.RGBA{R: uint8(x % 256), G: uint8(y % 256), B: 90, A: 255})
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 90}); err != nil {
		t.Fatalf("encode fixture: %v", err)
	}
	return buf.Bytes()
}

func openCache(t *testing.T, budget int64) *Cache {
	t.Helper()
	c, err := Open(t.TempDir(), budget)
	if err != nil {
		t.Fatalf("open cache: %v", err)
	}
	return c
}

// TestRenderKeepsTheAspectRatio is the only property that matters for a poster:
// a 2:3 source stays 2:3, and the width is the one that was asked for.
func TestRenderKeepsTheAspectRatio(t *testing.T) {
	c := openCache(t, 0)
	src := testJPEG(t, 600, 900)

	out, err := c.Render(context.Background(), "poster", src, 240)
	if err != nil {
		t.Fatalf("render: %v", err)
	}
	if out.ContentType != "image/webp" {
		t.Fatalf("content type = %q, want image/webp", out.ContentType)
	}
	cfg, format, err := image.DecodeConfig(bytes.NewReader(out.Body))
	if err != nil {
		t.Fatalf("decode rendered variant: %v", err)
	}
	if format != "webp" {
		t.Fatalf("format = %q, want webp", format)
	}
	if cfg.Width != 240 {
		t.Fatalf("width = %d, want 240", cfg.Width)
	}
	if cfg.Height != 360 {
		t.Fatalf("height = %d, want 360 (2:3 kept)", cfg.Height)
	}
	if len(out.Body) >= len(src) {
		t.Fatalf("variant is not smaller than the source: %d against %d bytes", len(out.Body), len(src))
	}
}

// TestRenderNeverEnlarges: the catalogue this was written against holds 267 px
// posters, so asking for 480 must not invent 480 px of detail (nor charge for it).
func TestRenderNeverEnlarges(t *testing.T) {
	c := openCache(t, 0)
	src := testJPEG(t, 267, 400)

	out, err := c.Render(context.Background(), "small-poster", src, 480)
	if err != nil {
		t.Fatalf("render: %v", err)
	}
	cfg, _, err := image.DecodeConfig(bytes.NewReader(out.Body))
	if err != nil {
		t.Fatalf("decode: %v", err)
	}
	if cfg.Width != 267 {
		t.Fatalf("width = %d, want the source's 267", cfg.Width)
	}
}

// TestRenderReadsTheCacheOnTheSecondCall pins the whole point of the disk cache:
// the same id and width is decoded once.
func TestRenderReadsTheCacheOnTheSecondCall(t *testing.T) {
	c := openCache(t, 0)
	src := testJPEG(t, 400, 600)

	first, err := c.Render(context.Background(), "cached", src, 200)
	if err != nil {
		t.Fatalf("first render: %v", err)
	}
	if first.FromCache {
		t.Fatal("first render reported a cache hit")
	}
	second, err := c.Render(context.Background(), "cached", src, 200)
	if err != nil {
		t.Fatalf("second render: %v", err)
	}
	if !second.FromCache {
		t.Fatal("second render did not come from the cache")
	}
	if !bytes.Equal(first.Body, second.Body) {
		t.Fatal("cache returned different bytes")
	}
}

// TestADifferentWidthIsADifferentVariant: the width is part of the key, so a 2x
// screen does not get the 1x file.
func TestADifferentWidthIsADifferentVariant(t *testing.T) {
	c := openCache(t, 0)
	src := testJPEG(t, 800, 1200)

	small, err := c.Render(context.Background(), "same-poster", src, 160)
	if err != nil {
		t.Fatalf("render 160: %v", err)
	}
	large, err := c.Render(context.Background(), "same-poster", src, 320)
	if err != nil {
		t.Fatalf("render 320: %v", err)
	}
	if small.Key == large.Key {
		t.Fatal("two widths share one cache key")
	}
	if len(large.Body) <= len(small.Body) {
		t.Fatalf("320 px (%d bytes) is not bigger than 160 px (%d bytes)", len(large.Body), len(small.Body))
	}
}

// TestTheSweepKeepsTheCacheUnderBudget: the cache is disposable, so the oldest
// files go before the disk fills.
func TestTheSweepKeepsTheCacheUnderBudget(t *testing.T) {
	dir := t.TempDir()
	c, err := Open(dir, 40<<10) // 40 KiB: a handful of posters
	if err != nil {
		t.Fatalf("open cache: %v", err)
	}
	src := testJPEG(t, 500, 750)

	for i := 0; i < 20; i++ {
		id := "poster-" + string(rune('a'+i))
		if _, err := c.Render(context.Background(), id, src, 320); err != nil {
			t.Fatalf("render %s: %v", id, err)
		}
	}

	var total int64
	var count int
	err = filepath.WalkDir(dir, func(path string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return nil
		}
		total += info.Size()
		count++
		return nil
	})
	if err != nil {
		t.Fatalf("walk: %v", err)
	}
	if total > 40<<10 {
		t.Fatalf("cache holds %d bytes, over its 40 KiB budget", total)
	}
	if count == 0 {
		t.Fatal("the sweep deleted everything")
	}
}

// TestARefusedSourceIsReported: a bomb has to be refused before it is decoded.
func TestARefusedSourceIsReported(t *testing.T) {
	c := openCache(t, 0)
	// A header that claims 10000x10000 (100 MP) is enough: the decoder is never
	// reached, so the fixture does not have to be 400 MB.
	src := testJPEG(t, 10, 10)
	// Patch the dimensions in the SOF0 marker of the JPEG header.
	bomb := bytes.Replace(src, []byte{0x00, 0x0a, 0x00, 0x0a}, []byte{0x27, 0x10, 0x27, 0x10}, 1)

	if _, err := c.Render(context.Background(), "bomb", bomb, 200); !errors.Is(err, ErrTooLarge) {
		t.Fatalf("err = %v, want ErrTooLarge", err)
	}
}
