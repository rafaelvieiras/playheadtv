// Runs FFmpeg (@ffmpeg/core 0.13.0 or @ffmpeg/core-mt 0.13.0) in a dedicated
// worker. The multi-threaded core is used when the page is cross-origin
// isolated (SharedArrayBuffer available), with the single-threaded core as the
// fallback. Matroska requests arrive as the original Info/Tracks plus the byte
// range of the requested clusters (prepared by the page, see
// playhead_transcoder.js); other sources keep the lazy-file path where the
// worker itself reads the URL. Each request returns one fragmented MP4 window
// the page appends to a MediaSource.
import { buildTranscodeArgs } from './transcode_args.js';

let corePromise = null;
let lastLogs = [];
let bridge = null;
let nextXhrId = 1;

function setupBridge(shared) {
  if (!shared) return;
  const control = new Int32Array(shared, 0, 8);
  const bytes = new Uint8Array(shared);

  class BridgeXHR {
    constructor() {
      this.status = 0;
      this.response = null;
      this.responseText = '';
      this.responseType = '';
      this._method = 'GET';
      this._url = '';
      this._headers = {};
      this._responseHeaders = {};
    }
    open(method, url) {
      this._method = String(method || 'GET').toUpperCase();
      this._url = String(url);
    }
    setRequestHeader(name, value) {
      this._headers[String(name)] = String(value);
    }
    getResponseHeader(name) {
      const value = this._responseHeaders[String(name).toLowerCase()];
      return value === undefined ? null : String(value);
    }
    overrideMimeType() {}
    send() {
      Atomics.store(control, 0, 0);
      self.postMessage({
        type: 'xhr',
        id: nextXhrId++,
        method: this._method,
        url: this._url,
        headers: this._headers,
      });
      while (Atomics.load(control, 0) === 0) {
        Atomics.wait(control, 0, 0);
      }
      const state = Atomics.load(control, 0);
      const metaLength = Atomics.load(control, 1);
      const bodyLength = Atomics.load(control, 2);
      const status = Atomics.load(control, 3);
      let meta = {};
      try {
        let json = '';
        for (let i = 0; i < metaLength; i++) {
          json += String.fromCharCode(bytes[32 + i]);
        }
        meta = JSON.parse(json);
      } catch (_) {}
      this.status = status || (meta && meta.status) || 0;
      this._responseHeaders = (meta && meta.headers) || {};
      if (state < 0 || (meta && meta.error)) {
        throw new Error('media range request failed');
      }
      const body = bytes.slice(4096, 4096 + bodyLength);
      this.response = body.buffer;
      if (this.responseType !== 'arraybuffer') {
        this.responseText = new TextDecoder().decode(body);
      }
    }
  }

  bridge = { control, bytes };
  globalThis.XMLHttpRequest = BridgeXHR;
}

async function loadCoreVariant(multithreaded) {
  const module = multithreaded
    ? await import('./mt/ffmpeg-core.js')
    : await import('./ffmpeg-core.js');
  const createFFmpegCore = module.default;
  const core = await createFFmpegCore({
    locateFile: (path, prefix) => {
      if (!path.endsWith('.wasm')) return prefix + path;
      const name = path.split('/').pop();
      return new URL(
        multithreaded ? `./mt/${name}` : `./${name}`,
        import.meta.url,
      ).href;
    },
  });
  // The core-mt build preallocates a pthread pool (32 workers after the build
  // patch). Cap FFmpeg's own threads at 4 so phones keep memory and CPU bounded.
  const threads = Math.max(
    2,
    Math.min(4, (self.navigator && self.navigator.hardwareConcurrency) || 4),
  );
  if (typeof core.setThreads === 'function') core.setThreads(threads);
  core.setLogger((event) => {
    const line = String(event && event.message !== undefined ? event.message : event).trim();
    if (!line) return;
    lastLogs.push(line);
    if (lastLogs.length > 24) lastLogs.shift();
  });
  core.setProgress(() => {});
  return core;
}

function loadCore() {
  if (!corePromise) {
    const multithreaded = self.crossOriginIsolated === true;
    corePromise = loadCoreVariant(multithreaded).catch((error) => {
      if (!multithreaded) throw error;
      lastLogs.push(`multi-threaded FFmpeg core failed; using single-threaded: ${error}`);
      return loadCoreVariant(false);
    });
  }
  return corePromise;
}

function joinParts(parts) {
  let total = 0;
  for (const part of parts) total += part.length;
  const joined = new Uint8Array(total);
  let offset = 0;
  for (const part of parts) {
    joined.set(part, offset);
    offset += part.length;
  }
  return joined;
}

async function transcode(message) {
  const { id, url, start, duration } = message;
  const started = performance.now();
  let core;
  let input = null;
  let output = null;
  try {
    core = await loadCore();
    lastLogs = [];
    input = `in_${id}.mkv`;
    output = `out_${id}.mp4`;
    if (message.parts) {
      core.FS.writeFile(`/${input}`, joinParts(message.parts));
    } else {
      core.FS.createLazyFile('/', input, url, true, false);
    }
    const args = buildTranscodeArgs({
      ...message,
      url,
      start,
      duration,
      inputName: input,
      outputName: output,
    });
    const rc = await core.exec(...args);
    let data = null;
    if (rc === 0) {
      data = core.FS.readFile(`/${output}`);
      if (data && data.length === 0) data = null;
    }
    const ok = rc === 0 && data !== null;
    self.postMessage(
      {
        id,
        type: 'done',
        ok,
        rc,
        ms: Math.round(performance.now() - started),
        bytes: data ? data.length : 0,
        error: ok ? '' : lastLogs.slice(-30).join(' | ') || `ffmpeg exited ${rc}`,
        timelineStart:
          message.timelineStart !== undefined && message.timelineStart !== null
            ? Number(message.timelineStart)
            : null,
        timelineEnd:
          message.timelineEnd !== undefined && message.timelineEnd !== null
            ? Number(message.timelineEnd)
            : null,
        data,
      },
      data ? [data.buffer] : [],
    );
  } catch (error) {
    self.postMessage({
      id,
      type: 'done',
      ok: false,
      rc: -1,
      ms: Math.round(performance.now() - started),
      bytes: 0,
      error: String((error && (error.stack || error.message)) || error).slice(0, 1200),
      data: null,
    });
  } finally {
    if (core) {
      for (const name of [input, output]) {
        if (!name) continue;
        try { core.FS.unlink(`/${name}`); } catch (_) {}
      }
    }
  }
}

self.onmessage = (event) => {
  const message = event.data;
  if (!message) return;
  if (message.type === 'init') {
    setupBridge(message.shared);
    return;
  }
  if (message.type === 'transcode') {
    transcode(message);
  }
};
