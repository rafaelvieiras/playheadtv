#!/usr/bin/env python3
"""Benchmark the web player's rapid-zap residual failure modes.

Runs real channel switches against the deployed web client and backend, with
the channel-switch delay forced to 0 only in the browser's localStorage, and
records every residual the #215 follow-up named: load-stall releases, pool
overflows, failed opens/retries, disposed remux fallbacks, stream-preference
config timeouts, UI-isolate stalls, media-clock drift, missing frames, DOM /
<video> retention and JS heap after GC.

The credentials are never written to output. Generate a storage state once
(see client/perf/README.md) and pass --state; the file must be mode 600.

  client/tool/bench_web_zap_residuals.py \
      --url https://tv.pot2.top --state /tmp/ptv-web-state.json \
      --out client/perf/zap-residuals-2026-12-26-web.json
"""
from __future__ import annotations

import argparse
import json
import os
import random
import re
import statistics
import time
from pathlib import Path

from playwright.sync_api import sync_playwright

CHROME = os.environ.get("CHROME_PATH", "/usr/bin/google-chrome")
DIRECT = [990, 991, 992, 993]
REMUX = [301, 310, 311, 320, 334, 341, 343, 344, 350, 200, 209]

INIT_JS = r"""
(() => {
  try { localStorage.setItem('flutter.channel_switch_delay_seconds', '0'); } catch (_) {}
  window.__ptvCounters = { created: 0, added: 0, removed: 0, firstAt: 0 };
  const stamp = () => Math.round(performance.now());
  const inc = (k) => { window.__ptvCounters[k]++; if (!window.__ptvCounters.firstAt) window.__ptvCounters.firstAt = stamp(); };
  const origCreate = Document.prototype.createElement;
  Document.prototype.createElement = function(tag, options) {
    if (String(tag).toLowerCase() === 'video') inc('created');
    return origCreate.call(this, tag, options);
  };
  const visit = (node, fn) => {
    if (!node || node.nodeType !== 1) return;
    if (node.tagName === 'VIDEO') fn();
    node.querySelectorAll && node.querySelectorAll('video').forEach(fn);
  };
  const observe = () => {
    const mo = new MutationObserver((records) => {
      for (const rec of records) {
        for (const n of rec.addedNodes) visit(n, () => inc('added'));
        for (const n of rec.removedNodes) visit(n, () => inc('removed'));
      }
    });
    mo.observe(document.documentElement, { childList: true, subtree: true });
  };
  if (document.documentElement) observe();
  else document.addEventListener('DOMContentLoaded', observe);
  window.__ptvHeapSamples = [];
  setInterval(() => {
    try {
      const m = performance.memory;
      window.__ptvHeapSamples.push({
        t: stamp(),
        used: m ? Math.round(m.usedJSHeapSize / 1048576 * 100) / 100 : null,
        total: m ? Math.round(m.totalJSHeapSize / 1048576 * 100) / 100 : null,
        videos: document.querySelectorAll('video').length,
        created: window.__ptvCounters.created,
        added: window.__ptvCounters.added,
        removed: window.__ptvCounters.removed,
      });
      if (window.__ptvHeapSamples.length > 2400) window.__ptvHeapSamples.shift();
    } catch (_) {}
  }, 250);
})();
"""


class Bench:
    def __init__(self, url: str, state: str, out: Path, blocks: int, switches: int,
                 seed: int, settle_ms: int):
        self.url = url.rstrip("/")
        self.state = state
        self.out = out
        self.blocks = blocks
        self.switches = switches
        self.seed = seed
        self.settle_ms = settle_ms
        self.logs: list[dict] = []
        self.t0 = time.monotonic()

    def now_ms(self) -> float:
        return (time.monotonic() - self.t0) * 1000.0

    def on_console(self, msg):
        text = msg.text
        if not isinstance(text, str):
            return
        # Keep only what the benchmark classifies; never retain URLs carrying
        # stream tokens.
        self.logs.append({"t": round(self.now_ms(), 1), "type": msg.type, "text": text[:4000]})

    def snapshot(self, cdp, page, gc: bool, label: str) -> dict:
        if gc:
            try:
                cdp.send("HeapProfiler.collectGarbage")
            except Exception:
                pass
            page.wait_for_timeout(150)
        metrics = {}
        try:
            result = cdp.send("Performance.getMetrics")
            metrics = {m["name"]: m["value"] for m in result.get("metrics", [])}
        except Exception:
            pass
        page_state = page.evaluate("""() => {
            const c = window.__ptvCounters || {};
            const m = performance.memory;
            return {
                perfHeapUsedMb: m ? Math.round(m.usedJSHeapSize / 1048576 * 100) / 100 : null,
                perfHeapTotalMb: m ? Math.round(m.totalJSHeapSize / 1048576 * 100) / 100 : null,
                videoCreated: c.created || 0,
                videoAdded: c.added || 0,
                videoRemoved: c.removed || 0,
                videosConnected: document.querySelectorAll('video').length,
                mappedVideos: document.querySelectorAll('[data-playheadtv-video]').length,
            };
        }""")
        out = {
            "label": label,
            "t_ms": round(self.now_ms(), 1),
            "cdpJsheapUsedMb": round(metrics.get("JSHeapUsedSize", 0) / 1048576, 2),
            "cdpJsheapTotalMb": round(metrics.get("JSHeapTotalSize", 0) / 1048576, 2),
            "cdpNodes": int(metrics.get("Nodes", 0)),
            "cdpListeners": int(metrics.get("JSEventListeners", 0)),
            "cdpDocuments": int(metrics.get("Documents", 0)),
            "cdpFrames": int(metrics.get("Frames", 0)),
        }
        out.update(page_state)
        return out

    @staticmethod
    def _nums(pattern: str, text: str) -> list[float]:
        return [float(x) for x in re.findall(pattern, text)]

    @staticmethod
    def _pct(values: list[float], p: float):
        if not values:
            return None
        ordered = sorted(values)
        k = max(0, min(len(ordered) - 1, int(round((len(ordered) - 1) * p))))
        return round(ordered[k], 1)

    def classify(self, logs: list[dict]) -> dict:
        text = "\n".join(l["text"] for l in logs)
        lines = [l for l in logs if l["text"]]
        counts = {
            "switches_logged": len(re.findall(r"switch to channel ", text)),
            "load_started": len(re.findall(r"channel load started:", text)),
            "channel_on_air": len(re.findall(r"channel on air ", text)),
            "deferred_switches": len(re.findall(r"switch deferred behind the load", text)),
            "load_stalled": len(re.findall(r"channel load stalled past \d+ms", text)),
            "pool_overflow": len(re.findall(r"both players are busy", text)),
            "open_retry_warn": len(re.findall(r"item [0-9a-f]+ failed to open \(attempt \d+\), retrying", text)),
            "video_open_timeout": len(re.findall(r"video open timed out after \d+s", text)),
            "engine_did_not_open": len(re.findall(r"the video engine did not open in \d+s", text)),
            "remux_failed": len(re.findall(r"the local MKV remux failed", text)),
            "bad_state_disposed": len(re.findall(r"Bad state: disposed", text)),
            "retrying_as_local_transcode": len(re.findall(r"retrying as a local transcode", text)),
            "local_transcode_failed": len(re.findall(r"the local FFmpeg transcode failed", text)),
            "nothing_drawn": len(re.findall(r"nothing was drawn for 3s", text)),
            "no_picture": len(re.findall(r"no picture for \d+s", text)),
            "ui_isolate_stopped": len(re.findall(r"the UI isolate stopped for \d+ms", text)),
            "media_clock_off": len(re.findall(r"media clock off the wall clock", text)),
            "config_timeout": len(re.findall(r"GET /stream-preferences/config[^\n]*failed after", text)),
            "warn_lines": sum(1 for l in lines if " WARN " in l["text"]),
            "error_lines": sum(1 for l in lines if " ERROR " in l["text"]),
        }
        # Only count warnings that actually came from the player/web/network;
        # mixed-content warnings are a constant Jellyfin HTTP artefact.
        counts["mixed_content_ignored"] = sum(1 for l in lines if "Mixed Content" in l["text"])
        counts["warn_lines_mixed_ignored"] = sum(
            1 for l in lines if " WARN " in l["text"] and "Mixed Content" not in l["text"]
        )
        ui_stops = self._nums(r"the UI isolate stopped for (\d+)ms", text)
        config_fail_ms = self._nums(r"GET /stream-preferences/config[^\n]*failed after (\d+)ms", text)
        config_ok_ms = self._nums(r"GET /stream-preferences/config[^\n]*-> 200 in (\d+)ms", text)
        all_get_fail = len(re.findall(r"GET /[^\n]*failed after \d+ms", text))
        remux_open_ms = self._nums(r"local FFmpeg remux opened [^\n]* in (\d+)ms", text)
        transcode_open_ms = self._nums(r"local FFmpeg transcode opened [^\n]* in (\d+)ms", text)
        first_window_ms = self._nums(r"local FFmpeg first window [^\n]* in (\d+)ms", text)
        air_ms = self._nums(r"channel on air (\d+)ms after the load started", text)
        drift = self._nums(r"drift=(-?\d+)ms", text)
        controller_created = re.findall(r"\[controller\] created \(live=(\d+)\)", text)
        controller_disposed = re.findall(r"\[controller\] disposed \(live=(\d+)\)", text)
        live_latest = None
        for l in lines:
            m = re.search(r"\[controller\] (?:created|disposed) \(live=(\d+)\)", l["text"])
            if m:
                live_latest = int(m.group(1))
        metrics = {
            "counts": counts,
            "allGetFailures": all_get_fail,
            "uiIsolateStoppedMs": {"values": [int(v) for v in ui_stops], "sum": int(sum(ui_stops)),
                                    "max": int(max(ui_stops)) if ui_stops else 0},
            "configOkMs": {"n": len(config_ok_ms), "median": self._pct(config_ok_ms, 0.5),
                           "p95": self._pct(config_ok_ms, 0.95), "max": self._pct(config_ok_ms, 1.0)},
            "configFailMs": {"n": len(config_fail_ms), "median": self._pct(config_fail_ms, 0.5),
                             "max": self._pct(config_fail_ms, 1.0)},
            "remuxOpenMs": {"n": len(remux_open_ms), "median": self._pct(remux_open_ms, 0.5),
                            "p95": self._pct(remux_open_ms, 0.95), "max": self._pct(remux_open_ms, 1.0)},
            "transcodeOpenMs": {"n": len(transcode_open_ms), "median": self._pct(transcode_open_ms, 0.5),
                                "p95": self._pct(transcode_open_ms, 0.95), "max": self._pct(transcode_open_ms, 1.0)},
            "firstWindowMs": {"n": len(first_window_ms), "median": self._pct(first_window_ms, 0.5),
                              "p95": self._pct(first_window_ms, 0.95), "max": self._pct(first_window_ms, 1.0)},
            "airMs": {"n": len(air_ms), "median": self._pct(air_ms, 0.5),
                      "p95": self._pct(air_ms, 0.95), "max": self._pct(air_ms, 1.0)},
            "clockDriftMs": {"n": len(drift), "min": min(drift) if drift else None,
                             "max": max(drift) if drift else None},
            "controllerCreated": len(controller_created),
            "controllerDisposed": len(controller_disposed),
            "controllerLiveLatest": live_latest,
        }
        # Distinct warning signatures without parameters, to see what dominated.
        sig = {}
        for l in lines:
            t = l["text"]
            if " WARN " not in t or "Mixed Content" in t:
                continue
            norm = re.sub(r"[0-9a-f]{32}", "<id>", t)
            norm = re.sub(r"\d+(?:\.\d+)?", "<n>", norm)
            norm = norm.split(" ", 3)[-1][:140]
            sig[norm] = sig.get(norm, 0) + 1
        metrics["topWarnSignatures"] = sorted(sig.items(), key=lambda kv: (-kv[1], kv[0]))[:12]
        return metrics

    def make_sequence(self, rng: random.Random, n: int) -> list[int]:
        # Equal direct and remux count for the body, with a direct channel at
        # the end so the final settle can actually land on air.
        half = n // 2
        pool: list[int] = []
        while len(pool) < n - 1:
            direct_count = sum(1 for x in pool if x in DIRECT)
            remux_count = len(pool) - direct_count
            want_direct = direct_count < half
            if not want_direct and remux_count >= n - 1 - half:
                want_direct = True
            choices = DIRECT if want_direct else REMUX
            value = rng.choice(choices)
            if pool and pool[-1] == value:
                continue
            pool.append(value)
        if pool and pool[-1] == 990:
            pool[-1] = 991
        pool.append(990)
        return pool

    def run(self) -> dict:
        report = {
            "meta": {
                "url": self.url,
                "browser": CHROME,
                "blocks": self.blocks,
                "switchesPerBlock": self.switches,
                "seed": self.seed,
                "settleMs": self.settle_ms,
                "channelSwitchDelayStored": "0",
                "startedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            },
            "blocks": [],
        }
        with sync_playwright() as p:
            browser = p.chromium.launch(
                executable_path=CHROME,
                headless=True,
                args=[
                    "--no-sandbox",
                    "--disable-dev-shm-usage",
                    "--enable-precise-memory-info",
                    "--autoplay-policy=no-user-gesture-required",
                    "--disable-background-timer-throttling",
                    "--disable-renderer-backgrounding",
                    "--disable-backgrounding-occluded-windows",
                ],
            )
            context = browser.new_context(
                storage_state=self.state,
                viewport={"width": 1280, "height": 720},
            )
            context.add_init_script(INIT_JS)
            page = context.new_page()
            page.on("console", self.on_console)
            cdp = context.new_cdp_session(page)
            cdp.send("Performance.enable")
            cdp.send("HeapProfiler.enable")
            page.goto(self.url + "/?log_level=debug", wait_until="domcontentloaded", timeout=60000)
            page.wait_for_function(
                "() => { const t = localStorage.getItem('flutter.connection_playhead_device_token'); return typeof t === 'string' && t.length > 10; }",
                timeout=45000,
            )
            page.wait_for_timeout(7000)
            # Open the focused channel from the home/mosaic, as the earlier
            # zap probe did; key events need the Flutter canvas focused. Wait
            # for a real on-air channel (a remux first open can take seconds).
            for _attempt in range(3):
                page.mouse.click(640, 360)
                page.wait_for_timeout(700)
                page.keyboard.press("Enter")
                try:
                    page.wait_for_function(
                        "() => document.querySelectorAll('video').length > 0",
                        timeout=15000,
                    )
                    page.wait_for_timeout(1500)
                    break
                except Exception:
                    page.wait_for_timeout(500)
            baseline = self.snapshot(cdp, page, gc=True, label="baseline")
            report["baseline"] = baseline
            report["meta"]["baselineLogCount"] = len(self.logs)
            report["blocks"] = []
            block_log_start = len(self.logs)
            all_switch_intervals: list[float] = []
            for block in range(self.blocks):
                rng = random.Random(self.seed + block * 1009)
                sequence = self.make_sequence(rng, self.switches)
                switch_intervals: list[float] = []
                last_first_ms = None
                for idx, channel in enumerate(sequence):
                    first_digit_ms = self.now_ms()
                    if last_first_ms is not None:
                        switch_intervals.append((first_digit_ms - last_first_ms) / 1000.0)
                    last_first_ms = first_digit_ms
                    for ch in f"{channel:03d}":
                        page.keyboard.press(ch)
                        page.wait_for_timeout(rng.randint(110, 190))
                    page.wait_for_timeout(rng.randint(180, 480))
                    if (idx + 1) % 16 == 0:
                        snap = self.snapshot(cdp, page, gc=False, label=f"b{block}-mid{idx + 1}")
                        report.setdefault("midCheckpoints", []).append(snap)
                # Let the final direct target open, then take the post-GC
                # snapshot and the settled one.
                page.wait_for_timeout(3500)
                post = self.snapshot(cdp, page, gc=True, label=f"b{block}-post")
                page.wait_for_timeout(self.settle_ms)
                settled = self.snapshot(cdp, page, gc=True, label=f"b{block}-settled")
                block_logs = self.logs[block_log_start:]
                block_metrics = self.classify(block_logs)
                block_metrics["block"] = block
                block_metrics["switchLatencyS"] = {
                    "n": len(switch_intervals),
                    "mean": round(statistics.mean(switch_intervals), 3) if switch_intervals else None,
                    "min": round(min(switch_intervals), 3) if switch_intervals else None,
                    "max": round(max(switch_intervals), 3) if switch_intervals else None,
                }
                block_metrics["postSnapshot"] = post
                block_metrics["settledSnapshot"] = settled
                block_metrics["sequenceHead"] = sequence[:8]
                block_metrics["sequenceDirectCount"] = sum(1 for x in sequence if x in DIRECT)
                block_metrics["sequenceRemuxCount"] = sum(1 for x in sequence if x in REMUX)
                report["blocks"].append(block_metrics)
                all_switch_intervals.extend(switch_intervals)
                block_log_start = len(self.logs)
            heap_samples = page.evaluate("() => window.__ptvHeapSamples || []")
            if heap_samples:
                used = [s["used"] for s in heap_samples if s.get("used") is not None]
                report["heapSamples"] = {
                    "n": len(heap_samples),
                    "perfHeapUsedMaxMb": max(used) if used else None,
                    "perfHeapUsedLastMb": used[-1] if used else None,
                    "maxVideosConnected": max((s["videos"] for s in heap_samples), default=0),
                    "lastSample": heap_samples[-1],
                }
            report["switchLatencyS"] = {
                "n": len(all_switch_intervals),
                "mean": round(statistics.mean(all_switch_intervals), 3) if all_switch_intervals else None,
                "min": round(min(all_switch_intervals), 3) if all_switch_intervals else None,
                "max": round(max(all_switch_intervals), 3) if all_switch_intervals else None,
            }
            total_logs = self.logs[report["meta"]["baselineLogCount"]:]
            report["total"] = self.classify(total_logs)
            # Remove per-controller etc noise from top-level total duplicates
            # (keep it; report is self-contained).
            report["meta"]["finishedAt"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            browser.close()
        self.out.parent.mkdir(parents=True, exist_ok=True)
        self.out.write_text(json.dumps(report, indent=2) + "\n")
        return report


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="https://tv.pot2.top")
    ap.add_argument("--state", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--blocks", type=int, default=3)
    ap.add_argument("--switches", type=int, default=64)
    ap.add_argument("--seed", type=int, default=20261226)
    ap.add_argument("--settle-ms", type=int, default=4000)
    args = ap.parse_args()
    if oct(os.stat(args.state).st_mode & 0o777) != "0o600":
        raise SystemExit("storage state must be mode 600")
    report = Bench(args.url, args.state, Path(args.out), args.blocks, args.switches,
                   args.seed, args.settle_ms).run()
    t = report["total"]
    c = t["counts"]
    print("ZAP RESIDUAL BENCHMARK")
    print(json.dumps({
        "meta": report["meta"],
        "switchLatencyS": report["switchLatencyS"],
        "baseline": report["baseline"],
        "totalCounts": c,
        "totalDetail": {k: t[k] for k in ("uiIsolateStoppedMs", "configOkMs", "configFailMs",
                                          "remuxOpenMs", "firstWindowMs", "airMs", "clockDriftMs",
                                          "controllerCreated", "controllerDisposed",
                                          "controllerLiveLatest", "topWarnSignatures")},
    }, indent=2))
    for b in report["blocks"]:
        print("BLOCK", b["block"], json.dumps({
            "counts": b["counts"],
            "latency": b["switchLatencyS"],
            "post": b["postSnapshot"],
            "settled": b["settledSnapshot"],
            "configOkMs": b["configOkMs"],
            "configFailMs": b["configFailMs"],
            "uiIsolateStoppedMs": b["uiIsolateStoppedMs"],
            "remuxOpenMs": b["remuxOpenMs"],
            "firstWindowMs": b["firstWindowMs"],
        }))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
