#!/usr/bin/env python3
"""Render the 49 s square film deterministically from film.html via Playwright + ffmpeg."""
import argparse
import shutil
import subprocess
import time
from pathlib import Path
from playwright.sync_api import sync_playwright

HERE = Path(__file__).resolve().parent
DURATION = 49.0

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--fps', type=int, default=30)
    ap.add_argument('--size', type=int, default=1080)
    ap.add_argument('--frames', default='/tmp/ptv-film/frames')
    ap.add_argument('--out', default=str(HERE / 'playheadtv-launch-49s.mp4'))
    ap.add_argument('--audio', default=str(HERE / 'assets/music.wav'))
    ap.add_argument('--skip-frames', action='store_true')
    ap.add_argument('--skip-encode', action='store_true')
    args = ap.parse_args()

    frames = Path(args.frames)
    if not args.skip_frames:
        if frames.exists():
            shutil.rmtree(frames)
        frames.mkdir(parents=True)
        total = int(round(DURATION * args.fps))
        t0 = time.time()
        with sync_playwright() as p:
            browser = p.chromium.launch(executable_path='/usr/bin/google-chrome', headless=True,
                                        args=['--no-sandbox', '--disable-gpu', '--hide-scrollbars', '--autoplay-policy=no-user-gesture-required'])
            page = browser.new_page(viewport={'width': args.size, 'height': args.size}, device_scale_factor=1)
            errors = []
            page.on('pageerror', lambda e: errors.append(str(e)))
            page.goto((HERE / 'film.html').as_uri())
            page.evaluate('window.__film.ready')
            page.wait_for_timeout(150)
            for i in range(total):
                t = i / args.fps
                page.evaluate('t => window.__film.seek(t)', t)
                page.screenshot(path=str(frames / f'f_{i:05d}.jpg'), type='jpeg', quality=92)
                if i % 150 == 0:
                    print(f'frame {i}/{total} ({time.time()-t0:.1f}s)', flush=True)
            browser.close()
            if errors:
                raise SystemExit('page errors: ' + '; '.join(errors))
        print(f'captured {total} frames in {time.time()-t0:.1f}s')
    if args.skip_encode:
        return
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        'ffmpeg', '-y', '-hide_banner', '-loglevel', 'error',
        '-framerate', str(args.fps), '-i', str(frames / 'f_%05d.jpg'),
        '-i', args.audio,
        '-c:v', 'libx264', '-preset', 'medium', '-crf', '18', '-pix_fmt', 'yuv420p',
        '-c:a', 'aac', '-b:a', '160k', '-ar', '48000', '-af', 'loudnorm=I=-16:TP=-1.5:LRA=11',
        '-shortest', '-movflags', '+faststart', str(out),
    ]
    subprocess.run(cmd, check=True)
    print('wrote', out, out.stat().st_size)

if __name__ == '__main__':
    main()
