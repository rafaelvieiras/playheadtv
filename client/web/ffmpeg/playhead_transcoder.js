// Page-side bridge for the FFmpeg WASM worker. Dart calls these globals through
// dart:js_interop; each session owns one worker and executes jobs in order.
//
// A browser page served over HTTPS cannot let a worker read an HTTP media URL
// (the worker request is blocked as mixed content even when the page itself can
// read it). The page therefore fetches the Matroska byte ranges itself (HTTP
// range requests), rebuilds a small self-contained MKV with the original
// Info/Tracks plus the clusters of the requested time window, and hands those
// bytes to the worker. Non-Matroska sources keep the worker's lazy-file path.
(function () {
  const script = typeof document !== 'undefined' ? document.currentScript : null;
  const base = script && script.src
    ? new URL('./', script.src).href
    : typeof document !== 'undefined'
      ? new URL('ffmpeg/', document.baseURI).href
      : '';
  const host = typeof window !== 'undefined' ? window : {};
  const sessions = new Map();
  let nextSession = 1;

  // MKV headers and Cues are immutable for a given stream URL. Rebuilding them
  // costs two range requests plus a Cues parse on every channel revisit (4-7 s
  // measured); keep a small LRU across sessions with a short TTL so a changed
  // file behind the same URL cannot stay cached indefinitely.
  const INDEX_CACHE_LIMIT = 8;
  const INDEX_CACHE_TTL_MS = 5 * 60 * 1000;
  const indexCache = new Map();

  function getCachedIndex(url) {
    const entry = indexCache.get(url);
    if (!entry) return null;
    if (Date.now() - entry.at > INDEX_CACHE_TTL_MS) {
      indexCache.delete(url);
      return null;
    }
    indexCache.delete(url);
    indexCache.set(url, entry);
    return entry.index;
  }

  function storeCachedIndex(url, index) {
    indexCache.delete(url);
    indexCache.set(url, { index, at: Date.now() });
    while (indexCache.size > INDEX_CACHE_LIMIT) {
      const oldest = indexCache.keys().next().value;
      indexCache.delete(oldest);
    }
  }

  function safeError(error) {
    return String((error && (error.message || error)) || error)
      .replace(/(ApiKey=)[^&\s"']+/gi, '$1<redacted>')
      .replace(/(token=)[^&\s"']+/gi, '$1<redacted>')
      .slice(0, 1200);
  }

  const EBML_ID = 0x1a45dfa3;
  const SEGMENT_ID = 0x18538067;
  const SEEK_HEAD_ID = 0x114d9b74;
  const INFO_ID = 0x1549a966;
  const TRACKS_ID = 0x1654ae6b;
  const CLUSTER_ID = 0x1f43b675;
  const CUES_ID = 0x1c53bb6b;
  const SEEK_ID = 0x53ab;
  const SEEK_POSITION_ID = 0x53ac;
  const CUE_POINT_ID = 0xbb;
  const CUE_TIME_ID = 0xb3;
  const CUE_TRACK_POSITIONS_ID = 0xb7;
  const CUE_TRACK_ID = 0xf7;
  const CUE_CLUSTER_POSITION_ID = 0xf1;
  const TRACK_ENTRY_ID = 0xae;
  const TRACK_NUMBER_ID = 0xd7;
  const TRACK_TYPE_ID = 0x83;
  const CODEC_ID = 0x86;
  const SIMPLE_BLOCK_ID = 0xa3;
  const BLOCK_GROUP_ID = 0xa0;
  const BLOCK_ID = 0xa1;

  function settle(session, message) {
    for (const pending of session.pending.values()) pending.resolve(message);
    session.pending.clear();
  }

  function makeSession() {
    const bridge =
      globalThis.crossOriginIsolated === true &&
      typeof SharedArrayBuffer !== 'undefined' &&
      typeof Atomics !== 'undefined';
    const session = {
      id: nextSession++,
      worker: null,
      pending: new Map(),
      nextRequest: 1,
      queue: Promise.resolve(),
      disposed: false,
      abort: new AbortController(),
      bridge,
      shared: bridge ? new SharedArrayBuffer(2 * 1024 * 1024) : null,
      control: null,
      bytes: null,
    };
    if (session.shared) {
      session.control = new Int32Array(session.shared, 0, 8);
      session.bytes = new Uint8Array(session.shared);
    }
    sessions.set(session.id, session);
    return session.id;
  }

  async function handleBridgeXhr(session, request) {
    let state = -1;
    let meta = { status: 0, headers: {}, error: 'bridge disposed' };
    let body = new Uint8Array(0);
    try {
      if (!session.disposed) {
        const method = request.method || 'GET';
        const headers = request.headers || {};
        const response = await fetch(request.url, {
          method,
          headers,
          cache: 'no-store',
          signal: session.abort.signal,
        });
        const responseHeaders = {};
        for (const name of [
          'content-length',
          'accept-ranges',
          'content-encoding',
          'content-range',
          'content-type',
        ]) {
          const value = response.headers.get(name);
          if (value !== null) responseHeaders[name] = value;
        }
        const buffer =
          method === 'HEAD' ? new ArrayBuffer(0) : await response.arrayBuffer();
        if (session.disposed) throw new Error('disposed');
        meta = { status: response.status, headers: responseHeaders };
        body = new Uint8Array(buffer);
        state = 1;
      }
    } catch (error) {
      meta = {
        status: 0,
        headers: {},
        error: safeError(error)
          .replace(request.url || '\u0000', '<media>'),
      };
    }
    const metaBytes = new TextEncoder().encode(JSON.stringify(meta));
    const maxMeta = 4096 - 32;
    const capacity = session.bytes.length - 4096;
    const metaLength = Math.min(metaBytes.length, maxMeta);
    const bodyLength = Math.min(body.length, capacity);
    session.bytes.set(metaBytes.subarray(0, metaLength), 32);
    session.bytes.set(body.subarray(0, bodyLength), 4096);
    Atomics.store(session.control, 1, metaLength);
    Atomics.store(session.control, 2, bodyLength);
    Atomics.store(session.control, 3, meta.status || 0);
    Atomics.store(session.control, 0, state);
    Atomics.notify(session.control, 0);
  }

  function ensureWorker(session) {
    if (session.worker) return;
    const worker = new Worker(new URL('ffmpeg-worker.js', base), { type: 'module' });
    worker.onmessage = (event) => {
      const data = event.data;
      if (!data) return;
      if (data.type === 'xhr') {
        handleBridgeXhr(session, data);
        return;
      }
      const pending = session.pending.get(data.id);
      if (!pending) return;
      session.pending.delete(data.id);
      pending.resolve(data);
    };
    worker.onerror = (event) => {
      const message = event && event.message ? event.message : 'ffmpeg worker failed';
      session.worker = null;
      settle(session, {
        ok: false,
        rc: -1,
        ms: 0,
        bytes: 0,
        error: message,
        data: null,
      });
    };
    session.worker = worker;
    if (session.bridge) {
      worker.postMessage({ type: 'init', shared: session.shared });
    }
  }

  function readVint(bytes, pos, keepMarker) {
    if (pos >= bytes.length) throw new Error('truncated EBML variable integer');
    const first = bytes[pos];
    if (first === 0) throw new Error('invalid EBML variable integer');
    let length = 1;
    let mask = 0x80;
    while (length <= 8 && (first & mask) === 0) {
      mask >>= 1;
      length++;
    }
    if (length > 8 || pos + length > bytes.length) {
      throw new Error('invalid EBML variable integer length');
    }
    let value = keepMarker ? first : first & (mask - 1);
    for (let i = 1; i < length; i++) {
      value = value * 256 + bytes[pos + i];
    }
    return { value, length };
  }

  function readElement(bytes, pos) {
    const id = readVint(bytes, pos, true);
    const size = readVint(bytes, pos + id.length, false);
    return {
      id: id.value,
      idLength: id.length,
      size: size.value,
      sizeLength: size.length,
      start: pos,
      dataStart: pos + id.length + size.length,
      dataEnd: pos + id.length + size.length + size.value,
    };
  }

  function readUint(bytes, start, end) {
    let value = 0;
    for (let i = start; i < end; i++) value = value * 256 + bytes[i];
    return value;
  }

  function toHex(bytes, start, end) {
    let out = '';
    for (let i = start; i < end; i++) {
      out += bytes[i].toString(16).padStart(2, '0');
    }
    return out;
  }

  function encodeEbmlSize(value) {
    // Always use an 8-byte VINT so any payload size fits.
    const out = new Uint8Array(8);
    out[0] = 0x01;
    let n = value;
    for (let i = 7; i >= 1; i--) {
      out[i] = n % 256;
      n = Math.floor(n / 256);
    }
    return out;
  }

  function parseSeekHead(bytes, element) {
    const positions = new Map();
    let pos = element.dataStart;
    while (pos < element.dataEnd && pos + 2 <= bytes.length) {
      let child;
      try {
        child = readElement(bytes, pos);
      } catch (_) {
        break;
      }
      if (child.id === 0x4dbb) {
        let seekId = '';
        let seekPos = null;
        let q = child.dataStart;
        while (q < child.dataEnd && q + 2 <= bytes.length) {
          let field;
          try {
            field = readElement(bytes, q);
          } catch (_) {
            break;
          }
          if (field.dataEnd > bytes.length) break;
          if (field.id === SEEK_ID) {
            seekId = toHex(bytes, field.dataStart, field.dataEnd);
          } else if (field.id === SEEK_POSITION_ID) {
            seekPos = readUint(bytes, field.dataStart, field.dataEnd);
          }
          q = field.dataEnd;
        }
        if (seekId && seekPos !== null) positions.set(seekId, seekPos);
      }
      if (child.size <= 0 || child.dataEnd > bytes.length) break;
      pos = child.dataEnd;
    }
    return positions;
  }

  function parseCues(bytes, dataStart, dataEnd) {
    const points = [];
    let pos = dataStart;
    while (pos < dataEnd && pos + 2 <= bytes.length) {
      let cue;
      try {
        cue = readElement(bytes, pos);
      } catch (_) {
        break;
      }
      if (cue.id === CUE_POINT_ID) {
        let time = null;
        const positions = [];
        let q = cue.dataStart;
        const end = Math.min(cue.dataEnd, bytes.length);
        while (q < end && q + 2 <= bytes.length) {
          let field;
          try {
            field = readElement(bytes, q);
          } catch (_) {
            break;
          }
          if (field.dataEnd > bytes.length) break;
          if (field.id === CUE_TIME_ID) {
            time = readUint(bytes, field.dataStart, field.dataEnd);
          } else if (field.id === CUE_TRACK_POSITIONS_ID) {
            let r = field.dataStart;
            const rend = Math.min(field.dataEnd, bytes.length);
            let track = null;
            let clusterPos = null;
            while (r < rend && r + 2 <= bytes.length) {
              let tr;
              try {
                tr = readElement(bytes, r);
              } catch (_) {
                break;
              }
              if (tr.dataEnd > bytes.length) break;
              if (tr.id === CUE_TRACK_ID) {
                track = readUint(bytes, tr.dataStart, tr.dataEnd);
              } else if (tr.id === CUE_CLUSTER_POSITION_ID) {
                clusterPos = readUint(bytes, tr.dataStart, tr.dataEnd);
              }
              r = tr.dataEnd;
            }
            if (clusterPos !== null) positions.push({ track, clusterPos });
          }
          q = field.dataEnd;
        }
        if (time !== null) {
          for (const position of positions) {
            points.push({ time, pos: position.clusterPos, track: position.track });
          }
        }
      }
      if (cue.size <= 0 || cue.dataEnd > bytes.length) break;
      pos = cue.dataEnd;
    }
    points.sort((a, b) => a.time - b.time || a.pos - b.pos);
    const deduped = [];
    for (const point of points) {
      const last = deduped[deduped.length - 1];
      if (last && last.time === point.time && last.track === point.track && last.pos === point.pos) {
        continue;
      }
      deduped.push(point);
    }
    return deduped;
  }

  function parseTracks(tracksRaw) {
    const audioTracks = [];
    let videoCodec = '';
    let videoTrack = null;
    try {
      const element = readElement(tracksRaw, 0);
      let pos = element.dataStart;
      while (pos < element.dataEnd && pos + 2 <= tracksRaw.length) {
        let entry;
        try {
          entry = readElement(tracksRaw, pos);
        } catch (_) {
          break;
        }
        if (entry.id === TRACK_ENTRY_ID) {
          let number = null;
          let type = null;
          let codec = '';
          let q = entry.dataStart;
          const end = Math.min(entry.dataEnd, tracksRaw.length);
          while (q < end && q + 2 <= tracksRaw.length) {
            let field;
            try {
              field = readElement(tracksRaw, q);
            } catch (_) {
              break;
            }
            if (field.dataEnd > tracksRaw.length) break;
            if (field.id === TRACK_NUMBER_ID) {
              number = readUint(tracksRaw, field.dataStart, field.dataEnd);
            } else if (field.id === TRACK_TYPE_ID) {
              type = readUint(tracksRaw, field.dataStart, field.dataEnd);
            } else if (field.id === CODEC_ID) {
              codec = '';
              for (let i = field.dataStart; i < field.dataEnd; i++) {
                codec += String.fromCharCode(tracksRaw[i]);
              }
            }
            q = field.dataEnd;
          }
          if (type === 2 && number !== null) audioTracks.push(number);
          if (type === 1 && codec) {
            videoCodec = codec;
            if (videoTrack === null) videoTrack = number;
          }
        }
        if (entry.size <= 0 || entry.dataEnd > tracksRaw.length) break;
        pos = entry.dataEnd;
      }
    } catch (_) {
      // Leave empty: the worker maps the default audio stream.
    }
    return { audioTracks, videoCodec, videoTrack };
  }

  // Returns the first audio track that actually appears in the copied range,
  // or null. Stops at that block instead of walking the whole window: a
  // full-window walk is synchronous on the page's main thread and was measured
  // as a UI-isolate stall during a channel change.
  function scanClusterTracks(bytes, audioTracks) {
    const wanted = new Set(audioTracks || []);
    if (wanted.size === 0) return null;
    let found = null;
    const visitBlock = (element) => {
      if (found !== null) return;
      try {
        const track = readVint(bytes, element.dataStart, false).value;
        if (wanted.has(track)) found = track;
      } catch (_) {}
    };
    const visitClusterChildren = (start, end, insideBlockGroup) => {
      let pos = start;
      const limit = Math.min(end, bytes.length);
      while (found === null && pos < limit && pos + 2 <= bytes.length) {
        let child;
        try {
          child = readElement(bytes, pos);
        } catch (_) {
          break;
        }
        if (child.dataEnd > bytes.length) break;
        if (child.id === SIMPLE_BLOCK_ID || child.id === BLOCK_ID) {
          visitBlock(child);
        } else if (!insideBlockGroup && child.id === BLOCK_GROUP_ID) {
          visitClusterChildren(child.dataStart, child.dataEnd, true);
        }
        if (child.size <= 0 && child.id !== SIMPLE_BLOCK_ID && child.id !== BLOCK_ID) {
          pos = child.dataStart;
        } else {
          pos = child.dataEnd;
        }
      }
    };
    let pos = 0;
    while (found === null && pos + 2 <= bytes.length) {
      let top;
      try {
        top = readElement(bytes, pos);
      } catch (_) {
        break;
      }
      if (top.dataEnd > bytes.length) break;
      if (top.id === CLUSTER_ID) {
        visitClusterChildren(top.dataStart, top.dataEnd, false);
      }
      if (top.size <= 0) break;
      pos = top.dataEnd;
    }
    return found;
  }

  async function fetchRange(url, start, end, signal) {
    const headers = {};
    if (start !== undefined) headers.Range = `bytes=${start}-${end !== undefined ? end : ''}`;
    const response = await fetch(url, { headers, cache: 'no-store', signal });
    if (response.status !== 200 && response.status !== 206) {
      throw new Error(`range request failed (${response.status})`);
    }
    let bytes = new Uint8Array(await response.arrayBuffer());
    if (signal && signal.aborted) throw new Error('disposed');
    let total = null;
    const contentRange = response.headers.get('Content-Range');
    if (contentRange) {
      const slash = contentRange.lastIndexOf('/');
      if (slash >= 0) {
        const parsed = Number(contentRange.slice(slash + 1));
        if (Number.isFinite(parsed)) total = parsed;
      }
    }
    if (response.status === 200 && start !== undefined && end !== undefined) {
      const fullLength = bytes.length;
      if (total === null) total = fullLength;
      const from = Math.max(0, Number(start) || 0);
      const to = Math.min(fullLength, (Number(end) || fullLength - 1) + 1);
      bytes = bytes.slice(from, to);
    }
    return { bytes, total };
  }

  async function loadMkvIndex(session, url) {
    if (session.disposed) throw new Error('disposed');
    const cached = getCachedIndex(url);
    if (cached) return cached;
    const signal = session.abort.signal;
    const head = await fetchRange(url, 0, 4 * 1024 * 1024 - 1, signal);
    if (session.disposed) throw new Error('disposed');
    const bytes = head.bytes;
    if (bytes.length < 16 || readUint(bytes, 0, 4) !== EBML_ID) return null;
    const total = head.total !== null ? head.total : bytes.length;
    let ebml;
    try {
      ebml = readElement(bytes, 0);
    } catch (_) {
      return null;
    }
    if (ebml.id !== EBML_ID || ebml.dataEnd > bytes.length) return null;
    const segmentStart = ebml.dataEnd;
    if (segmentStart + 4 > bytes.length) return null;
    let segment;
    try {
      segment = readElement(bytes, segmentStart);
    } catch (_) {
      return null;
    }
    if (segment.id !== SEGMENT_ID) return null;
    const segmentDataStart = segment.dataStart;

    let infoRaw = null;
    let tracksRaw = null;
    const seekPositions = new Map();
    let pos = segmentDataStart;
    while (pos + 2 <= bytes.length) {
      let child;
      try {
        child = readElement(bytes, pos);
      } catch (_) {
        break;
      }
      if (child.id === CLUSTER_ID) break;
      if (child.size <= 0 || child.dataEnd > bytes.length) break;
      if (child.id === INFO_ID) infoRaw = bytes.slice(child.start, child.dataEnd);
      if (child.id === TRACKS_ID) tracksRaw = bytes.slice(child.start, child.dataEnd);
      if (child.id === SEEK_HEAD_ID) {
        for (const [key, value] of parseSeekHead(bytes, child)) {
          seekPositions.set(key, value);
        }
      }
      pos = child.dataEnd;
    }
    if (!infoRaw || !tracksRaw) {
      throw new Error('Matroska header does not contain Info and Tracks');
    }

    let cuesBytes = null;
    let cuesStart = null;
    const cuesKey = CUES_ID.toString(16);
    if (seekPositions.has(cuesKey)) {
      cuesStart = segmentDataStart + seekPositions.get(cuesKey);
      const firstChunk = await fetchRange(url, cuesStart, Math.min(total, cuesStart + 1024 * 1024) - 1, signal);
      if (session.disposed) throw new Error('disposed');
      cuesBytes = firstChunk.bytes;
      const cueElement = readElement(cuesBytes, 0);
      if (cueElement.id !== CUES_ID) throw new Error('Matroska Cues not at its SeekHead position');
      if (cueElement.dataEnd > cuesBytes.length && cuesStart + cueElement.dataEnd <= total) {
        const full = await fetchRange(url, cuesStart, Math.min(total, cuesStart + cueElement.dataEnd) - 1, signal);
        if (session.disposed) throw new Error('disposed');
        cuesBytes = full.bytes;
      }
    } else if (total <= 16 * 1024 * 1024) {
      const full = await fetchRange(url, 0, total - 1, signal);
      if (session.disposed) throw new Error('disposed');
      const index = full.bytes.lastIndexOf
        ? full.bytes.lastIndexOf(0x1c)
        : -1;
      if (index >= 0) {
        for (let i = full.bytes.length - 4; i >= 0; i--) {
          if (
            full.bytes[i] === 0x1c &&
            full.bytes[i + 1] === 0x53 &&
            full.bytes[i + 2] === 0xbb &&
            full.bytes[i + 3] === 0x6b
          ) {
            const el = readElement(full.bytes, i);
            if (el.id === CUES_ID && el.dataEnd <= full.bytes.length) {
              cuesBytes = full.bytes;
              cuesStart = i;
              break;
            }
          }
        }
      }
    }
    if (!cuesBytes) throw new Error('Matroska Cues not found');
    if (session.disposed) throw new Error('disposed');
    const parsedTracks = parseTracks(tracksRaw);
    const cuesElement = readElement(cuesBytes, 0);
    const allCues = parseCues(cuesBytes, cuesElement.dataStart, Math.min(cuesElement.dataEnd, cuesBytes.length));
    // A Matroska Cues element normally carries a point per track (video and
    // audio keyframes). Windows must follow the video keyframes: an audio cue
    // points at a cluster whose video keyframe can be seconds later, which
    // leaves a hole in the copied timeline.
    const videoTrack = parsedTracks.videoTrack;
    let cues = videoTrack === null ? [] : allCues.filter((cue) => cue.track === videoTrack);
    if (!cues.length) cues = allCues;
    if (!cues.length) throw new Error('Matroska Cues are empty');

    const index = {
      total,
      segmentId: bytes.slice(segmentStart, segmentStart + 4),
      segmentDataStart,
      ebmlHeader: bytes.slice(0, segmentStart),
      infoRaw,
      tracksRaw,
      cues,
      audioTracks: parsedTracks.audioTracks,
      videoCodec: parsedTracks.videoCodec,
    };
    if (session.disposed) throw new Error('disposed');
    storeCachedIndex(url, index);
    return index;
  }

  function buildMkvWindow(index, startSeconds, durationSeconds, preferCopy) {
    const targetMs = Math.max(0, startSeconds * 1000);
    const endMs = targetMs + Math.max(0.5, durationSeconds) * 1000;
    // Copy is the fast path for H.264 because the browser already decodes it;
    // a cut H.264 stream was rejected once on a 1080p50 file, so the caller
    // falls back to a full local transcode when MSE rejects a copied window.
    const copyVideo = Boolean(preferCopy) && index.videoCodec === 'V_MPEG4/ISO/AVC';
    let startCue = index.cues[0];
    for (const cue of index.cues) {
      if (cue.time <= targetMs) startCue = cue;
      else break;
    }
    let endCue = null;
    for (const cue of index.cues) {
      if (cue.time >= endMs) {
        endCue = cue;
        break;
      }
    }
    const startOffset = index.segmentDataStart + startCue.pos;
    let endOffset = endCue ? index.segmentDataStart + endCue.pos : index.total;
    if (endOffset <= startOffset) endOffset = index.total;
    if (endOffset > index.total) endOffset = index.total;
    const payloadSize = index.infoRaw.length + index.tracksRaw.length + (endOffset - startOffset);
    const header = new Uint8Array(
      index.ebmlHeader.length +
        4 +
        8 +
        index.infoRaw.length +
        index.tracksRaw.length,
    );
    let p = 0;
    header.set(index.ebmlHeader, p);
    p += index.ebmlHeader.length;
    header.set(index.segmentId, p);
    p += 4;
    header.set(encodeEbmlSize(payloadSize), p);
    p += 8;
    header.set(index.infoRaw, p);
    p += index.infoRaw.length;
    header.set(index.tracksRaw, p);
    const timelineStart = copyVideo ? startCue.time / 1000 : startSeconds;
    const timelineEnd = copyVideo
      ? endCue
        ? endCue.time / 1000
        : startCue.time / 1000 + Math.max(0.5, durationSeconds)
      : startSeconds + Math.max(0.5, durationSeconds);
    return {
      header,
      startOffset,
      endOffset,
      seek: copyVideo ? 0 : Math.max(0, startSeconds - startCue.time / 1000),
      copyVideo,
      timelineStart,
      timelineEnd,
      // No later keyframe: this window already reaches the end of the file.
      // The pump stops after it instead of asking for the same last cluster
      // again with a timelineEnd that moves past the source, which kept a
      // short clip fetching and appending its tail forever.
      eof: endCue === null || endOffset >= index.total,
    };
  }

  async function prepareJob(session, url, start, duration, preferCopy) {
    if (session.disposed) throw new Error('disposed');
    const index = await loadMkvIndex(session, url);
    if (!index) return null;
    if (session.disposed) throw new Error('disposed');
    const windowInfo = buildMkvWindow(index, start, duration, preferCopy);
    const range = await fetchRange(
      url,
      windowInfo.startOffset,
      windowInfo.endOffset - 1,
      session.abort.signal,
    );
    if (session.disposed) throw new Error('disposed');
    let audioIndex = null;
    if (index.audioTracks.length > 0) {
      const track = scanClusterTracks(range.bytes, index.audioTracks);
      if (track !== null) audioIndex = index.audioTracks.indexOf(track);
    }
    return {
      parts: [windowInfo.header, range.bytes],
      seek: windowInfo.seek,
      audioIndex,
      copyVideo: windowInfo.copyVideo,
      timelineStart: windowInfo.timelineStart,
      timelineEnd: windowInfo.timelineEnd,
      eof: windowInfo.eof,
    };
  }

  async function run(session, url, start, duration, copyVideo, options) {
    const tuning = options && typeof options === 'object' ? options : {};
    if (session.disposed) {
      return { ok: false, rc: -1, ms: 0, bytes: 0, error: 'disposed', data: null, eof: false };
    }
    let prepared = null;
    let prepareError = null;
    try {
      prepared = await prepareJob(session, url, start, duration, copyVideo);
    } catch (error) {
      prepareError = safeError(error);
    }
    if (session.disposed) {
      return { ok: false, rc: -1, ms: 0, bytes: 0, error: 'disposed', data: null, eof: false };
    }
    if (prepareError && !prepared && !session.bridge) {
      return { ok: false, rc: -1, ms: 0, bytes: 0, error: prepareError, data: null, eof: false };
    }
    ensureWorker(session);
    const id = session.nextRequest++;
    const result = await new Promise((resolve) => {
      session.pending.set(id, {
        resolve: (result) => {
          if (result && !result.ok && result.error) {
            result.error = safeError(result.error);
          }
          resolve(result);
        },
      });
      try {
        if (prepared) {
          const parts = prepared.parts;
          session.worker.postMessage(
            {
              id,
              type: 'transcode',
              parts,
              seek: prepared.seek,
              duration,
              audioIndex:
                tuning.audioIndex !== null &&
                tuning.audioIndex !== undefined &&
                tuning.audioIndex >= 0
                  ? tuning.audioIndex
                  : prepared.audioIndex,
              copyVideo: prepared.copyVideo,
              maxWidth: Number(tuning.maxWidth) || 0,
              maxHeight: Number(tuning.maxHeight) || 0,
              maxFps: Number(tuning.maxFps) || 0,
              videoBitrateKbps: Number(tuning.videoBitrateKbps) || 0,
              crf: Number(tuning.crf) || 0,
              timelineStart: prepared.timelineStart,
              timelineEnd: prepared.timelineEnd,
            },
            parts.map((part) => part.buffer),
          );
        } else {
          session.worker.postMessage({
            id,
            type: 'transcode',
            url,
            start,
            duration,
            audioIndex:
              tuning.audioIndex !== null &&
              tuning.audioIndex !== undefined &&
              tuning.audioIndex >= 0
                ? tuning.audioIndex
                : 0,
            maxWidth: Number(tuning.maxWidth) || 0,
            maxHeight: Number(tuning.maxHeight) || 0,
            maxFps: Number(tuning.maxFps) || 0,
            videoBitrateKbps: Number(tuning.videoBitrateKbps) || 0,
            crf: Number(tuning.crf) || 0,
          });
        }
      } catch (error) {
        session.pending.delete(id);
        resolve({ ok: false, rc: -1, ms: 0, bytes: 0, error: safeError(error), data: null, eof: false });
      }
    });
    if (result && typeof result === 'object') {
      result.eof = Boolean(prepared && prepared.eof);
    }
    return result;
  }

  host.playheadFfmpegCreate = function () {
    return makeSession();
  };

  host.playheadFfmpegTranscode = function (
    id,
    url,
    start,
    duration,
    copyVideo,
    maxWidth,
    maxHeight,
    videoBitrateKbps,
    maxFps,
    crf,
    audioIndex,
  ) {
    const session = sessions.get(id);
    if (!session || session.disposed) {
      return Promise.resolve({
        ok: false,
        rc: -1,
        ms: 0,
        bytes: 0,
        error: 'disposed',
        data: null,
        eof: false,
      });
    }
    const tuning = {
      maxWidth: Number(maxWidth) || 0,
      maxHeight: Number(maxHeight) || 0,
      videoBitrateKbps: Number(videoBitrateKbps) || 0,
      maxFps: Number(maxFps) || 0,
      crf: Number(crf) || 0,
      audioIndex: Number.isFinite(Number(audioIndex)) && Number(audioIndex) >= 0
        ? Math.floor(Number(audioIndex))
        : null,
    };
    const job = session.queue.then(() =>
      run(
        session,
        url,
        Number(start) || 0,
        Number(duration) || 3,
        Boolean(copyVideo),
        tuning,
      ),
    );
    session.queue = job.catch(() => {});
    return job;
  };

  host.playheadFfmpegDispose = function (id) {
    const session = sessions.get(id);
    if (!session) return;
    session.disposed = true;
    sessions.delete(id);
    try { session.abort.abort(); } catch (_) {}
    if (session.worker) {
      try { session.worker.terminate(); } catch (_) {}
      session.worker = null;
    }
    settle(session, {
      ok: false,
      rc: -1,
      ms: 0,
      bytes: 0,
      error: 'disposed',
      data: null,
      eof: false,
    });
  };

  host.playheadFfmpegAvailable = true;
  host.playheadFfmpegMultithreaded =
    typeof globalThis.crossOriginIsolated === 'boolean'
      ? globalThis.crossOriginIsolated
      : false;

  // Pure window planning is loadable by the Node test without a browser page.
  // The browser bundle never defines `module`, so this branch is dead there.
  if (typeof module !== 'undefined' && module.exports) {
    module.exports = {
      buildMkvWindow,
      encodeEbmlSize,
      parseCues,
      parseTracks,
      scanClusterTracks,
    };
  }
})();
