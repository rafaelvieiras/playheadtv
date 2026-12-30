/* Playhead TV — Android TV (10-foot) redesign mockups.
   Pure DOM/CSS placeholders: no playback, network or backend calls. */

const CHANNELS = [
  {
    num: 200, name: 'Action 24', short: 'A24', c1: '#1b3348', c2: '#08131f',
    now: { title: 'Skyline Protocol', start: '09:40', end: '11:43', progress: 38, year: 2026, genre: 'Action', runtime: '2h 03m',
      synopsis: 'A retired agent is pulled back for one last job when a private orbital network goes dark.' },
    next: { title: 'Night Chase', time: '11:43' },
  },
  {
    num: 4, name: 'Broadcast', short: '04', c1: '#1d3a44', c2: '#08161a',
    now: { title: 'Morning Briefing', start: '10:00', end: '10:55', progress: 49, year: 2026, genre: 'News', runtime: '55 min',
      synopsis: 'Headlines, weather and the stories shaping the day, live from the studio.' },
    next: { title: 'The Exchange', time: '10:55' },
  },
  {
    num: 55, name: 'Docs', short: 'DOC', c1: '#1b2b3f', c2: '#08101a',
    now: { title: 'Deep Ocean', start: '10:00', end: '10:50', progress: 54, year: 2025, genre: 'Documentary', runtime: '50 min',
      synopsis: 'Cameras follow the crews mapping a hidden ridge far below the surface.' },
    next: { title: 'Built to Last', time: '10:50' },
  },
  {
    num: 103, name: 'Kids', short: 'KIDS', c1: '#2b3d52', c2: '#0a131f',
    now: { title: 'Rocket Club', start: '10:00', end: '10:35', progress: 77, year: 2025, genre: 'Animation', runtime: '35 min',
      synopsis: 'Three young inventors build a cardboard rocket and plan a trip around the block.' },
    next: { title: 'Moon Friends', time: '10:35' },
  },
  {
    num: 209, name: 'Comedy', short: '209', c1: '#22334a', c2: '#090f18',
    now: { title: 'The Late Bunch', start: '09:55', end: '10:40', progress: 80, year: 2024, genre: 'Sitcom', runtime: '45 min',
      synopsis: 'A group of old friends keeps finding new ways to argue about the little things.' },
    next: { title: 'Corner Store', time: '10:40' },
  },
  {
    num: 304, name: 'Sci-Fi', short: 'SF', c1: '#16364b', c2: '#07131b',
    now: { title: 'Orbit Nine', start: '10:15', end: '11:05', progress: 24, year: 2025, genre: 'Sci-Fi', runtime: '50 min',
      synopsis: 'A station crew receives a transmission that appears to come from its own future.' },
    next: { title: 'Signal Lost', time: '11:05' },
  },
  {
    num: 351, name: 'Western', short: '351', c1: '#2d3a49', c2: '#0a1017',
    now: { title: 'Dust & Iron', start: '09:55', end: '10:58', progress: 51, year: 2024, genre: 'Western', runtime: '63 min',
      synopsis: 'A quiet drifter rides into a town where the railway has gone missing.' },
    next: { title: 'The Long Ride', time: '10:58' },
  },
  {
    num: 990, name: 'Music', short: 'MIX', c1: '#283348', c2: '#090e18',
    now: { title: 'Hall of Hits', start: '10:00', end: '10:45', progress: 60, year: 2026, genre: 'Music', runtime: '45 min',
      synopsis: 'Non-stop videos, new releases and a few favorites from the archive.' },
    next: { title: 'After Hours', time: '10:45' },
  },
  {
    num: 12, name: 'Newsroom', short: '12', c1: '#18404a', c2: '#06141a',
    now: { title: 'The Briefing', start: '10:00', end: '10:30', progress: 90, year: 2026, genre: 'News', runtime: '30 min',
      synopsis: 'A fast round of the stories moving markets and the world right now.' },
    next: { title: 'World Desk', time: '10:30' },
  },
  {
    num: 18, name: 'Cinema', short: '18', c1: '#26394f', c2: '#080e17',
    now: { title: 'Night Chase', start: '09:35', end: '11:25', progress: 39, year: 2024, genre: 'Thriller', runtime: '1h 50m',
      synopsis: 'A courier takes one last package across the city before sunrise.' },
    next: { title: 'The Courier', time: '11:25' },
  },
  {
    num: 27, name: 'Drama', short: '27', c1: '#21324a', c2: '#080e19',
    now: { title: 'Cold Signal', start: '10:10', end: '11:52', progress: 18, year: 2025, genre: 'Drama', runtime: '1h 42m',
      synopsis: 'A small coastal town hears a radio signal it was never meant to receive.' },
    next: { title: 'Harbor Lights', time: '11:52' },
  },
  {
    num: 42, name: 'Sports', short: '42', c1: '#1d3d3a', c2: '#071413',
    now: { title: 'Matchday Live', start: '09:30', end: '11:30', progress: 46, year: 2026, genre: 'Sports', runtime: '2h 00m',
      synopsis: 'Full coverage of the afternoon fixture with a studio desk at half-time.' },
    next: { title: 'The Final Whistle', time: '11:30' },
  },
  {
    num: 68, name: 'Nature', short: '68', c1: '#173b3d', c2: '#061515',
    now: { title: 'Wild Frontiers', start: '10:00', end: '10:50', progress: 54, year: 2025, genre: 'Nature', runtime: '50 min',
      synopsis: 'A season above the tree line, where weather decides who stays.' },
    next: { title: 'River Delta', time: '10:50' },
  },
];

const byNum = (num) => CHANNELS.find((c) => c.num === num);
const MAIN = byNum(200);
const FOCUS_CHANNEL = byNum(304);
const FOCUS_PROGRAM = FOCUS_CHANNEL.now;

const GUIDE_ROWS = [
  {
    num: 200, progs: [
      { start: -20, end: 103, title: 'Skyline Protocol', current: true, p: 38 },
      { start: 103, end: 160, title: 'Night Chase' },
    ],
  },
  {
    num: 4, progs: [
      { start: 0, end: 55, title: 'Morning Briefing', current: true, p: 49 },
      { start: 55, end: 90, title: 'The Exchange' },
      { start: 90, end: 135, title: 'Market Watch' },
    ],
  },
  {
    num: 304, progs: [
      { start: 0, end: 15, title: 'Prelude' },
      { start: 15, end: 65, title: 'Orbit Nine', current: true, p: 24, focus: true },
      { start: 65, end: 100, title: 'Signal Lost' },
      { start: 100, end: 135, title: 'Deep Space' },
    ],
  },
  {
    num: 55, progs: [
      { start: 0, end: 50, title: 'Deep Ocean', current: true, p: 54 },
      { start: 50, end: 95, title: 'Built to Last' },
      { start: 95, end: 140, title: 'Wild Frontiers' },
    ],
  },
  {
    num: 103, progs: [
      { start: 0, end: 35, title: 'Rocket Club', current: true, p: 77 },
      { start: 35, end: 65, title: 'Moon Friends' },
      { start: 65, end: 90, title: 'Pixel Pals' },
      { start: 90, end: 120, title: 'Story Time' },
    ],
  },
  {
    num: 209, progs: [
      { start: -5, end: 40, title: 'The Late Bunch', current: true, p: 80 },
      { start: 40, end: 70, title: 'Corner Store' },
      { start: 70, end: 100, title: 'Roommates' },
      { start: 100, end: 130, title: 'Late Set' },
    ],
  },
];

const MOSAIC_OUTER = [
  [4, 1, 1], [55, 1, 2], [103, 1, 3], [209, 1, 4],
  [304, 2, 1], [351, 2, 4],
  [990, 3, 1], [12, 3, 4],
  [18, 4, 1], [27, 4, 2], [42, 4, 3], [68, 4, 4],
];

const ICONS = {
  tv: '<rect x="3" y="5" width="18" height="13" rx="2.5"/><path d="M8 21h8M12 18v3"/>',
  guide: '<rect x="3" y="5" width="18" height="15" rx="2"/><path d="M3 10h18M8 5v15M13 10v10"/>',
  channels: '<rect x="3" y="4" width="7" height="7" rx="1.5"/><rect x="14" y="4" width="7" height="7" rx="1.5"/><rect x="3" y="13" width="7" height="7" rx="1.5"/><rect x="14" y="13" width="7" height="7" rx="1.5"/>',
  settings: '<path d="M12 15.5a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7Z"/><path d="M19.4 15a1.7 1.7 0 0 0 .3 1.9l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.9-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.9.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.9 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.9l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.9.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.9-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.9V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1Z"/>',
  cc: '<rect x="3" y="5" width="18" height="14" rx="2.5"/><path d="M10.5 10.5a2 2 0 1 0 0 3M17 10.5a2 2 0 1 0 0 3"/>',
  volume: '<path d="M11 5 6 9H3v6h3l5 4V5Z"/><path d="M15.5 8.5a5 5 0 0 1 0 7M18.5 5.5a9 9 0 0 1 0 13"/>',
  sun: '<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/>',
  sliders: '<path d="M4 7h10M18 7h2M4 17h2M10 17h10"/><circle cx="16" cy="7" r="2"/><circle cx="8" cy="17" r="2"/>',
  server: '<rect x="4" y="4" width="16" height="7" rx="2"/><rect x="4" y="13" width="16" height="7" rx="2"/><path d="M8 7.5h.01M8 16.5h.01"/>',
  download: '<path d="M12 3v12M7 10l5 5 5-5M4 20h16"/>',
  play: '<path d="m8 5 11 7-11 7V5Z"/>',
  info: '<circle cx="12" cy="12" r="9"/><path d="M12 11v5M12 8v.01"/>',
  clock: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
};

const icon = (name) => `<svg class="ic" viewBox="0 0 24 24" aria-hidden="true">${ICONS[name] || ''}</svg>`;
const brandLockup = (sub = 'Live TV') => `<span class="brand-lockup">
  <img class="brand-mark" src="assets/logo-mark.png" alt="">
  <span class="brand-copy"><span class="brand-name">Playhead TV</span><span class="brand-sub">${sub}</span></span>
</span>`;

const scene = (ch) => `<div class="scene" style="--c1:${ch.c1};--c2:${ch.c2}">
  <div class="scene-sky"></div>
  <div class="scene-sun"></div>
  <div class="scene-ridge back"></div>
  <div class="scene-ridge front"></div>
  <div class="scene-scan"></div>
  <div class="scene-vignette"></div>
</div>`;

const clock = `<span class="clock-pill"><span class="dot"></span>10:27</span>`;

function hintBar(items, className = '') {
  const parts = items.map(([key, label]) => {
    if (key === 'dpad') return `<span class="hint"><span class="dpad"><span>▲</span><span>◀</span><span>▶</span><span>▼</span></span>${label}</span>`;
    return `<span class="hint"><span class="key">${key}</span>${label}</span>`;
  }).join('');
  return `<div class="hint-bar ${className}">${parts}</div>`;
}

function progressBar(ch, vars = '') {
  const p = ch.now.progress;
  return `<div class="a-progress" style="--p:${p}%">
    <div class="a-progress-track"><span></span></div>
    <div class="a-progress-times"><span>${ch.now.start}</span><span>${ch.now.end}</span></div>
  </div>`;
}

function schedulePct(start, end) {
  const left = Math.max(0, start);
  const right = Math.min(120, end);
  return { left: (left / 120) * 100, width: Math.max(2.5, ((right - left) / 120) * 100) };
}

function fmtMin(start) {
  const total = 600 + start;
  const h = Math.floor(total / 60);
  const m = ((total % 60) + 60) % 60;
  return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}`;
}

/* ============================== VARIANT A ============================== */

function aTop() {
  return `<div class="a-top top-row">
    ${brandLockup()}
    ${clock}
  </div>`;
}

function aPlayer() {
  const ch = MAIN;
  return `<div class="screen a-player">
    ${scene(ch)}
    ${aTop()}
    <div class="a-osd-wrap"><div class="a-osd">
      <div class="a-osd-top">
        <div class="a-osd-ch">
          <span class="ch-num">${ch.num}</span>
          <span class="name">${ch.name}</span>
          <span class="live-pill"><i></i>Live</span>
        </div>
        <div class="a-osd-right">
          <span class="chip hd">HD</span>
          <span class="chip">${ch.now.year} · ${ch.now.genre} · ${ch.now.runtime}</span>
        </div>
      </div>
      <div class="a-osd-main">
        <div>
          <h2 class="a-osd-title">${ch.now.title}</h2>
          <div class="a-osd-meta"><span>${ch.now.synopsis}</span></div>
        </div>
      </div>
      ${progressBar(ch)}
      <div class="a-osd-actions">
        <button class="btn primary focus">${icon('guide')}Guide</button>
        <button class="btn">${icon('channels')}Channels</button>
        <button class="btn">${icon('cc')}Subtitles</button>
        <button class="btn">${icon('volume')}Audio</button>
        <span class="spacer"></span>
        <button class="btn">${icon('settings')}Settings</button>
      </div>
    </div></div>
    ${hintBar([['OK', 'Open guide'], ['dpad', 'Channel / actions'], ['Back', 'Hide OSD']], 'a-hints')}
  </div>`;
}

function aHome() {
  const tiles = MOSAIC_OUTER.map(([num, row, col]) => {
    const ch = byNum(num);
    const focus = num === 304 ? ' focus' : '';
    return `<article class="a-tile${focus}" data-mark="${ch.short}" style="--c1:${ch.c1};--c2:${ch.c2};grid-row:${row};grid-column:${col}">
      <div class="a-tile-top"><span class="a-tile-num">CH ${String(ch.num).padStart(2, '0')}</span><span class="a-tile-live"><i></i>Live</span></div>
      <div><div class="a-tile-name">${ch.name}</div><div class="a-tile-now">${ch.now.title}</div></div>
    </article>`;
  }).join('');
  const feature = `<section class="a-feature">
    ${scene(MAIN)}
    <div class="a-feature-shade"></div>
    <div class="a-feature-top"><span class="live-pill"><i></i>On now</span><span class="chip hd">HD</span></div>
    <div class="a-feature-body">
      <div class="a-feature-ch"><span class="ch-num" style="min-width:44px;height:34px;font-size:19px;border-radius:8px">${MAIN.num}</span><span class="name">${MAIN.name}</span></div>
      <h2 class="a-feature-title">${MAIN.now.title}</h2>
      <div class="a-feature-meta"><span>${MAIN.now.start} – ${MAIN.now.end}</span><span class="dot"></span><span>${MAIN.now.year}</span><span class="dot"></span><span>${MAIN.now.genre}</span></div>
      ${progressBar(MAIN)}
    </div>
  </section>`;
  return `<div class="screen a-home">
    <div class="a-home-top">
      ${brandLockup()}
      <div class="a-home-meta"><span class="chip accent">${CHANNELS.length} channels live</span>${clock}</div>
    </div>
    <main class="a-mosaic">${tiles}${feature}</main>
    ${hintBar([['OK', 'Watch channel'], ['dpad', 'Move'], ['Back', 'Exit']], 'a-home-hints')}
  </div>`;
}

function aGuideRow(row) {
  const ch = byNum(row.num);
  const progs = row.progs.map((p) => {
    const pos = schedulePct(p.start, p.end);
    const cls = ['a-prog'];
    if (p.current) cls.push('now');
    if (p.focus) cls.push('focus');
    const time = pos.width < 18 ? fmtMin(p.start) : `${fmtMin(p.start)} – ${fmtMin(p.end)}`;
    return `<div class="${cls.join(' ')}" style="left:${pos.left}%;width:${pos.width}%;--p:${p.p || 30}%">
      <div class="a-prog-title">${p.title}</div>
      <div class="a-prog-time">${time}</div>
    </div>`;
  }).join('');
  return `<div class="a-grow-row">${progs}</div>`;
}

function aGuide() {
  const rowChannels = GUIDE_ROWS.map((row) => {
    const ch = byNum(row.num);
    return `<div class="a-gch${row.num === 304 ? ' active' : ''}" style="--c1:${ch.c1};--c2:${ch.c2}">
      <span class="logo">${ch.short}</span>
      <span class="copy"><span class="nm">${ch.name}</span><span class="now">${ch.now.title}</span></span>
    </div>`;
  }).join('');
  const rows = GUIDE_ROWS.map(aGuideRow).join('');
  const d = FOCUS_PROGRAM;
  return `<div class="screen a-guide">
    ${aTop()}
    <main class="a-guide-body">
      <div class="a-guide-title-row">
        <div><h1>Guide</h1><div class="a-guide-sub">Wednesday · 10:00 – 12:00</div></div>
        <div class="a-home-meta"><span class="chip accent">Now 10:27</span><span class="chip">${CHANNELS.length} channels</span></div>
      </div>
      <div class="a-guide-grid">
        <section class="a-guide-channels"><div class="hd">Channel</div>${rowChannels}</section>
        <section class="a-guide-time">
          <div class="a-time-head"><span>10:00</span><span>10:30</span><span>11:00</span><span>11:30</span></div>
          <div class="a-grow">${rows}<div class="a-nowline" style="left:22.5%"></div></div>
        </section>
        <aside class="a-detail">
          <div class="a-detail-thumb">${scene(FOCUS_CHANNEL)}<span class="badge live-pill"><i></i>On now</span></div>
          <div class="a-detail-body">
            <div class="a-detail-eyebrow">${FOCUS_CHANNEL.name} · ${d.start} – ${d.end}</div>
            <h2 class="a-detail-title">${d.title}</h2>
            <div class="a-detail-meta"><span class="chip">${d.year}</span><span class="chip">${d.genre}</span><span class="chip">${d.runtime}</span></div>
            <p class="a-detail-syn">${d.synopsis}</p>
          </div>
          <div class="a-detail-actions">
            <button class="btn primary">${icon('play')}Watch channel</button>
            <button class="btn">${icon('info')}Program details</button>
          </div>
        </aside>
      </div>
    </main>
    ${hintBar([['OK', 'Watch channel'], ['dpad', 'Browse guide'], ['Back', 'Close guide']])}
  </div>`;
}

function aSetRow(label, sub, value, opts = {}) {
  const focus = opts.focus ? ' focus' : '';
  let right = '';
  if (opts.switch !== undefined) right = `<span class="a-switch${opts.switch ? ' on' : ''}"></span>`;
  else right = `<span class="val">${value}</span>`;
  return `<div class="a-set-row${focus}">
    <div><div class="label">${label}</div>${sub ? `<div class="sub">${sub}</div>` : ''}</div>
    ${right}
  </div>`;
}

function aChannels() {
  const cards = CHANNELS.map((ch) => {
    const focus = ch.num === 304 ? ' focus' : '';
    return `<article class="a-ch-card${focus}" data-mark="${ch.short}" style="--c1:${ch.c1};--c2:${ch.c2}">
      <span class="a-ch-logo">${ch.short}</span>
      <div class="a-ch-copy">
        <div class="a-ch-top"><span class="a-ch-num">CH ${String(ch.num).padStart(2, '0')}</span><span class="a-tile-live"><i></i>Live</span></div>
        <div class="a-ch-name">${ch.name}</div>
        <div class="a-ch-now">${ch.now.title} · ${ch.now.start} – ${ch.now.end}</div>
      </div>
      <div class="a-ch-side"><div class="time">${ch.now.progress}%</div><div class="bar"><span style="width:${ch.now.progress}%"></span></div></div>
    </article>`;
  }).join('');
  return `<div class="screen a-channels">
    ${aTop()}
    <main class="a-channels-body">
      <div class="a-channels-head">
        <div><h1>Channels</h1><p>All ${CHANNELS.length} live channels on this device.</p></div>
        <div class="a-home-meta"><span class="chip accent">${CHANNELS.length} live</span><span class="chip">Now 10:27</span></div>
      </div>
      <div class="a-channels-grid">${cards}</div>
    </main>
    ${hintBar([['OK', 'Watch channel'], ['dpad', 'Browse channels'], ['Back', 'Close']])}
  </div>`;
}

function aSettings() {
  const nav = [
    { sec: 'Connection', icon: 'server', items: ['Server', 'Device'] },
    { sec: 'Playback', icon: 'play', items: ['Playback', 'Picture & overlays', 'Sound'] },
    { sec: 'Device', icon: 'sliders', items: ['System', 'Offline cache', 'Diagnostics'] },
  ];
  const navHtml = nav.map((group) => `<div class="a-set-sec">${group.sec}</div>` + group.items.map((item) => {
    const active = item === 'Playback' ? ' active' : '';
    return `<div class="a-set-nav${active}">${icon(group.icon)}${item}</div>`;
  }).join('')).join('');
  return `<div class="screen a-settings">
    ${aTop()}
    <main class="a-settings-body">
      <div class="a-settings-head">
        <div><h1>Settings</h1><p>Connection, playback and device options.</p></div>
        <span class="chip accent">0.11.17</span>
      </div>
      <div class="a-settings-grid">
        <nav class="a-set-rail">${navHtml}</nav>
        <section class="a-set-panel">
          <h2>Playback</h2>
          <p class="desc">How a channel opens and how long the on-screen guide stays on the picture.</p>
          <div class="a-set-rows">
            ${aSetRow('Channel change animation', 'Animate the switch between channels', '', { switch: true })}
            ${aSetRow('Preload lead', 'How early the next channel starts loading', '3.0 s')}
            ${aSetRow('OSD timeout', 'Time the on-screen guide stays visible', '5 s', { focus: true })}
            ${aSetRow('Pause under guide', 'Hold playback while the guide is open', '', { switch: false })}
            ${aSetRow('Zapping delay', 'Time before a typed channel number tunes in', '3 s')}
          </div>
          <div class="a-set-tip"><b>OSD timeout</b> · Press Left or Right to change. The same value applies to the player and to the channel banner.</div>
        </section>
      </div>
    </main>
    ${hintBar([['OK', 'Change'], ['dpad', 'Move'], ['Back', 'Close']])}
  </div>`;
}

/* ============================== VARIANT B ============================== */

function bTop(active) {
  const tabs = [
    ['home', 'Home', 'tv'],
    ['guide', 'Guide', 'guide'],
    ['channels', 'Channels', 'channels'],
    ['settings', 'Settings', 'settings'],
  ];
  const tabsHtml = tabs.map(([id, label, ic]) => `<a class="b-tab${active === id ? ' active' : ''}" href="?screen=${id}">${icon(ic)}${label}</a>`).join('');
  return `<header class="b-top">
    ${brandLockup()}
    <nav class="b-tabs">${tabsHtml}</nav>
    <div class="b-top-right"><span class="chip accent">${CHANNELS.length} live</span>${clock}</div>
  </header>`;
}

function bHome() {
  const ch = MAIN;
  const shelfNums = [4, 304, 55, 103, 209, 990];
  const shelf = shelfNums.map((num) => {
    const c = byNum(num);
    const focus = num === 304 ? ' focus' : '';
    return `<article class="b-shelf-card${focus}" data-mark="${c.short}" style="--c1:${c.c1};--c2:${c.c2}">
      <div class="top"><span class="num">CH ${String(c.num).padStart(2, '0')}</span><span class="a-tile-live"><i></i>Live</span></div>
      <div class="nm">${c.name}</div>
      <div class="now">${c.now.title}</div>
    </article>`;
  }).join('');
  const p = ch.now.progress;
  return `<div class="screen b-home">
    ${bTop('home')}
    <main class="b-page">
      <div class="b-home-grid">
        <section class="b-preview">
          ${scene(ch)}
          <div class="b-preview-bug">
            <span class="left"><span class="ch-num">${ch.num}</span><span class="name">${ch.name}</span></span>
            <span class="live-pill"><i></i>Live</span>
          </div>
          <div class="b-preview-bottom">
            <div class="b-preview-title">${ch.now.title}<span>${ch.now.start} – ${ch.now.end} · ${ch.now.year} · ${ch.now.genre}</span></div>
            <span class="chip hd">HD</span>
          </div>
        </section>
        <aside class="b-info">
          <div class="b-info-eyebrow">Now on ${ch.name}</div>
          <h2>${ch.now.title}</h2>
          <div class="b-info-meta"><span class="chip">${ch.now.year}</span><span class="chip">${ch.now.genre}</span><span class="chip">${ch.now.runtime}</span></div>
          <p class="b-info-syn">${ch.now.synopsis}</p>
          <div class="b-info-progress" style="--p:${p}%">
            <div class="a-progress-track"><span style="width:${p}%"></span></div>
            <div class="times"><span>${ch.now.start}</span><span>${ch.now.end}</span></div>
          </div>
          <div class="b-next">
            <div><div class="lbl">Next up</div><div class="nm">${ch.next.title}</div></div>
            <span class="tm">${ch.next.time}</span>
          </div>
          <div class="b-info-actions">
            <button class="btn primary focus">${icon('play')}Watch</button>
            <button class="btn">${icon('guide')}Guide</button>
          </div>
        </aside>
      </div>
      <div class="b-shelf-head"><h3>Channels</h3><span>All ${CHANNELS.length} channels</span></div>
      <div class="b-shelf">${shelf}</div>
    </main>
    ${hintBar([['OK', 'Watch channel'], ['dpad', 'Move'], ['Back', 'Exit']], 'b-hints')}
  </div>`;
}

function bPlayer() {
  const ch = MAIN;
  return `<div class="screen b-player">
    ${scene(ch)}
    <div class="b-player-shade"></div>
    <div class="scene-bug">
      <span class="ch-num">${ch.num}</span><span class="bug-name">${ch.name}</span><span class="live-pill"><i></i>Live</span>
    </div>
    <div class="top-row" style="position:absolute;top:44px;left:64px;right:64px;z-index:7">
      <span></span>${clock}
    </div>
    <div class="b-deck">
      <div class="b-deck-top">
        <div>
          <h2 class="b-deck-title">${ch.now.title}</h2>
          <div class="b-deck-meta"><span>${ch.now.start} – ${ch.now.end}</span><span class="dot"></span><span>${ch.now.year}</span><span class="dot"></span><span>${ch.now.genre}</span><span class="dot"></span><span>${ch.now.runtime}</span></div>
        </div>
        <div class="b-deck-actions">
          <button class="btn primary focus">${icon('guide')}Guide</button>
          <button class="btn">${icon('channels')}Channels</button>
          <button class="btn">${icon('cc')}Subtitles</button>
          <button class="btn">${icon('volume')}Audio</button>
        </div>
      </div>
      <div class="b-player-progress" style="--p:${ch.now.progress}%">
        <div class="a-progress-track"><span style="width:${ch.now.progress}%"></span></div>
        <div class="times"><span>${ch.now.start}</span><span>${ch.now.end}</span></div>
      </div>
    </div>
    ${hintBar([['OK', 'Open guide'], ['dpad', 'Channel / actions'], ['Back', 'Hide OSD']], 'b-hints')}
  </div>`;
}

function bGuideRow(row) {
  const progs = row.progs.map((p) => {
    const pos = schedulePct(p.start, p.end);
    const cls = ['b-prog'];
    if (p.current) cls.push('now');
    if (p.focus) cls.push('focus');
    const time = pos.width < 15 ? fmtMin(p.start) : `${fmtMin(p.start)} – ${fmtMin(p.end)}`;
    return `<div class="${cls.join(' ')}" style="left:${pos.left}%;width:${pos.width}%;--p:${p.p || 30}%">
      <div class="ttl">${p.title}</div><div class="tm">${time}</div>
    </div>`;
  }).join('');
  return `<div class="b-row">${progs}</div>`;
}

function bGuide() {
  const channelsHtml = GUIDE_ROWS.map((row) => {
    const ch = byNum(row.num);
    return `<div class="b-guide-ch${row.num === 304 ? ' active' : ''}" style="--c1:${ch.c1};--c2:${ch.c2}">
      <span class="logo">${ch.short}</span>
      <div><div class="nm">${ch.name}</div><div class="num">CH ${String(ch.num).padStart(2, '0')}</div></div>
    </div>`;
  }).join('');
  const rows = GUIDE_ROWS.map(bGuideRow).join('');
  const d = FOCUS_PROGRAM;
  return `<div class="screen b-guide">
    ${bTop('guide')}
    <main class="b-page">
      <div class="b-guide-layout">
        <section class="b-guide-col b-guide-channels">${channelsHtml}</section>
        <section class="b-guide-col b-guide-timeline">
          <div class="th"><span>10:00</span><span>10:30</span><span>11:00</span><span>11:30</span></div>
          <div class="rows">${rows}<div class="a-nowline" style="left:22.5%"></div></div>
        </section>
        <aside class="b-guide-col b-guide-detail">
          <div class="thumb">${scene(FOCUS_CHANNEL)}<span class="badge live-pill"><i></i>On now</span></div>
          <div class="eyebrow">${FOCUS_CHANNEL.name} · ${d.start} – ${d.end}</div>
          <h2>${d.title}</h2>
          <div class="meta"><span class="chip">${d.year}</span><span class="chip">${d.genre}</span><span class="chip">${d.runtime}</span></div>
          <p class="syn">${d.synopsis}</p>
          <div class="b-next">
            <div><div class="lbl">Next up</div><div class="nm">Signal Lost</div></div>
            <span class="tm">11:05</span>
          </div>
          <div class="actions">
            <button class="btn primary">${icon('play')}Watch channel</button>
            <button class="btn">${icon('info')}Program details</button>
          </div>
        </aside>
      </div>
    </main>
    ${hintBar([['OK', 'Watch channel'], ['dpad', 'Browse guide'], ['Back', 'Close guide']], 'b-hints')}
  </div>`;
}

function bSetCard(iconName, title, kicker, rows) {
  const rowsHtml = rows.map((r) => {
    const focus = r.focus ? ' focus' : '';
    let right;
    if (r.switch !== undefined) right = `<span class="b-switch${r.switch ? ' on' : ''}"></span>`;
    else right = `<span class="val">${r.value}</span>`;
    return `<div class="b-set-row${focus}">
      <span>${r.label}${r.sub ? `<span class="sub">${r.sub}</span>` : ''}</span>${right}
    </div>`;
  }).join('');
  return `<section class="b-set-card">
    <div class="b-set-card-head"><span class="b-set-card-title">${icon(iconName)}${title}</span><span class="b-set-card-kicker">${kicker}</span></div>
    ${rowsHtml}
  </section>`;
}

function bChannels() {
  const tiles = CHANNELS.map((ch) => {
    const focus = ch.num === 304 ? ' focus' : '';
    return `<article class="b-ch-tile${focus}" data-mark="${ch.short}" style="--c1:${ch.c1};--c2:${ch.c2}">
      <div class="b-ch-bg"></div>
      <div class="b-ch-top"><span class="num">CH ${String(ch.num).padStart(2, '0')}</span><span class="a-tile-live"><i></i>Live</span></div>
      <div class="name">${ch.name}</div>
      <div class="now">${ch.now.title}</div>
      <div class="bar"><span style="width:${ch.now.progress}%"></span></div>
    </article>`;
  }).join('');
  const shortcuts = `<a class="b-ch-tile b-ch-shortcut" href="?screen=guide">${icon('guide')}<span class="ttl">Full guide</span><span class="sub">Browse every channel by time.</span></a>
    <a class="b-ch-tile b-ch-shortcut" href="?screen=settings">${icon('settings')}<span class="ttl">Settings</span><span class="sub">Playback, picture and device.</span></a>`;
  return `<div class="screen b-channels">
    ${bTop('channels')}
    <main class="b-page">
      <div class="b-channels-grid">${tiles}${shortcuts}</div>
    </main>
    ${hintBar([['OK', 'Watch channel'], ['dpad', 'Browse channels'], ['Back', 'Close']], 'b-hints')}
  </div>`;
}

function bSettings() {
  const left = [
    bSetCard('server', 'Connection', 'Server', [
      { label: 'Server', value: 'Connected' },
      { label: 'Jellyfin', value: 'Connected' },
      { label: 'Device', sub: 'Living room', value: 'Paired' },
    ]),
    bSetCard('play', 'Playback', 'Player', [
      { label: 'Channel change animation', value: '', switch: true },
      { label: 'Preload lead', value: '3.0 s' },
      { label: 'OSD timeout', value: '5 s', focus: true },
      { label: 'Pause under guide', value: '', switch: false },
    ]),
    bSetCard('download', 'Offline cache', 'Device', [
      { label: 'Cached channels', value: String(CHANNELS.length) },
      { label: 'Guide window', value: '7 days' },
    ]),
  ].join('');
  const right = [
    bSetCard('sun', 'Picture & overlays', 'Player', [
      { label: 'Dim level', value: '35%' },
      { label: 'Guide scale', value: '100%' },
      { label: 'Guide transparency', value: '', switch: false },
      { label: 'Log level', value: 'Info' },
    ]),
    bSetCard('volume', 'Sound', 'Player', [
      { label: 'Volume', value: 'TV remote' },
      { label: 'Loudness leveling', value: '', switch: true },
      { label: 'Night mode', value: '', switch: false },
    ]),
    bSetCard('sliders', 'System', 'Device', [
      { label: 'Updates', value: 'Automatic' },
      { label: 'Diagnostics', value: 'Open' },
      { label: 'Version', value: '0.11.17' },
    ]),
  ].join('');
  return `<div class="screen b-settings">
    ${bTop('settings')}
    <main class="b-page">
      <div class="b-settings-grid">
        <div class="b-set-col">${left}</div>
        <div class="b-set-col">${right}</div>
      </div>
    </main>
    ${hintBar([['OK', 'Change'], ['dpad', 'Move'], ['Back', 'Close']], 'b-hints')}
  </div>`;
}

/* ================================ boot ================================ */

const SCREENS = {
  player: { label: 'Player', a: aPlayer, b: bPlayer },
  home: { label: 'Home', a: aHome, b: bHome },
  guide: { label: 'Guide', a: aGuide, b: bGuide },
  channels: { label: 'Channels', a: aChannels, b: bChannels },
  settings: { label: 'Settings', a: aSettings, b: bSettings },
};

const params = new URLSearchParams(location.search);
const variant = document.body.dataset.variant === 'b' ? 'b' : 'a';
const screen = SCREENS[params.get('screen')] ? params.get('screen') : (params.get('screen') === 'home' ? 'home' : 'player');
const clean = params.get('clean') === '1';
if (clean) document.body.classList.add('clean');

const tv = document.getElementById('tv');
tv.innerHTML = SCREENS[screen][variant]();

document.title = `Playhead TV — Android TV ${variant.toUpperCase()} · ${SCREENS[screen].label}`;

function fitStage() {
  const scale = Math.min(window.innerWidth / 1920, window.innerHeight / 1080);
  tv.style.transform = `scale(${scale})`;
}
window.addEventListener('resize', fitStage);
fitStage();

function renderBar() {
  const bar = document.getElementById('mockbar');
  if (!bar) return;
  const screens = Object.entries(SCREENS).map(([id, s]) =>
    `<a class="${id === screen ? 'active' : ''}" href="?screen=${id}">${s.label}</a>`).join('');
  bar.innerHTML = `${screens}
    <span class="sep"></span>
    <a class="${variant === 'a' ? 'active' : ''}" href="variant-a.html?screen=${screen}">A · Halo</a>
    <a class="${variant === 'b' ? 'active' : ''}" href="variant-b.html?screen=${screen}">B · Desk</a>
    <span class="sep"></span>
    <a href="index.html">Index</a>`;
}
renderBar();

window.addEventListener('keydown', (e) => {
  if (clean) return;
  const map = { '1': 'player', '2': 'home', '3': 'guide', '4': 'channels', '5': 'settings' };
  if (map[e.key]) {
    const p = new URLSearchParams(location.search);
    p.set('screen', map[e.key]);
    location.search = p.toString();
  }
});
