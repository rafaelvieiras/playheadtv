#!/usr/bin/env python3
"""Bench the web client's user journey in Chrome against the real backend.

The server and the Jellyfin instance are the ones stored in the desktop client's
connection (or passed by env). A same-origin proxy serves the built web bundle
and forwards API calls with the device token injected server-side, so the
browser never receives the real token and no CORS change is needed.

Every phase records wall time, browser rAF frame intervals, Chrome task/script/
layout timings (CDP Performance), JS heap and process RSS. The JSON report is
written to --out and is directly comparable, phase by phase, with the Dart
harness's PERF_JSON (client/integration_test/perf_journey_test.dart).

Run:
  tool/bench_web_journey.py --bundle <bundle-dir> \
      --out client/perf/baseline-web.json
"""
from __future__ import annotations

import argparse
import json
import os
import statistics
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import psutil
from playwright.sync_api import sync_playwright

PREFS_DEFAULT = Path.home() / ".local/share/io.github.rafaelvieiras.playheadtv.client/shared_preferences.json"
ROOT = Path(__file__).resolve().parents[2]
CHROME = os.environ.get("CHROME_PATH", "/usr/bin/google-chrome")


class RealProxy:
    def __init__(self, bundle: Path, backend: str, jellyfin: str, token: str, jelly_key: str, port: int,
                 log_path: Path | None = None):
        self.bundle = str(bundle.resolve())
        self.backend = backend.rstrip("/")
        self.jellyfin = jellyfin.rstrip("/")
        self.token = token
        self.jelly_key = jelly_key
        self.log_path = log_path
        self.port = port

    def start(self):
        outer = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, fmt, *args):
                pass

            def _log(self, tag, path):
                if outer.log_path is not None:
                    with open(outer.log_path, "a") as fh:
                        fh.write(f"{tag} {self.command} {path}\n")

            def _static(self, head=False):
                path = urllib.parse.urlparse(self.path).path
                if path == "/":
                    path = "/index.html"
                fs = os.path.normpath(os.path.join(outer.bundle, path.lstrip("/")))
                if not fs.startswith(outer.bundle) or not os.path.isfile(fs):
                    return False
                ctype = {
                    ".html": "text/html; charset=utf-8", ".js": "application/javascript",
                    ".json": "application/json", ".png": "image/png", ".wasm": "application/wasm",
                    ".ttf": "font/ttf", ".otf": "font/otf", ".svg": "image/svg+xml", ".css": "text/css",
                }.get(os.path.splitext(fs)[1], "application/octet-stream")
                data = open(fs, "rb").read()
                self.send_response(200)
                self.send_header("Content-Type", ctype)
                self.send_header("Content-Length", str(len(data)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                if not head:
                    self.wfile.write(data)
                return True

            def _jellyfin_url(self):
                u = urllib.parse.urlsplit(self.path)
                q = [(k, v) for (k, v) in urllib.parse.parse_qsl(u.query, keep_blank_values=True)
                     if k.lower() != "apikey"]
                q.append(("ApiKey", outer.jelly_key))
                return outer.jellyfin + u.path + "?" + urllib.parse.urlencode(q)

            def _proxy(self, head=False):
                path = urllib.parse.urlparse(self.path).path
                is_jf = path.startswith(("/Videos", "/Items", "/Audio", "/Users", "/System", "/Images"))
                target = self._jellyfin_url() if is_jf else outer.backend + self.path
                self._log("jf" if is_jf else "be", path)
                length = int(self.headers.get("Content-Length", "0") or 0)
                body = self.rfile.read(length) if length and not head else None
                req = urllib.request.Request(target, data=body, method=self.command)
                for h in ("Content-Type", "Accept", "Range", "If-None-Match", "If-Modified-Since",
                          "Accept-Language", "User-Agent"):
                    v = self.headers.get(h)
                    if v:
                        req.add_header(h, v)
                if not is_jf:
                    req.add_header("Authorization", "Bearer " + outer.token)
                try:
                    resp = urllib.request.urlopen(req, timeout=120)
                except urllib.error.HTTPError as e:
                    resp = e
                except Exception as e:
                    self.send_response(502)
                    data = b'{"error":"upstream unavailable"}'
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    if not head:
                        self.wfile.write(data)
                    self._log("err", type(e).__name__)
                    return
                status = getattr(resp, "status", getattr(resp, "code", 502))
                self.send_response(status)
                for h in ("Content-Type", "Content-Length", "Content-Range", "Accept-Ranges", "ETag",
                          "Cache-Control", "X-Epg-Revision", "Last-Modified", "Location"):
                    v = resp.headers.get(h)
                    if v is not None:
                        self.send_header(h, v)
                if resp.headers.get("Content-Length") is None:
                    self.send_header("Connection", "close")
                self.end_headers()
                if head:
                    try:
                        resp.close()
                    except Exception:
                        pass
                    return
                try:
                    while True:
                        chunk = resp.read(65536)
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                except (BrokenPipeError, ConnectionResetError):
                    pass
                finally:
                    try:
                        resp.close()
                    except Exception:
                        pass

            def do_GET(self):
                if self._static():
                    return
                self._proxy()

            def do_HEAD(self):
                if self._static(head=True):
                    return
                self._proxy(head=True)

            def do_POST(self):
                self._proxy()

            def do_PUT(self):
                self._proxy()

            def do_DELETE(self):
                self._proxy()

        ThreadingHTTPServer.allow_reuse_address = True
        self.httpd = ThreadingHTTPServer(("127.0.0.1", self.port), Handler)
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()
        return self

    def stop(self):
        self.httpd.shutdown()
        self.httpd.server_close()


class RssSampler(threading.Thread):
    def __init__(self, profile_dir: str):
        super().__init__(daemon=True)
        self.profile_dir = profile_dir
        self.stop_evt = threading.Event()
        self.samples: list[float] = []
        self.started = time.perf_counter()

    def rss_mb(self) -> float | None:
        total = 0
        found = False
        for proc in psutil.process_iter(["cmdline", "memory_info"]):
            try:
                cmd = proc.info["cmdline"] or []
                if any(self.profile_dir in part for part in cmd):
                    mi = proc.info["memory_info"]
                    if mi is not None:
                        total += mi.rss
                        found = True
            except (psutil.NoSuchProcess, psutil.AccessDenied):
                pass
        return round(total / 1048576.0, 1) if found else None

    def run(self):
        while not self.stop_evt.is_set():
            rss = self.rss_mb()
            if rss is not None:
                self.samples.append(rss)
            self.stop_evt.wait(0.2)

    def stop(self) -> list[float]:
        self.stop_evt.set()
        self.join(timeout=1)
        return self.samples


class Bench:
    def __init__(self, page, cdp, profile_dir: str):
        self.page = page
        self.cdp = cdp
        self.profile_dir = profile_dir
        self.phases: dict[str, dict] = {}
        self.logs: list[str] = []
        self.traces: list[dict] = []
        self.errors: list[str] = []
        self.phase: str | None = None
        self.phase_wall = 0.0
        self.phase_raf_start = 0.0
        self.phase_metrics: dict[str, float] = {}
        self.phase_sampler: RssSampler | None = None
        self.phase_marks: dict[str, int] = {}
        page.on("console", self._on_console)
        page.on("pageerror", lambda e: self.errors.append(str(e)))

    def _on_console(self, msg):
        text = msg.text
        if text.startswith("2026-") or text.startswith("playheadtv"):
            self.logs.append(text)
        elif text.startswith('{"window"'):
            try:
                self.traces.append(json.loads(text))
            except json.JSONDecodeError:
                pass

    def log_count(self, needle: str, since: int = 0) -> int:
        return sum(1 for line in self.logs[since:] if needle in line)

    def wait_log(self, needle: str, since: int = 0, timeout: float = 120.0) -> bool:
        end = time.perf_counter() + timeout
        while time.perf_counter() < end:
            if any(needle in line for line in self.logs[since:]):
                return True
            self.page.wait_for_timeout(100)
        return False

    def wait_text(self, needle: str, timeout: float = 120.0) -> str:
        end = time.perf_counter() + timeout
        while time.perf_counter() < end:
            try:
                text = self.body_text()
            except Exception:
                text = ""
            if needle in text:
                return text
            self.page.wait_for_timeout(100)
        raise TimeoutError(f"text not found: {needle!r}; current text={self.body_text()[:300]!r}")

    def body_text(self) -> str:
        return self.page.locator("body").inner_text()

    def click_text(self, text: str, timeout: float = 15.0, exact: bool = False) -> None:
        """Invoke a Flutter semantics button by its visible text (accessibility tap)."""
        end = time.perf_counter() + timeout
        while time.perf_counter() < end:
            try:
                ok = self.page.evaluate(
                    """(arg) => {
                      const norm = s => (s || '').replace(/\s+/g, ' ').trim();
                      const els = [...document.querySelectorAll('flt-semantics[role="button"], flt-semantics[role="link"]')];
                      const want = norm(arg.text);
                      const el = els.find(e => arg.exact ? norm(e.innerText) === want : norm(e.innerText).startsWith(want));
                      if (!el) return false;
                      el.click();
                      return true;
                    }""",
                    {"text": text, "exact": exact},
                )
                if ok:
                    return
            except Exception:
                pass
            self.page.wait_for_timeout(150)
        raise TimeoutError(f"semantics button not found: {text!r}; body={self.body_text()[:300]!r}")

    def enable_semantics(self):
        end = time.perf_counter() + 15
        while time.perf_counter() < end:
            try:
                self.page.evaluate("document.querySelector('flt-semantics-placeholder')?.click()")
            except Exception:
                pass
            try:
                if self.body_text().strip():
                    return
            except Exception:
                pass
            self.page.wait_for_timeout(150)

    def _metrics(self) -> dict[str, float]:
        vals = {m["name"]: m["value"] for m in self.cdp.send("Performance.getMetrics")["metrics"]}
        return vals

    def begin(self, name: str):
        self.phase = name
        self.phase_wall = time.perf_counter()
        self.phase_marks = {}
        self.phase_metrics = self._metrics()
        self.phase_raf_start = self.page.evaluate(
            "window.__benchPhaseStart = performance.now(); window.__benchHeap=[]; window.__benchPhaseStart"
        )
        self.phase_sampler = RssSampler(self.profile_dir)
        self.phase_sampler.start()

    def mark(self, name: str):
        self.phase_marks[name] = int(round((time.perf_counter() - self.phase_wall) * 1000))

    def end(self):
        name = self.phase
        wall_ms = int(round((time.perf_counter() - self.phase_wall) * 1000))
        metrics = self._metrics()
        try:
            data = self.page.evaluate(
                """() => {
                  const s = window.__benchPhaseStart || 0;
                  const times = (window.__raf || []).filter(t => t >= s);
                  const deltas = [];
                  for (let i = 1; i < times.length; i++) deltas.push(times[i] - times[i-1]);
                  return {frames: times.length, deltas, heap: window.__benchHeap || []};
                }"""
            )
        except Exception:
            data = {"frames": 0, "deltas": [], "heap": []}
        rss = self.phase_sampler.stop() if self.phase_sampler else []
        deltas = sorted(data["deltas"])
        def pct(p, arr=deltas):
            if not arr:
                return 0.0
            return round(arr[min(len(arr)-1, round((len(arr)-1)*p))], 2)
        def d(name, scale=1.0):
            return round((metrics.get(name, 0) - self.phase_metrics.get(name, 0)) * scale, 2)
        heap_samples = data["heap"]
        heap_vals = [h[1] for h in heap_samples] if heap_samples else []
        rss_vals = [v for v in rss if v is not None]
        rss_start = rss_vals[0] if rss_vals else None
        rss_end = rss_vals[-1] if rss_vals else None
        peak_rss = max(rss_vals) if rss_vals else None
        self.phases[name] = {
            "wall_ms": wall_ms,
            "frames": data["frames"],
            "jank_frames": sum(1 for x in deltas if x > 25.0),
            "frame_total_ms": {
                "avg": round(statistics.mean(deltas), 2) if deltas else 0,
                "p95": pct(0.95),
                "max": round(deltas[-1], 2) if deltas else 0,
            },
            "browser": {
                "task_ms": d("TaskDuration", 1000),
                "script_ms": d("ScriptDuration", 1000),
                "layout_ms": d("LayoutDuration", 1000),
                "style_ms": d("RecalcStyleDuration", 1000),
                "layout_count": int(d("LayoutCount")),
                "nodes": int(metrics.get("Nodes", 0)),
                "documents": int(metrics.get("Documents", 0)),
                "js_heap_mb": round(metrics.get("JSHeapUsedSize", 0) / 1048576.0, 2),
                "js_heap_total_mb": round(metrics.get("JSHeapTotalSize", 0) / 1048576.0, 2),
                "dom_nodes": int(metrics.get("Nodes", 0)),
                "listeners": int(metrics.get("JSEventListeners", 0)),
            },
            "memory_mb": {
                "browser_rss_start": rss_start,
                "browser_rss_end": rss_end,
                "browser_rss_peak": peak_rss,
                "browser_rss_samples": rss_vals,
                "js_heap_start": round(self.phase_metrics.get("JSHeapUsedSize", 0) / 1048576.0, 2),
                "js_heap_end": round(metrics.get("JSHeapUsedSize", 0) / 1048576.0, 2),
                "js_heap_peak": max(heap_vals) if heap_vals else round(metrics.get("JSHeapUsedSize", 0) / 1048576.0, 2),
                "js_heap_samples": heap_vals,
                "sample_interval_ms": 200,
            },
            **({"marks_ms": self.phase_marks} if self.phase_marks else {}),
        }
        self.phase = None


def pick_playable_channel(proxy_url: str) -> tuple[str, int] | None:
    """Pick a channel whose current programme the browser engine can play."""
    now = int(time.time() * 1000)
    with urllib.request.urlopen(proxy_url + "/channels", timeout=30) as r:
        channels = json.load(r)
    ids = ",".join(c["id"] for c in channels)
    q = urllib.parse.urlencode({"channels": ids, "start": now - 60000, "end": now + 60000})
    with urllib.request.urlopen(proxy_url + "/epg?" + q, timeout=30) as r:
        entries = json.load(r)
    by_id = {c["id"]: c for c in channels}
    for e in sorted(entries, key=lambda x: by_id.get(x.get("channel_id"), {}).get("number", 9999)):
        if e.get("kind") != "program" or not (e.get("start_at", 0) <= now < e.get("end_at", 0)):
            continue
        v = (e.get("video_codec") or "").lower()
        a = (e.get("audio_codec") or "").lower()
        cont = (e.get("container") or "").lower()
        if ("mp4" in cont or "mov" in cont) and v in ("h264", "avc", "hevc") and a in ("aac", "mp3"):
            return e["channel_id"], by_id[e["channel_id"]]["number"]
        if "webm" in cont and v in ("vp8", "vp9", "av1") and a in ("opus", "vorbis", "", "none"):
            return e["channel_id"], by_id[e["channel_id"]]["number"]
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bundle", required=True, type=Path)
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--prefs", type=Path, default=PREFS_DEFAULT)
    ap.add_argument("--port", type=int, default=0)
    ap.add_argument("--profile-dir", type=Path)
    ap.add_argument("--log", type=Path)
    args = ap.parse_args()

    prefs = json.loads(args.prefs.read_text())
    backend = prefs["flutter.connection_playhead_base_url"]
    jellyfin = prefs["flutter.connection_jellyfin_url"]
    token = prefs["flutter.connection_playhead_device_token"]
    jelly_key = prefs["flutter.connection_jellyfin_api_key"]

    profile_dir = args.profile_dir or Path(f"/tmp/ptv-web-bench-{os.getpid()}")
    profile_dir.mkdir(parents=True, exist_ok=True)
    proxy = RealProxy(args.bundle, backend, jellyfin, token, jelly_key, args.port, args.log).start()
    port = proxy.httpd.server_address[1]
    base = f"http://127.0.0.1:{port}"
    # Warm the real backend (and the local proxy path) before the timed cold boot:
    # the production DB can make the first /epg/meta of a burst slower than the
    # client's 10 s boot timeout, which would measure an error screen instead.
    for prime_path in ("/version", "/epg/meta"):
        with urllib.request.urlopen(base + prime_path, timeout=30) as _r:
            _r.read()
    query = urllib.parse.urlencode({
        "playhead_base_url": base,
        "jellyfin_url": base,
        "jellyfin_api_key": "demo-key",
        "playhead_device_token": "demo-token",
        "log_level": "info",
    })
    url = f"{base}/?{query}"

    report: dict = {"suite": "bench_web_journey", "env": {"os": "web-chrome", "viewport": "1280x720",
                                                       "headless": True,
                                                       "backend": "<configured backend>",
                                                       "url_origin": "<local proxy>"}, "phases": {}, "errors": []}
    try:
        with sync_playwright() as pw:
            ctx = pw.chromium.launch_persistent_context(
                str(profile_dir), executable_path=CHROME, headless=True,
                viewport={"width": 1280, "height": 720},
                args=["--no-sandbox", "--disable-dev-shm-usage", "--enable-precise-memory-info",
                      "--disable-background-timer-throttling", "--disable-renderer-backgrounding",
                      "--disable-backgrounding-occluded-windows"],
            )
            page = ctx.pages[0] if ctx.pages else ctx.new_page()
            cdp = ctx.new_cdp_session(page)
            cdp.send("Performance.enable")
            page.add_init_script(
                """window.__raf = [];
(function loop(t) { window.__raf.push(t); if (window.__raf.length > 30000) window.__raf.splice(0, 1000); requestAnimationFrame(loop); })(performance.now());
window.__benchHeap = [];
setInterval(function () {
  if (performance.memory) window.__benchHeap.push([performance.now(), Math.round(performance.memory.usedJSHeapSize / 104857.6) / 10]);
}, 200);"""
            )
            bench = Bench(page, cdp, str(profile_dir))
            t_goto = time.perf_counter()
            bench.begin("boot_to_mosaic")
            page.goto(url, wait_until="load", timeout=60000)
            page.wait_for_timeout(800)
            # The mosaic is usable when the Settings tile and a channel name are in
            # the semantics tree; before that it is the loading spinner. Keep
            # clicking the semantics placeholder until that tree exists: a click
            # before the overlay is ready is a no-op.
            end = time.perf_counter() + 120
            while time.perf_counter() < end:
                try:
                    page.evaluate("document.querySelector('flt-semantics-placeholder')?.click()")
                    text = bench.body_text()
                    lines = [line.strip() for line in text.splitlines() if line.strip()]
                    if "Settings" in lines and any(line != "Settings" for line in lines):
                        break
                except Exception:
                    pass
                page.wait_for_timeout(150)
            else:
                raise TimeoutError("mosaic never became visible; text=" + repr(bench.body_text()[:400]))
            bench.mark("mosaic_tiles")
            bench.end()

            # The cold guide sync is the elephant on the real web client: wait for
            # its completion marker (the sync log) before calling the app usable.
            cold_since = 0
            bench.begin("cold_sync")
            ok = bench.wait_log("guide refreshed", since=cold_since, timeout=120)
            if not ok:
                bench.mark("sync_timeout")
            else:
                bench.mark("guide_refreshed")
            page.wait_for_timeout(400)
            bench.end()

            bench.begin("mosaic_navigate")
            for key in ["ArrowRight", "ArrowDown", "ArrowLeft", "ArrowUp"] * 2:
                page.keyboard.press(key)
                page.wait_for_timeout(90)
            bench.end()

            bench.begin("mosaic_open_channel")
            since = len(bench.logs)
            page.keyboard.press("Enter")
            end = time.perf_counter() + 30
            state = ""
            while time.perf_counter() < end:
                text = bench.body_text()
                if "cannot be played on this device" in text or "ERROR:" in text:
                    state = "unplayable"
                    break
                if any("channel on air" in l for l in bench.logs[since:]):
                    state = "on_air"
                    break
                page.wait_for_timeout(100)
            bench.mark(state or "timeout")
            page.wait_for_timeout(250)
            bench.end()
            report["cold_channel_state"] = state

            bench.begin("player_to_mosaic")
            page.keyboard.press("Escape")
            bench.wait_text("Settings", timeout=15)
            page.wait_for_timeout(200)
            bench.end()

            # Settings and its sub-pages on the web build (same pages as native,
            # browser-specific diagnostics and no exit/fullscreen rows).
            bench.begin("settings_open")
            page.keyboard.press("ArrowLeft")
            page.wait_for_timeout(150)
            page.keyboard.press("Enter")
            bench.wait_text("Connection Media server", timeout=15)
            bench.end()

            bench.begin("settings_scroll")
            page.mouse.move(640, 500)
            page.mouse.wheel(0, 700)
            page.wait_for_timeout(350)
            bench.end()

            bench.begin("setup_open")
            bench.click_text("Connection")
            bench.wait_text("Test connection", timeout=15)
            bench.end()
            bench.begin("setup_back")
            bench.click_text("Back", exact=True)
            bench.wait_text("Connection Media server", timeout=15)
            bench.end()

            bench.begin("server_url_open")
            bench.click_text("Server")
            bench.wait_text("Continue", timeout=15)
            bench.end()
            bench.begin("server_url_back")
            bench.click_text("Back", exact=True)
            bench.wait_text("Connection Media server", timeout=15)
            bench.end()

            bench.begin("controls_mapping_open")
            bench.click_text("Remap controls")
            bench.wait_text("Restore defaults", timeout=15)
            bench.end()
            bench.begin("controls_mapping_navigate")
            for _ in range(4):
                page.keyboard.press("ArrowDown")
                page.wait_for_timeout(80)
            page.keyboard.press("ArrowUp")
            page.wait_for_timeout(150)
            bench.end()
            bench.begin("controls_mapping_back")
            bench.click_text("Back", exact=True)
            bench.wait_text("Connection Media server", timeout=15)
            bench.end()

            bench.begin("offline_cache_open")
            bench.click_text("Offline cache")
            bench.wait_text("When the schedule runs out", timeout=15)
            bench.end()
            bench.begin("offline_cache_toggle")
            bench.click_text("When the schedule runs out")
            page.wait_for_timeout(350)
            bench.end()
            bench.begin("offline_cache_back")
            bench.click_text("Back", exact=True)
            bench.wait_text("Connection Media server", timeout=15)
            bench.end()

            bench.begin("plugins_open")
            bench.click_text("Plugins")
            bench.wait_text("Plugins", timeout=15)
            page.wait_for_timeout(500)
            bench.end()
            bench.begin("plugins_back")
            bench.click_text("Back", exact=True)
            bench.wait_text("Connection Media server", timeout=15)
            bench.end()

            bench.begin("diagnostics_open")
            bench.click_text("Diagnostics")
            bench.wait_text("Recent log", timeout=15)
            bench.end()
            bench.begin("diagnostics_action")
            bench.click_text("Recent log")
            bench.wait_text("Close", timeout=15)
            bench.end()
            bench.begin("diagnostics_close_dialog")
            bench.click_text("Close", exact=True)
            bench.wait_text("Recent log", timeout=15)
            bench.end()
            bench.begin("diagnostics_back")
            bench.click_text("Back", exact=True)
            bench.wait_text("Connection Media server", timeout=15)
            bench.end()
            bench.begin("settings_close")
            bench.click_text("Back", exact=True)
            bench.wait_text("Settings", timeout=15)
            page.wait_for_timeout(250)
            bench.end()

            # Re-open the live player on a channel the browser can actually decode.
            playable = pick_playable_channel(base)
            if playable:
                chan_id, chan_num = playable
                page.evaluate(
                    "(id) => localStorage.setItem('flutter.last_watched_channel_id', JSON.stringify(id))",
                    chan_id,
                )
                bench.begin("live_boot_to_player")
                since = len(bench.logs)
                page.reload(wait_until="commit", timeout=60000)
                ok = bench.wait_log("channel on air", since=since, timeout=90)
                bench.mark("channel_on_air" if ok else "timeout")
                page.wait_for_timeout(200)
                bench.end()
                # Semantics are only needed for the later text assertions; they
                # are not part of the boot measurement.
                end_sem = time.perf_counter() + 15
                while time.perf_counter() < end_sem:
                    try:
                        page.evaluate("document.querySelector('flt-semantics-placeholder')?.click()")
                        if bench.body_text().strip():
                            break
                    except Exception:
                        pass
                    page.wait_for_timeout(150)

                bench.begin("osd_open")
                page.keyboard.press("Enter")
                page.wait_for_timeout(500)
                bench.end()

                bench.begin("osd_focus_navigate")
                for key in ["ArrowLeft", "ArrowRight", "ArrowDown", "ArrowUp", "ArrowLeft"]:
                    page.keyboard.press(key)
                    page.wait_for_timeout(90)
                page.keyboard.press("Escape")
                page.wait_for_timeout(200)
                bench.end()

                bench.begin("epg_open")
                page.keyboard.press("Enter")
                page.wait_for_timeout(250)
                page.keyboard.press("Enter")
                page.wait_for_timeout(1200)
                bench.end()

                bench.begin("epg_navigate")
                for key in ["ArrowDown"] * 6 + ["ArrowRight"] * 4 + ["ArrowUp"] * 3 + ["ArrowLeft"] * 2:
                    page.keyboard.press(key)
                    page.wait_for_timeout(90)
                bench.end()

                bench.begin("epg_details")
                page.keyboard.down("Enter")
                page.wait_for_timeout(750)
                page.keyboard.up("Enter")
                page.wait_for_timeout(250)
                bench.end()

                bench.begin("epg_close")
                page.keyboard.press("Escape")
                page.wait_for_timeout(400)
                bench.end()

                bench.begin("dimmer_toggle")
                page.keyboard.press("Enter")
                page.wait_for_timeout(250)
                page.keyboard.press("ArrowLeft")
                page.wait_for_timeout(120)
                page.keyboard.press("ArrowRight")
                page.wait_for_timeout(120)
                page.keyboard.press("Enter")
                page.wait_for_timeout(350)
                bench.end()

                bench.begin("dimmer_dialog")
                page.keyboard.press("ArrowRight")
                page.wait_for_timeout(150)
                page.keyboard.press("Enter")
                page.wait_for_timeout(350)
                page.keyboard.press("ArrowLeft")
                page.keyboard.press("ArrowLeft")
                page.wait_for_timeout(150)
                page.keyboard.press("Escape")
                page.wait_for_timeout(300)
                bench.end()

                bench.begin("debug_overlay")
                page.keyboard.press("d")
                page.wait_for_timeout(600)
                page.keyboard.press("d")
                page.wait_for_timeout(200)
                bench.end()

                bench.begin("channel_change")
                since = len(bench.logs)
                page.keyboard.press("ArrowUp")
                end = time.perf_counter() + 20
                while time.perf_counter() < end:
                    lines = bench.logs[since:]
                    if any("cannot play" in l or "channel on air" in l or "ERROR:" in l for l in lines):
                        break
                    page.wait_for_timeout(150)
                page.wait_for_timeout(250)
                bench.end()

                bench.begin("channel_digit_jump")
                since = len(bench.logs)
                page.keyboard.press("5")
                page.keyboard.press("0")
                end = time.perf_counter() + 25
                while time.perf_counter() < end:
                    if any("channel on air" in l for l in bench.logs[since:]):
                        break
                    page.wait_for_timeout(150)
                page.wait_for_timeout(250)
                bench.end()

                bench.begin("live_back_to_mosaic")
                page.keyboard.press("Escape")
                bench.wait_text("Settings", timeout=15)
                page.wait_for_timeout(200)
                bench.end()

            report["phases"] = bench.phases
            report["errors"] = bench.errors
            if bench.traces:
                report["trace"] = bench.traces
            report["env"]["chrome"] = page.evaluate("navigator.userAgent")
            ctx.close()
    finally:
        proxy.stop()
    args.out.write_text(json.dumps(report, indent=2) + "\n")
    print(f"wrote {args.out} ({len(report['phases'])} phases)")


if __name__ == "__main__":
    main()
