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
    num: 4, name: 'Broadcast', short: 'BC', c1: '#1d3a44', c2: '#08161a',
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
    num: 209, name: 'Comedy', short: 'COM', c1: '#22334a', c2: '#090f18',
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
    num: 351, name: 'Western', short: 'WES', c1: '#2d3a49', c2: '#0a1017',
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
    num: 12, name: 'Newsroom', short: 'NEWS', c1: '#18404a', c2: '#06141a',
    now: { title: 'The Briefing', start: '10:00', end: '10:30', progress: 90, year: 2026, genre: 'News', runtime: '30 min',
      synopsis: 'A fast round of the stories moving markets and the world right now.' },
    next: { title: 'World Desk', time: '10:30' },
  },
  {
    num: 18, name: 'Cinema', short: 'CIN', c1: '#26394f', c2: '#080e17',
    now: { title: 'Night Chase', start: '09:35', end: '11:25', progress: 39, year: 2024, genre: 'Thriller', runtime: '1h 50m',
      synopsis: 'A courier takes one last package across the city before sunrise.' },
    next: { title: 'The Courier', time: '11:25' },
  },
  {
    num: 27, name: 'Drama', short: 'DRA', c1: '#21324a', c2: '#080e19',
    now: { title: 'Cold Signal', start: '10:10', end: '11:52', progress: 18, year: 2025, genre: 'Drama', runtime: '1h 42m',
      synopsis: 'A small coastal town hears a radio signal it was never meant to receive.' },
    next: { title: 'Harbor Lights', time: '11:52' },
  },
  {
    num: 42, name: 'Sports', short: 'SPT', c1: '#1d3d3a', c2: '#071413',
    now: { title: 'Matchday Live', start: '09:30', end: '11:30', progress: 46, year: 2026, genre: 'Sports', runtime: '2h 00m',
      synopsis: 'Full coverage of the afternoon fixture with a studio desk at half-time.' },
    next: { title: 'The Final Whistle', time: '11:30' },
  },
  {
    num: 68, name: 'Nature', short: 'NAT', c1: '#173b3d', c2: '#061515',
    now: { title: 'Wild Frontiers', start: '10:00', end: '10:50', progress: 54, year: 2025, genre: 'Nature', runtime: '50 min',
      synopsis: 'A season above the tree line, where weather decides who stays.' },
    next: { title: 'River Delta', time: '10:50' },
  },
];

const EXTRA_CHANNELS = [
  {
    num: 301, name: "Filmes 80's", short: 'F80', c1: '#2b3048', c2: '#090d18',
    now: { title: 'Midnight Run', start: '10:00', end: '11:45', progress: 42, year: 1988, genre: 'Action', runtime: '1h 45m',
      synopsis: 'A bounty hunter crosses the country with one last client and a very full wallet.' },
    next: { title: 'The Last Starfighter', time: '11:45' },
  },
  {
    num: 500, name: 'History', short: 'HIS', c1: '#2a3140', c2: '#090c13',
    now: { title: 'Empires of Steel', start: '10:00', end: '10:55', progress: 49, year: 2025, genre: 'History', runtime: '55 min',
      synopsis: 'How railways, bridges and the telegraph redrew the map in fifty years.' },
    next: { title: 'The Silk Road', time: '10:55' },
  },
];
const WALL_CHANNELS = [...CHANNELS, ...EXTRA_CHANNELS];
const TOTAL_CHANNELS = 52;

const byNum = (num) => CHANNELS.find((c) => c.num === num) || EXTRA_CHANNELS.find((c) => c.num === num);
const MAIN = byNum(200);
const FOCUS_CHANNEL = byNum(304);
const FOCUS_PROGRAM = FOCUS_CHANNEL.now;

const GUIDE_ROWS = [
  {
    num: 200, progs: [
      { start: -20, end: 103, title: 'Skyline Protocol', current: true },
      { start: 103, end: 180, title: 'Night Chase' },
    ],
  },
  {
    num: 4, progs: [
      { start: 0, end: 55, title: 'Morning Briefing', current: true },
      { start: 55, end: 90, title: 'The Exchange' },
      { start: 90, end: 150, title: 'Market Watch' },
      { start: 150, end: 180, title: 'Weather Now' },
    ],
  },
  {
    num: 304, progs: [
      { start: 0, end: 15, title: 'Prelude' },
      { start: 15, end: 65, title: 'Orbit Nine', current: true, focus: true },
      { start: 65, end: 100, title: 'Signal Lost' },
      { start: 100, end: 135, title: 'Deep Space' },
      { start: 135, end: 180, title: 'Night Signal' },
    ],
  },
  {
    num: 55, progs: [
      { start: 0, end: 50, title: 'Deep Ocean', current: true },
      { start: 50, end: 95, title: 'Built to Last' },
      { start: 95, end: 140, title: 'Wild Frontiers' },
      { start: 140, end: 180, title: 'Beyond the Ridge' },
    ],
  },
  {
    num: 103, progs: [
      { start: 0, end: 35, title: 'Rocket Club', current: true },
      { start: 35, end: 65, title: 'Moon Friends' },
      { start: 65, end: 90, title: 'Pixel Pals' },
      { start: 90, end: 120, title: 'Story Time' },
      { start: 120, end: 180, title: 'Cartoon Hour' },
    ],
  },
  {
    num: 209, progs: [
      { start: -5, end: 40, title: 'The Late Bunch', current: true },
      { start: 40, end: 70, title: 'Corner Store' },
      { start: 70, end: 100, title: 'Roommates' },
      { start: 100, end: 130, title: 'Late Set' },
      { start: 130, end: 180, title: 'After Hours' },
    ],
  },
];

const B_GUIDE_ROWS = [
  ...GUIDE_ROWS,
  {
    num: 42, progs: [
      { start: 0, end: 120, title: 'Matchday Live', current: true },
      { start: 120, end: 180, title: 'The Final Whistle' },
    ],
  },
  {
    num: 990, progs: [
      { start: 0, end: 45, title: 'Hall of Hits', current: true },
      { start: 45, end: 90, title: 'After Hours' },
      { start: 90, end: 135, title: 'Midnight Mix' },
      { start: 135, end: 180, title: 'Rewind' },
    ],
  },
];

const MOSAIC_OUTER = [
  [4, 1, 1], [55, 1, 2], [103, 1, 3], [209, 1, 4],
  [304, 2, 1], [351, 2, 4],
  [990, 3, 1], [12, 3, 4],
  [18, 4, 1], [27, 4, 2], [42, 4, 3], [68, 4, 4],
];

/* Icon paths adapted from Lucide (https://lucide.dev), ISC License. */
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
  prev: '<path d="M6 5v14M10 12l8-6v12l-8-6Z"/>',
  next: '<path d="M18 5v14M14 12 6 6v12l8-6Z"/>',
  rewind: '<path d="M11 7 5 12l6 5V7ZM19 7l-6 5 6 5V7Z"/>',
  forward: '<path d="m13 7 6 5-6 5V7ZM5 7l6 5-6 5V7Z"/>',
  live: '<circle cx="12" cy="12" r="4"/><path d="M5.6 5.6a9 9 0 0 0 0 12.8M18.4 5.6a9 9 0 0 1 0 12.8"/>',
  plugin: '<path d="M9 3v4M15 3v4M7 7h10v4a5 5 0 0 1-10 0V7ZM12 16v5"/>',
  check: '<path d="m5 12 4.5 4.5L19 7"/>',
  chev: '<path d="m9 18 6-6-6-6"/>',
  captions: '<rect width="18" height="14" x="3" y="5" rx="2" ry="2"/><path d="M7 15h4m4 0h2M7 11h2m4 0h4"/>',
  'audio-lines': '<path d="M2 10v3"/><path d="M6 6v11"/><path d="M10 3v18"/><path d="M14 8v7"/><path d="M18 5v13"/><path d="M22 10v3"/>',
  'sun-dim': '<circle cx="12" cy="12" r="4"/><path d="M12 4h.01"/><path d="M20 12h.01"/><path d="M12 20h.01"/><path d="M4 12h.01"/><path d="M17.657 6.343h.01"/><path d="M17.657 17.657h.01"/><path d="M6.343 17.657h.01"/><path d="M6.343 6.343h.01"/>',
  timer: '<line x1="10" x2="14" y1="2" y2="2"/><line x1="12" x2="15" y1="14" y2="11"/><circle cx="12" cy="14" r="8"/>',
  bug: '<path d="M12 20v-9"/><path d="M14 7a4 4 0 0 1 4 4v3a6 6 0 0 1-12 0v-3a4 4 0 0 1 4-4z"/><path d="M14.12 3.88 16 2"/><path d="M21 21a4 4 0 0 0-3.81-4"/><path d="M21 5a4 4 0 0 1-3.55 3.97"/><path d="M22 13h-4"/><path d="M3 21a4 4 0 0 1 3.81-4"/><path d="M3 5a4 4 0 0 0 3.55 3.97"/><path d="M6 13H2"/><path d="m8 2 1.88 1.88"/><path d="M9 7.13V6a3 3 0 1 1 6 0v1.13"/>',
  'skip-forward': '<path d="M21 4v16"/><path d="M6.029 4.285A2 2 0 0 0 3 6v12a2 2 0 0 0 3.029 1.715l9.997-5.998a2 2 0 0 0 .003-3.432z"/>',
  'fast-forward': '<path d="M12 6a2 2 0 0 1 3.414-1.414l6 6a2 2 0 0 1 0 2.828l-6 6A2 2 0 0 1 12 18z"/><path d="M2 6a2 2 0 0 1 3.414-1.414l6 6a2 2 0 0 1 0 2.828l-6 6A2 2 0 0 1 2 18z"/>',
  eye: '<path d="M2.062 12.348a1 1 0 0 1 0-.696 10.75 10.75 0 0 1 19.876 0 1 1 0 0 1 0 .696 10.75 10.75 0 0 1-19.876 0"/><circle cx="12" cy="12" r="3"/>',
  clock: '<circle cx="12" cy="12" r="10"/><path d="M12 6v6l4 2"/>',
  clapperboard: '<path d="m12.296 3.464 3.02 3.956"/><path d="M20.2 6 3 11l-.9-2.4c-.3-1.1.3-2.2 1.3-2.5l13.5-4c1.1-.3 2.2.3 2.5 1.3z"/><path d="M3 11h18v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="m6.18 5.276 3.1 3.899"/>',
  'calendar-days': '<path d="M8 2v3"/><path d="M16 2v3"/><rect x="3" y="3" width="18" height="18" rx="2"/><path d="M3 9h18"/><path d="M8 13h.01"/><path d="M12 13h.01"/><path d="M16 13h.01"/><path d="M8 17h.01"/><path d="M12 17h.01"/><path d="M16 17h.01"/>',
  'monitor-play': '<path d="M15.033 9.44a.647.647 0 0 1 0 1.12l-4.065 2.352a.645.645 0 0 1-.968-.56V7.648a.645.645 0 0 1 .967-.56z"/><path d="M12 17v4"/><path d="M8 21h8"/><rect x="2" y="3" width="20" height="14" rx="2"/>',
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

function clockPill(end = '') {
  return `<span class="clock-pill"><span class="clock-ic">${icon('clock')}</span><span class="clock-time">10:27</span>${end ? `<span class="clock-end">Ends ${end}</span>` : ''}</span>`;
}

/* Synthetic channel logo wordmarks: real logos are uploaded images with any
   aspect ratio; channels without one fall back to their initials badge. */
const CHANNEL_LOGOS = {
  200: { cls: 'lg-action', html: 'ACTION<span class="lg-accent">24</span>' },
  4: { cls: 'lg-broadcast', html: 'BROADCAST' },
  55: { cls: 'lg-docs', html: 'docs<span class="lg-dot">.</span>' },
  103: { cls: 'lg-kids', html: 'KIDS' },
  209: { cls: 'lg-comedy', html: 'COMEDY' },
  304: { cls: 'lg-scifi', html: 'SCI<span class="lg-slash">/</span>FI' },
  351: { cls: 'lg-western', html: 'WESTERN' },
  990: { cls: 'lg-music', html: 'MUSIC<span class="lg-dot">.</span>' },
  12: { cls: 'lg-news', html: 'NEWS<span class="lg-accent">12</span>' },
  18: { cls: 'lg-cinema', html: 'CINEMA' },
  27: { cls: 'lg-drama', html: 'DRAMA' },
  42: { cls: 'lg-sports', html: 'SPORTS' },
  68: { cls: 'lg-nature', html: 'NATURE' },
  500: { cls: 'lg-history', html: 'HISTORY' },
};

function channelLogo(ch, cls = '') {
  const l = CHANNEL_LOGOS[ch.num];
  if (!l) return '';
  return `<span class="ch-brand ${l.cls} ${cls}" role="img" aria-label="${ch.name}">${l.html}</span>`;
}

function channelLogoOrFallback(ch, cls = '') {
  return channelLogo(ch, cls) || `<span class="ch-brand-fallback ${cls}" role="img" aria-label="${ch.name}">${ch.short}</span>`;
}

function programArt(ch, title) {
  return `${scene(ch)}<div class="program-art-shade"></div><div class="program-art-title">${title}</div>`;
}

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

function schedulePct(start, end, span = 120) {
  const left = Math.max(0, start);
  const right = Math.min(span, end);
  return { left: (left / span) * 100, width: Math.max(2.5, ((right - left) / span) * 100) };
}

function nowFillPct(start, end, now = 27, span = 180) {
  const left = Math.max(0, start);
  const right = Math.min(span, end);
  if (right <= left) return 0;
  return Math.max(0, Math.min(100, ((now - left) / (right - left)) * 100));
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
    ${clockPill()}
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
      <div class="a-home-meta"><span class="chip accent">${CHANNELS.length} channels live</span>${clockPill()}</div>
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

function bTop(active, meta = '') {
  const tabs = [
    ['home', 'Home', 'tv'],
    ['guide', 'Guide', 'guide'],
    ['channels', 'Channels', 'channels'],
    ['settings', 'Settings', 'settings'],
  ];
  const tabsHtml = tabs.map(([id, label, ic]) => `<a class="b-tab${active === id ? ' active' : ''}" href="?screen=${id}">${icon(ic)}${label}</a>`).join('');
  const metaHtml = meta ? `<span class="chip accent">${meta}</span>` : '';
  return `<header class="b-top">
    ${brandLockup()}
    <nav class="b-tabs">${tabsHtml}</nav>
    <div class="b-top-right">${metaHtml}${clockPill()}</div>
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
    ${bTop('home', `${TOTAL_CHANNELS} channels`)}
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
            <div class="b-next-main"><span class="b-next-ic">${icon('skip-forward')}</span><div><div class="lbl">Next up</div><div class="nm">${ch.next.title}</div></div></div>
            <span class="tm">${icon('clock')}${ch.next.time}</span>
          </div>
          <div class="b-info-actions">
            <button class="btn primary focus">${icon('play')}Watch</button>
            <button class="btn">${icon('guide')}Guide</button>
          </div>
        </aside>
      </div>
      <div class="b-shelf-head"><h3>Channels</h3><span>All ${TOTAL_CHANNELS} channels</span></div>
      <div class="b-shelf">${shelf}</div>
    </main>
    ${hintBar([['OK', 'Watch channel'], ['dpad', 'Move'], ['Back', 'Exit']], 'b-hints')}
  </div>`;
}

function bPlayer() {
  const ch = MAIN;
  const focusTransport = params.get('focus') === 'transport';
  const modal = params.get('modal');
  const panel = params.get('panel') === 'settings';
  const dim = Math.max(0, Math.min(70, Number(params.get('dim') || 0)));
  const osdRaw = Number(params.get('osd') || 5);
  const osd = [5, 10, 30].includes(osdRaw) ? osdRaw : 5;
  const debug = params.get('debug') === '1';
  const p = ch.now.progress;
  const track = `<div class="a-progress-track"><span class="buf" style="width:${Math.min(100, p + 18)}%"></span><span class="fill" style="width:${p}%"></span></div>`;
  const compactTimeline = `<a class="b-timeline-compact" href="?screen=player&focus=transport" aria-label="Focus playback timeline">
    <span class="b-tl-play">${icon('play')}</span>
    <span class="b-tl-track">${track}</span>
  </a>`;
  const expandedTimeline = `<div class="b-timeline-expanded">
    <div class="b-transport">
      <div class="b-transport-btns">
        <button class="b-ts-btn" aria-label="Previous program">${icon('prev')}<span>Prev</span></button>
        <button class="b-ts-btn" aria-label="Rewind 10 seconds">${icon('rewind')}<span>10s</span></button>
        <button class="b-ts-btn primary focus" aria-label="Play">${icon('play')}<span>Play</span></button>
        <button class="b-ts-btn" aria-label="Forward 10 seconds">${icon('forward')}<span>10s</span></button>
        <button class="b-ts-btn" aria-label="Next program">${icon('next')}<span>Next</span></button>
      </div>
      <span class="b-ts-state"><i></i>Paused · 0:12 behind live</span>
      <a class="b-ts-btn go-live" href="?screen=player" aria-label="Go live">${icon('live')}<span>Go live</span></a>
    </div>
    <div class="b-player-progress">
      ${track}
      <div class="times"><span>${ch.now.start}</span><span>${p}% · 1h 16m left</span><span>${ch.now.end}</span></div>
    </div>
  </div>`;
  const quietActions = `<div class="b-quiet-actions">
    <a href="?screen=channels">${icon('channels')}<span>Channels</span></a>
    <a href="?screen=player&modal=subtitles">${icon('cc')}<span>Subtitles</span></a>
    <a href="?screen=player&modal=audio">${icon('volume')}<span>Audio</span></a>
    <a href="?screen=player&panel=settings">${icon('settings')}<span>Settings</span></a>
  </div>`;
  const debugPanel = debug ? `<aside class="b-debug-panel" aria-label="Debug overlay">
    <div class="b-debug-head">Debug overlay</div>
    <div class="row"><span>Engine</span><b>Media3 · server transcode</b></div>
    <div class="row"><span>Video</span><b>H.264 High · 1920×1080 · 60</b></div>
    <div class="row"><span>Audio</span><b>AAC 5.1 · 48 kHz</b></div>
    <div class="row"><span>Buffer</span><b>1.8 s · 2.4 Mbps</b></div>
    <div class="row"><span>Latency</span><b>42 ms · 0 dropped</b></div>
    <div class="row"><span>OSD</span><b>${osd} s · dim ${dim}%</b></div>
  </aside>` : '';
  const hints = focusTransport
    ? [['OK', 'Play'], ['dpad', 'Transport / actions'], ['Back', 'Hide OSD']]
    : [['OK', 'Guide'], ['Down', 'Timeline'], ['Back', 'Hide OSD']];
  const dimLayer = dim > 0 ? `<div class="b-player-dim" style="background:rgba(0,0,0,${(dim / 100).toFixed(2)})"></div>` : '';
  const modalHtml = (modal === 'subtitles' || modal === 'audio') ? bTrackModal(modal) : '';
  const panelHtml = panel ? bQuickPanel(dim, osd, debug) : '';
  return `<div class="screen b-player${focusTransport ? ' timeline-open' : ''}">
    ${scene(ch)}
    <div class="b-player-shade"></div>
    ${dimLayer}
    <div class="b-player-top">
      <div class="scene-bug">
        <span class="scene-bug-logo">${channelLogoOrFallback(ch, 'md')}</span>
        <span class="bug-ch">CH ${ch.num}</span>
      </div>
      ${clockPill(ch.now.end)}
    </div>
    ${debugPanel}
    <div class="b-deck">
      <div class="b-deck-main">
        <h2 class="b-deck-title">${ch.now.title}</h2>
        <div class="b-deck-meta">
          <span class="b-meta-item">${icon('clock')}${ch.now.start} – ${ch.now.end}</span>
          <span class="b-meta-item">${icon('clapperboard')}${ch.now.genre}</span>
          <span class="b-meta-item">${icon('timer')}${ch.now.runtime}</span>
        </div>
      </div>
      <div class="b-timeline">${focusTransport ? expandedTimeline : compactTimeline}</div>
    </div>
    ${quietActions}
    ${hintBar(hints, 'b-hints')}
    ${modalHtml}
    ${panelHtml}
  </div>`;
}

function bQuickPanel(dim, osd, debug) {
  const nextDim = dim >= 60 ? 0 : dim + 20;
  const osdChoices = [5, 10, 30];
  const nextOsd = osdChoices[(osdChoices.indexOf(osd) + 1) % osdChoices.length];
  const base = '?screen=player&panel=settings';
  const dimLabel = dim > 0 ? `${dim}%` : 'Off';
  return `<div class="b-modal-layer b-qs-layer">
    <a class="b-modal-scrim" href="?screen=player" aria-label="Close"></a>
    <section class="b-track-modal b-qs-panel" role="dialog" aria-label="Quick settings">
      <header class="b-modal-head">
        <div>
          <div class="eyebrow">Player controls</div>
          <h2>Quick settings</h2>
        </div>
        <a class="b-modal-close" href="?screen=player">Close</a>
      </header>
      <div class="b-qs-list">
        <a class="b-qs-row focus" href="?screen=player&modal=subtitles">
          <span class="b-qs-row-ic">${icon('captions')}</span>
          <span class="b-qs-copy"><b>Subtitles</b><span>Default subtitle track</span></span>
          <span class="b-qs-value">English</span>
          <span class="b-qs-chev">${icon('chev')}</span>
        </a>
        <a class="b-qs-row" href="?screen=player&modal=audio">
          <span class="b-qs-row-ic">${icon('audio-lines')}</span>
          <span class="b-qs-copy"><b>Audio</b><span>Track for this channel</span></span>
          <span class="b-qs-value">English 5.1</span>
          <span class="b-qs-chev">${icon('chev')}</span>
        </a>
        <a class="b-qs-row" href="${base}&dim=${nextDim}&osd=${osd}" aria-label="Change dim screen, currently ${dimLabel}">
          <span class="b-qs-row-ic">${icon('sun-dim')}</span>
          <span class="b-qs-copy"><b>Dim screen</b><span>Darken the video only</span></span>
          <span class="b-qs-meter"><i style="width:${dim}%"></i></span>
          <span class="b-qs-value">${dimLabel}</span>
        </a>
        <a class="b-qs-row" href="${base}&dim=${dim}&osd=${nextOsd}" aria-label="Change OSD timeout, currently ${osd} seconds">
          <span class="b-qs-row-ic">${icon('timer')}</span>
          <span class="b-qs-copy"><b>OSD timeout</b><span>Hide controls after idle</span></span>
          <span class="b-qs-value">${osd} s</span>
          <span class="b-qs-chev">${icon('chev')}</span>
        </a>
        <a class="b-qs-row" href="?screen=player&debug=${debug ? '0' : '1'}">
          <span class="b-qs-row-ic">${icon('bug')}</span>
          <span class="b-qs-copy"><b>Debug overlay</b><span>Player stats on screen</span></span>
          <span class="b-qs-switch${debug ? ' on' : ''}"><i></i></span>
          <span class="b-qs-value">${debug ? 'On' : 'Off'}</span>
        </a>
      </div>
      <a class="b-qs-all" href="?screen=settings">
        <span class="b-qs-all-ic">${icon('settings')}</span>
        <span class="b-qs-copy"><b>All settings</b><span>Connection, playback, picture, sound and device</span></span>
        <span class="b-qs-chev">${icon('chev')}</span>
      </a>
    </section>
  </div>`;
}

function bTrackModal(kind) {
  const ch = MAIN;
  const isAudio = kind === 'audio';
  const options = isAudio ? [
    { label: 'English 5.1', sub: 'AAC · 5.1 · Channel default', current: true },
    { label: 'English Stereo', sub: 'AAC · 2.0' },
    { label: 'Portuguese (BR)', sub: 'AAC · 2.0' },
  ] : [
    { label: 'Off', sub: 'No subtitles' },
    { label: 'English', sub: 'SRT · Default', current: true },
    { label: 'English (SDH)', sub: 'Closed captions · CC' },
    { label: 'Spanish', sub: 'SRT' },
    { label: 'Portuguese (BR)', sub: 'SRT' },
  ];
  const rows = options.map((o) => `<div class="b-track-row${o.current ? ' current focus' : ''}" tabindex="0">
      <span class="b-track-check">${o.current ? icon('check') : ''}</span>
      <span class="b-track-copy"><b>${o.label}</b><span>${o.sub}</span></span>
      ${o.current ? '<span class="chip">Selected</span>' : ''}
    </div>`).join('');
  const title = isAudio ? 'Audio' : 'Subtitles';
  const note = isAudio
    ? 'Audio follows the channel default. A manual pick stays for this channel until it changes.'
    : 'Subtitles stay on for this channel until you change them.';
  return `<div class="b-modal-layer">
    <a class="b-modal-scrim" href="?screen=player" aria-label="Close"></a>
    <section class="b-track-modal" role="dialog" aria-label="${title}">
      <header class="b-modal-head">
        <div>
          <div class="eyebrow">${ch.name} · ${ch.now.title}</div>
          <h2>${title}</h2>
        </div>
        <a class="b-modal-close" href="?screen=player">Close</a>
      </header>
      <div class="b-track-list">${rows}</div>
      <footer class="b-modal-foot">${icon('info')}<span>${note}</span></footer>
    </section>
  </div>`;
}

function bGuideRow(row) {
  const span = 180;
  const now = 27;
  const progs = row.progs.map((p) => {
    const pos = schedulePct(p.start, p.end, span);
    const cls = ['b-prog'];
    if (p.current) cls.push('now');
    if (p.focus) cls.push('focus');
    const fill = p.current ? nowFillPct(p.start, p.end, now, span) : 0;
    const time = pos.width < 9 ? fmtMin(p.start) : `${fmtMin(p.start)} – ${fmtMin(p.end)}`;
    return `<div class="${cls.join(' ')}" style="left:${pos.left}%;width:${pos.width}%">
      ${p.current ? `<span class="b-fill" style="width:${fill}%"></span>` : ''}
      <div class="ttl">${p.title}</div><div class="tm">${time}</div>
    </div>`;
  }).join('');
  return `<div class="b-row">${progs}</div>`;
}

function bGuide() {
  const channelsHtml = B_GUIDE_ROWS.map((row) => {
    const ch = byNum(row.num);
    const cls = ['b-guide-ch'];
    if (row.num === 304) cls.push('active');
    if (row.num === MAIN.num) cls.push('playing');
    return `<div class="${cls.join(' ')}" style="--c1:${ch.c1};--c2:${ch.c2}">
      <div class="copy">
        <div class="nm b-guide-logo">${channelLogoOrFallback(ch, 'sm')}</div>
        <div class="num">CH ${ch.num}${row.num === MAIN.num ? '<span class="watch-dot"></span>' : ''}</div>
      </div>
    </div>`;
  }).join('');
  const rows = B_GUIDE_ROWS.map(bGuideRow).join('');
  const d = FOCUS_PROGRAM;
  return `<div class="screen b-guide">
    ${bTop('guide', `${B_GUIDE_ROWS.length} of ${TOTAL_CHANNELS} channels`)}
    <main class="b-page">
      <div class="b-guide-layout">
        <section class="b-guide-col b-guide-channels">
          <div class="th b-guide-date"><span class="b-guide-date-main">${icon('calendar-days')}Wed, Dec 30</span><span class="now-ref">${icon('clock')}10:27</span></div>
          ${channelsHtml}
        </section>
        <section class="b-guide-col b-guide-timeline">
          <div class="th"><span>10:00</span><span>10:30</span><span>11:00</span><span>11:30</span><span>12:00</span><span>12:30</span></div>
          <div class="rows">${rows}<div class="a-nowline" style="left:15%"></div></div>
        </section>
        <aside class="b-guide-col b-guide-detail">
          <div class="thumb program-art">
            ${programArt(FOCUS_CHANNEL, d.title)}
            <span class="detail-logo">${channelLogoOrFallback(FOCUS_CHANNEL, 'sm')}</span>
            <span class="chip preview-chip">${icon('eye')}Live preview</span>
          </div>
          <div class="eyebrow">CH 304 · Sci-Fi · ${d.start} – ${d.end}</div>
          <h2>${d.title}</h2>
          <div class="meta">
            <span class="chip">${icon('calendar-days')}${d.year}</span><span class="chip">TV-14</span>
            <span class="chip">${icon('monitor-play')}H.264 1080p</span><span class="chip">${icon('audio-lines')}AAC 5.1</span>
            <span class="chip">${icon('timer')}50 min</span><span class="chip">★ 8.1</span>
          </div>
          <div class="b-detail-progress">
            <div class="a-progress-track"><span style="width:24%"></span></div>
            <div class="times"><span>${d.start}</span><span>38 min left of 50 min</span><span>${d.end}</span></div>
          </div>
          <p class="syn">${d.synopsis}</p>
          <div class="b-next">
            <div class="b-next-main"><span class="b-next-ic">${icon('skip-forward')}</span><div><div class="lbl">Next up</div><div class="nm">Signal Lost</div></div></div>
            <span class="tm">${icon('clock')}11:05</span>
          </div>
          <div class="b-next b-later">
            <div class="b-next-main"><span class="b-next-ic">${icon('fast-forward')}</span><div><div class="lbl">After that</div><div class="nm">Deep Space</div></div></div>
            <span class="tm">${icon('clock')}11:40</span>
          </div>
          <div class="b-guide-tip">${icon('info')}<span>OK watches CH 304 live · hold OK for program details</span></div>
        </aside>
      </div>
    </main>
    ${hintBar([['OK', 'Watch live'], ['dpad', 'Browse guide'], ['Back', 'Close guide']], 'b-hints')}
  </div>`;
}

function bSetGroup(title, tiles) {
  const tilesHtml = tiles.map((t) => `<article class="b-set-tile${t.focus ? ' focus' : ''}" tabindex="0">
    <span class="b-set-ic">${icon(t.icon)}</span>
    <div class="b-set-copy">
      <div class="b-set-title">${t.title}</div>
      <div class="b-set-sub">${t.sub}</div>
    </div>
  </article>`).join('');
  return `<section class="b-set-group">
    <h2 class="b-set-group-head">${title}</h2>
    <div class="b-set-tiles">${tilesHtml}</div>
  </section>`;
}

function bSettings() {
  const connection = bSetGroup('Connection', [
    { icon: 'server', title: 'Connection', sub: 'Media server and Playhead TV addresses', focus: true },
    { icon: 'server', title: 'Server', sub: 'Change server or pair this device again' },
    { icon: 'plugin', title: 'Plugins', sub: 'Content sources outside the media server' },
    { icon: 'download', title: 'Offline cache', sub: 'Saved guide and images for offline playback' },
  ]);
  const player = bSetGroup('Player', [
    { icon: 'play', title: 'Playback', sub: 'Preload, channel change, guide picks and browser playback' },
    { icon: 'sun', title: 'Picture & overlays', sub: 'Interface size, banner, clock, dimmer and animations' },
    { icon: 'volume', title: 'Sound', sub: 'Level the channels and loudness limits' },
  ]);
  const device = bSetGroup('Device', [
    { icon: 'sliders', title: 'Remap controls', sub: 'Keyboard, remote and gamepad bindings' },
    { icon: 'settings', title: 'System', sub: 'Full screen, log level and diagnostics' },
  ]);
  return `<div class="screen b-settings">
    ${bTop('settings')}
    <main class="b-page">
      <div class="b-settings-head">
        <div><h1>Settings</h1><p>Connection, player and device options.</p></div>
        <span class="chip accent">Version 0.11.17</span>
      </div>
      <div class="b-settings-grid">${connection}${player}${device}</div>
    </main>
    ${hintBar([['OK', 'Open'], ['dpad', 'Move'], ['Back', 'Close']], 'b-hints')}
  </div>`;
}

function cHome() {
  const tiles = MOSAIC_OUTER.map(([num, row, col]) => {
    const ch = byNum(num);
    const hasLogo = Boolean(CHANNEL_LOGOS[ch.num]);
    return `<article class="a-tile c-tile" tabindex="0" data-mark="${ch.short}" aria-label="Channel ${ch.num} ${ch.name}: ${ch.now.title}" style="--c1:${ch.c1};--c2:${ch.c2};grid-row:${row};grid-column:${col}">
      <div class="c-tile-top">
        ${channelLogoOrFallback(ch, 'tile')}
        <span class="c-tile-end">${ch.now.end}</span>
      </div>
      <div class="c-tile-copy">
        ${hasLogo ? '' : `<div class="a-tile-name">${ch.name}</div>`}
        <div class="a-tile-now${hasLogo ? ' only' : ''}">${ch.now.title}</div>
      </div>
    </article>`;
  }).join('');
  const feature = `<section class="a-feature c-feature focus" tabindex="0" aria-label="Focused channel ${MAIN.num} ${MAIN.name}">
    ${scene(MAIN)}
  </section>`;
  return `<div class="screen a-home c-home">
    ${bTop('home', '13 of 52 channels')}
    <main class="a-mosaic c-mosaic">${tiles}${feature}</main>
    ${hintBar([['OK', 'Watch channel'], ['dpad', 'Move'], ['Back', 'Exit…']], 'a-home-hints b-hints')}
  </div>`;
}

function bChannels() {
  const tiles = WALL_CHANNELS.map((ch) => {
    const cls = ['b-ch-tile'];
    if (ch.num === 304) cls.push('focus');
    if (ch.num === MAIN.num) cls.push('playing');
    const hasLogo = Boolean(CHANNEL_LOGOS[ch.num]);
    return `<article class="${cls.join(' ')}" tabindex="0" aria-label="Channel ${ch.num} ${ch.name}: ${ch.now.title}, ${ch.now.start} to ${ch.now.end}" style="--c1:${ch.c1};--c2:${ch.c2}">
      <div class="b-ch-bg"></div>
      <div class="b-ch-top"><span class="num">CH ${ch.num}</span>${ch.num === MAIN.num ? '<span class="watching-pill">Watching</span>' : ''}</div>
      <div class="b-ch-logo-row">${channelLogoOrFallback(ch, 'card')}</div>
      <div class="b-ch-copy">
        ${hasLogo ? '' : `<div class="name">${ch.name}</div>`}
        <div class="now${hasLogo ? ' only' : ''}">${ch.now.title}</div>
      </div>
    </article>`;
  }).join('');
  return `<div class="screen b-channels">
    ${bTop('channels', '52 channels')}
    <main class="b-page">
      <div class="b-channels-head">
        <div><h1>Channels</h1><p>Page 1 of 4</p></div>
        <div class="b-pager"><span class="chip accent">1–15 of 52</span><span class="b-pager-dots"><i class="on"></i><i></i><i></i><i></i></span></div>
      </div>
      <div class="b-channels-grid">${tiles}</div>
    </main>
    ${hintBar([['OK', 'Watch channel'], ['dpad', 'Browse channels'], ['Back', 'Close']], 'b-hints')}
  </div>`;
}

/* ================================ boot ================================ */

const SCREENS = {
  player: { label: 'Player', a: aPlayer, b: bPlayer, c: bPlayer },
  home: { label: 'Home', a: aHome, b: bHome, c: cHome },
  guide: { label: 'Guide', a: aGuide, b: bGuide, c: bGuide },
  channels: { label: 'Channels', a: aChannels, b: bChannels, c: bChannels },
  settings: { label: 'Settings', a: aSettings, b: bSettings, c: bSettings },
};

const params = new URLSearchParams(location.search);
const bodyVariant = document.body.dataset.variant;
const variant = ['a', 'b', 'c'].includes(bodyVariant) ? bodyVariant : 'a';
const screen = SCREENS[params.get('screen')] ? params.get('screen') : (params.get('screen') === 'home' ? 'home' : 'player');
const clean = params.get('clean') === '1';
if (clean) document.body.classList.add('clean');

const tv = document.getElementById('tv');
tv.innerHTML = SCREENS[screen][variant]();

document.title = `Playhead TV — Android TV ${variant.toUpperCase()}${variant === 'c' ? ' Hybrid' : ''} · ${SCREENS[screen].label}`;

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
    <a class="${variant === 'c' ? 'active' : ''}" href="variant-c.html?screen=${screen}">C · Hybrid</a>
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
