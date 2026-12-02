package api

import "sync"

// A bounded in-memory cache for source art. A library page asks for sixty
// posters at once and the next page asks for sixty more; without a cache every
// scroll goes back to the media source for an image that has not changed since
// the last request.
//
// It is deliberately not clever: a map plus the arrival order, evicting the
// oldest entries once it is full (FIFO, not LRU). The access pattern is "many
// posters once, a few of them again", so recency beyond arrival order buys
// nothing, and a FIFO is the version of this that cannot have a subtle bug.
// Memory is bounded by imageCacheEntries × the size cap of one poster.
var imageCache = struct {
	mu      sync.Mutex
	entries map[string]cachedImage
	order   []string
}{entries: make(map[string]cachedImage, imageCacheEntries)}

func imageCacheGet(key string) *cachedImage {
	imageCache.mu.Lock()
	defer imageCache.mu.Unlock()
	img, ok := imageCache.entries[key]
	if !ok {
		return nil
	}
	return &img
}

func imageCachePut(key string, img cachedImage) {
	imageCache.mu.Lock()
	defer imageCache.mu.Unlock()
	if _, exists := imageCache.entries[key]; !exists {
		imageCache.order = append(imageCache.order, key)
	}
	imageCache.entries[key] = img
	for len(imageCache.order) > imageCacheEntries {
		oldest := imageCache.order[0]
		imageCache.order = imageCache.order[1:]
		delete(imageCache.entries, oldest)
	}
}

// imageCacheReset drops everything. Tests use it so one case cannot be answered
// by another's cache.
func imageCacheReset() {
	imageCache.mu.Lock()
	defer imageCache.mu.Unlock()
	imageCache.entries = make(map[string]cachedImage, imageCacheEntries)
	imageCache.order = nil
}
