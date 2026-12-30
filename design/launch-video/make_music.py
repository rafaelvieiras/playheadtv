#!/usr/bin/env python3
"""Original 49 s synth bed for the Playhead TV launch film (no voice, no samples)."""
import wave
from pathlib import Path
import numpy as np

SR = 48000
DUR = 49.0
N = int(SR * DUR)
t = np.arange(N) / SR
BPM = 120.0
BEAT = 60.0 / BPM
BAR = BEAT * 4
rng = np.random.default_rng(7)

L = np.zeros(N)
R = np.zeros(N)

def midi(n):
    return 440.0 * 2 ** ((n - 69) / 12)

def add(buf, start, sig, gain=1.0, pan=0.0):
    i0 = int(round(start * SR))
    if i0 >= N: return
    n = min(len(sig), N - i0)
    if n <= 0: return
    gl = gain * (1 - max(0.0, pan)) if pan >= 0 else gain
    gr = gain * (1 + min(0.0, pan)) if pan <= 0 else gain
    gl = gain * min(1.0, 1.0 - pan)
    gr = gain * min(1.0, 1.0 + pan)
    L[i0:i0+n] += sig[:n] * gl
    R[i0:i0+n] += sig[:n] * gr

def env_ad(n, attack, decay, curve=1.0):
    a = max(1, int(attack * SR))
    e = np.ones(n)
    k = min(n, a)
    e[:k] = np.linspace(0, 1, k, endpoint=False)
    if n > a:
        d = n - a
        e[a:] = np.exp(-np.arange(d) / (decay * SR)) ** curve
    return e

def saw(freq, dur, harmonics=5):
    n = int(dur * SR)
    x = np.arange(n) / SR
    out = np.zeros(n)
    for h in range(1, harmonics + 1):
        out += np.sin(2 * np.pi * freq * h * x + rng.uniform(0, 0.2)) / h
    return out

def pluck(freq, dur=0.28):
    n = int(dur * SR)
    x = np.arange(n) / SR
    y = np.sin(2 * np.pi * freq * x) + 0.3 * np.sin(4 * np.pi * freq * x) + 0.15 * np.sin(6 * np.pi * freq * x)
    return y * env_ad(n, 0.004, 0.085)

def pad_note(freq, dur, detune=0.0):
    n = int(dur * SR)
    x = np.arange(n) / SR
    ph = 2 * np.pi * freq * (1 + detune) * x + 0.06 * np.sin(2 * np.pi * 0.31 * x)
    y = np.sin(ph) + 0.22 * np.sin(2 * ph) + 0.10 * np.sin(3 * ph)
    env = np.ones(n)
    a = int(0.22 * SR)
    r = int(0.30 * SR)
    env[:a] = np.linspace(0, 1, a)
    env[-r:] *= np.linspace(1, 0, r)
    return y * env

# chord cycle: 4 bars = 8 s. root midi + chord tones
chords = [
    (45, [57, 60, 64, 67]),  # Am7
    (41, [53, 57, 60, 64]),  # Fmaj7
    (48, [52, 55, 59, 62]),  # Cmaj9-ish
    (43, [55, 59, 62, 64]),  # G6
]

# ---- pad bed: 0-49, fades in/out; stronger from 5s
for bar_i in range(int(np.ceil(DUR / BAR))):
    start = bar_i * BAR
    root, notes = chords[bar_i % 4]
    # during 36-41 low-memory section use the F chord then G? keep cycle
    # CTA 41-49 resolves to C major
    if start >= 41:
        root, notes = 48, [52, 55, 59, 62, 64]
    if start >= 49: break
    dur = min(BAR + 0.6, DUR - start)
    for j, m in enumerate(notes):
        f = midi(m)
        a1 = pad_note(f, dur, -0.004 if j % 2 else 0.004)
        a2 = pad_note(f, dur, 0.006 if j % 2 else -0.006)
        g = 0.022 if start < 5 else 0.030
        if start >= 41: g = 0.036
        add(L, start, a1, g * (0.65 if j % 2 == 0 else 0.45), pan=-0.25 if j % 2 else 0.15)
        add(R, start, a2, g * (0.65 if j % 2 == 0 else 0.45), pan=0.25 if j % 2 else -0.15)
    # warm sub root
    n = int(dur * SR)
    x = np.arange(n) / SR
    sub = np.sin(2 * np.pi * midi(root - 12 if root >= 43 else root) * x) * env_ad(n, 0.25, 4.0)
    add(L, start, sub, 0.035, 0)
    add(R, start, sub, 0.035, 0)

# ---- bass 8th notes: 5-41, soft pulsing
for k in range(int(DUR / (BEAT / 2))):
    start = k * BEAT / 2
    if start < 5 or start >= 41: continue
    bar_i = int(start / BAR)
    root, _ = chords[bar_i % 4]
    step = k % 8
    note = root + (12 if step in (3, 7) else 0) if step % 2 == 0 else root
    f = midi(note - 12 if note > 45 else note)
    n = int(0.24 * SR)
    x = np.arange(n) / SR
    y = np.sin(2 * np.pi * f * x) + 0.35 * np.sin(4 * np.pi * f * x)
    y *= env_ad(n, 0.006, 0.11)
    add(L, start, y, 0.16, 0)
    add(R, start, y, 0.16, 0)

# ---- arp 16ths: enters at 1.5s, main 5-49; one octave up, ping-pong
arp_order = [0, 2, 1, 3, 2, 1, 3, 0, 1, 2, 3, 1, 0, 2, 1, 3]
arp_L = np.zeros(N)
arp_R = np.zeros(N)
for k in range(int(DUR / (BEAT / 4))):
    start = k * BEAT / 4
    if start < 1.4: continue
    if start >= 48.0: continue
    bar_i = int(start / BAR)
    root, notes = chords[bar_i % 4]
    if start >= 41:
        notes = [52, 55, 59, 62, 64]
    idx = arp_order[k % len(arp_order)]
    m = notes[idx % len(notes)] + 12
    f = midi(m)
    y = pluck(f, 0.26)
    g = 0.075 if start < 5 else 0.095
    if 36 <= start < 41: g *= 0.8
    if start >= 41: g *= 0.95
    # gentle lowpass on intro arp
    if start < 5:
        y = np.convolve(y, np.ones(6)/6, mode='same')
        g *= 0.7
    pan = -0.35 if k % 2 == 0 else 0.35
    i0 = int(round(start * SR)); n = min(len(y), N - i0)
    if n <= 0: continue
    arp_L[i0:i0+n] += y[:n] * g * min(1, 1 - pan)
    arp_R[i0:i0+n] += y[:n] * g * min(1, 1 + pan)
    # echo taps
    for delay, gd, p in [(0.1875, 0.28, 1), (0.375, 0.14, -1)]:
        i1 = int(round((start + delay) * SR)); nn = min(len(y), N - i1)
        if nn <= 0: continue
        arp_L[i1:i1+nn] += y[:nn] * g * gd * (min(1, 1 - pan * p))
        arp_R[i1:i1+nn] += y[:nn] * g * gd * (min(1, 1 + pan * p))
L += arp_L
R += arp_R

# ---- drums: kick every beat 5-41; snare 2 & 4; hats 8ths
def kick(amp=0.27):
    n = int(0.22 * SR)
    x = np.arange(n) / SR
    f = 46 + 85 * np.exp(-x * 30)
    phase = 2 * np.pi * np.cumsum(f) / SR
    y = np.sin(phase) * np.exp(-x * 11)
    y[:int(0.004*SR)] += np.linspace(0.5, 0, int(0.004*SR)) * 0.2
    return y * amp

def snare(amp=0.095):
    n = int(0.12 * SR)
    x = np.arange(n) / SR
    noise = rng.normal(0, 1, n)
    noise = np.diff(noise, prepend=0) * 0.5
    y = noise * np.exp(-x * 28) + 0.35 * np.sin(2 * np.pi * 185 * x) * np.exp(-x * 24)
    return y * amp

def hat(amp=0.032, dur=0.035):
    n = int(dur * SR)
    x = np.arange(n) / SR
    noise = rng.normal(0, 1, n)
    noise = np.diff(noise, prepend=0)
    return noise * np.exp(-x * 95) * amp

for b in range(int(DUR / BEAT)):
    start = b * BEAT
    if start < 5 or start >= 41: continue
    amp = 0.27
    if 36 <= start < 41: amp = 0.12
    add(L, start, kick(amp), 1.0, 0)
    add(R, start, kick(amp), 1.0, 0)
    # snare on beats 2 and 4 (odd beats if beat 0 = 1)
    if b % 4 in (1, 3):
        s = snare(0.085 if not (36 <= start < 41) else 0.04)
        add(L, start, s, 1.0, 0)
        add(R, start, s, 1.0, 0)
    # hats 8ths
    for sub in (0, 0.5):
        hs = start + sub * BEAT
        if hs >= 41: continue
        h = hat(0.030 if not (36 <= hs < 41) else 0.015)
        add(L, hs, h, 1.0, -0.25 if sub == 0 else 0.25)
        add(R, hs, h, 1.0, 0.25 if sub == 0 else -0.25)

# ---- intro glitch / build & impacts
# low drone under intro
n = int(5.0 * SR); x = np.arange(n) / SR
drone = (np.sin(2 * np.pi * 55 * x) + 0.35 * np.sin(2 * np.pi * 82.4 * x)) * env_ad(n, 0.2, 2.0)
add(L, 0, drone, 0.10, 0); add(R, 0, drone, 0.10, 0)
# little glitch ticks in first 2.5 s
for gt in [0.0, 0.42, 0.88, 1.42, 2.05, 2.72, 3.25, 3.78, 4.25, 4.55]:
    n = int(0.035 * SR)
    b = rng.normal(0, 1, n) * env_ad(n, 0.001, 0.018)
    b = np.diff(b, prepend=0)
    add(L, gt, b, 0.12, rng.uniform(-0.4, 0.4))
    add(R, gt, b, 0.12, rng.uniform(-0.4, 0.4))
# riser 4.35 -> 5.0
r0, r1 = 4.35, 5.0
n = int((r1 - r0) * SR); x = np.arange(n) / SR
f = 180 * (4 ** (x / (r1 - r0)))
riser = np.sin(2 * np.pi * np.cumsum(f) / SR) * (0.05 + 0.12 * (x / (r1 - r0)))
riser += rng.normal(0, 1, n) * 0.035 * (x / (r1 - r0)) ** 2
riser = np.convolve(riser, np.ones(4)/4, mode='same')
add(L, r0, riser, 1.0, -0.2); add(R, r0, riser, 1.0, 0.2)

def impact(at, amp=0.42):
    n = int(1.1 * SR); x = np.arange(n) / SR
    boom = np.sin(2 * np.pi * 52 * x * np.exp(-x * 2.2)) * np.exp(-x * 4.5)
    crash = rng.normal(0, 1, n)
    crash = np.diff(crash, prepend=0) * np.exp(-x * 5.0) * 0.35
    y = (boom * 0.8 + crash) * amp * env_ad(n, 0.002, 2.0)
    add(L, at, y, 1.0, -0.25); add(R, at, y, 1.0, 0.25)
impact(5.0, 0.38)
impact(41.0, 0.30)

# ---- CTA arp continuation (slower octave lead) 41-49
for k in range(int(8.0 / (BEAT / 2))):
    start = 41.0 + k * BEAT / 2
    if start >= 48.2: break
    notes = [60, 64, 67, 71]  # Cmaj7
    f = midi(notes[k % 4] + 12)
    y = pluck(f, 0.42)
    g = 0.065
    add(L, start, y, g, -0.3 if k % 2 == 0 else 0.3)
    add(R, start, y, g, 0.3 if k % 2 == 0 else -0.3)
    # echo
    add(L, start + 0.3, y, g * 0.25, 0.3 if k % 2 == 0 else -0.3)
    add(R, start + 0.3, y, g * 0.25, -0.3 if k % 2 == 0 else 0.3)

# ---- master: fade edges, gentle high-pass-ish dc remove, normalize
mixL = L
mixR = R
fade_in = np.ones(N); n_in = int(0.25 * SR); fade_in[:n_in] = np.linspace(0, 1, n_in)
fade_out = np.ones(N); n_out = int(1.7 * SR); fade_out[-n_out:] = np.linspace(1, 0, n_out)
mixL *= fade_in * fade_out
mixR *= fade_in * fade_out
peak = max(np.max(np.abs(mixL)), np.max(np.abs(mixR)))
gain = 0.86 / peak if peak > 0 else 1
mixL *= gain; mixR *= gain
print('peak before norm', round(peak, 3), 'gain', round(gain, 3), 'rms', round(float(np.sqrt(np.mean(mixL**2 + mixR**2) / 2)), 4))

stereo = np.stack([mixL, mixR], axis=1)
pcm = np.int16(np.clip(stereo, -1, 1) * 32767)
out = Path('assets/music.wav')
with wave.open(str(out), 'wb') as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR)
    w.writeframes(pcm.tobytes())
print('wrote', out, out.stat().st_size)
