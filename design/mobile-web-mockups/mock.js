/* Playhead TV — mobile web UI mockups.
   Pure DOM/CSS placeholders: no playback, network or backend calls. */

const VARIANTS = {
  a: { letter: 'A', name: 'Stream', blurb: 'Picture-first home: 16:9 video card, actions and up-next below, channel strip, solid tabs.' },
  b: { letter: 'B', name: 'Dial', blurb: 'Remote-first: picture on top and the channel dial right underneath, floating dock, mono numbers.' },
  c: { letter: 'C', name: 'Panel', blurb: 'Crisp outlined cards: overlapping program card, two-column channel grid, per-channel agenda guide.' },
  d: { letter: 'D', name: 'Cinema', blurb: 'Edge-to-edge picture, glass sheet and floating dock, with a 90-minute timeline guide and CRT rings.' },
  e: { letter: 'E', name: 'Guide first', blurb: 'Schedule under the player: compact picture with quiet OSD, agenda below and channel cards.' },
};

const CHANNELS = [
  {
    num: 200, logo: '200', name: 'Action 24', short: 'A24', c1: '#1b3348', c2: '#08131f',
    now: 'Skyline Protocol', start: '09:40', ends: '11:43', progress: 38,
    next: 'Night Chase', nextTime: '11:43', after: 'Cold Signal', afterTime: '13:33',
    year: 2026, genre: 'Action', runtime: '2h 03m',
    synopsis: 'A retired agent is pulled back for one last job when a private orbital network goes dark.',
    schedule: [
      { time: '09:40', title: 'Skyline Protocol', meta: 'Now · 2026 · Action · 2h 03m', current: true, progress: 38 },
      { time: '11:43', title: 'Night Chase', meta: '2024 · Thriller · 1h 50m' },
      { time: '13:33', title: 'Cold Signal', meta: '2025 · Action · 1h 42m' },
      { time: '15:15', title: 'The Courier', meta: '2023 · Action · 1h 58m' },
    ],
    slots: [[0, 90, 'Skyline Protocol'], [90, 120, 'Night Chase']],
  },
  {
    num: 4, logo: '04', name: 'Broadcast', short: '04', c1: '#1d3a44', c2: '#08161a',
    now: 'Morning Briefing', start: '10:00', ends: '10:55', progress: 49,
    next: 'The Exchange', nextTime: '10:55', after: 'Market Watch', afterTime: '11:30',
    year: 2026, genre: 'News', runtime: '55 min',
    synopsis: 'Headlines, weather and the stories shaping the day, live from the studio.',
    schedule: [
      { time: '10:00', title: 'Morning Briefing', meta: 'Now · 2026 · News · 55 min', current: true, progress: 49 },
      { time: '10:55', title: 'The Exchange', meta: '2026 · Business · 35 min' },
      { time: '11:30', title: 'Market Watch', meta: '2026 · Business · 45 min' },
    ],
    slots: [[0, 55, 'Morning Briefing'], [55, 90, 'The Exchange']],
  },
  {
    num: 55, logo: '55', name: 'Docs', short: 'DOC', c1: '#1b2b3f', c2: '#08101a',
    now: 'Deep Ocean', start: '10:00', ends: '10:50', progress: 54,
    next: 'Built to Last', nextTime: '10:50', after: 'Wild Frontiers', afterTime: '11:35',
    year: 2025, genre: 'Documentary', runtime: '50 min',
    synopsis: 'Cameras follow the crews mapping a hidden ridge far below the surface.',
    schedule: [
      { time: '10:00', title: 'Deep Ocean', meta: 'Now · 2025 · Documentary · 50 min', current: true, progress: 54 },
      { time: '10:50', title: 'Built to Last', meta: '2024 · Engineering · 45 min' },
      { time: '11:35', title: 'Wild Frontiers', meta: '2025 · Nature · 50 min' },
    ],
    slots: [[0, 50, 'Deep Ocean'], [50, 90, 'Built to Last']],
  },
  {
    num: 103, logo: 'KIDS', name: 'Kids', short: 'KIDS', c1: '#2b3d52', c2: '#0a131f',
    now: 'Rocket Club', start: '10:00', ends: '10:35', progress: 77,
    next: 'Moon Friends', nextTime: '10:35', after: 'Pixel Pals', afterTime: '11:05',
    year: 2025, genre: 'Animation', runtime: '35 min',
    synopsis: 'Three young inventors build a cardboard rocket and plan a trip around the block.',
    schedule: [
      { time: '10:00', title: 'Rocket Club', meta: 'Now · 2025 · Animation · 35 min', current: true, progress: 77 },
      { time: '10:35', title: 'Moon Friends', meta: '2024 · Animation · 30 min' },
      { time: '11:05', title: 'Pixel Pals', meta: '2025 · Animation · 25 min' },
    ],
    slots: [[0, 35, 'Rocket Club'], [35, 65, 'Moon Friends'], [65, 90, 'Pixel Pals']],
  },
  {
    num: 209, logo: '209', name: 'Comedy', short: '209', c1: '#22334a', c2: '#090f18',
    now: 'The Late Bunch', start: '09:55', ends: '10:40', progress: 80,
    next: 'Corner Store', nextTime: '10:40', after: 'Roommates', afterTime: '11:10',
    year: 2024, genre: 'Sitcom', runtime: '45 min',
    synopsis: 'A group of old friends keeps finding new ways to argue about the little things.',
    schedule: [
      { time: '09:55', title: 'The Late Bunch', meta: 'Now · 2024 · Sitcom · 45 min', current: true, progress: 80 },
      { time: '10:40', title: 'Corner Store', meta: '2024 · Sitcom · 30 min' },
      { time: '11:10', title: 'Roommates', meta: '2023 · Sitcom · 30 min' },
    ],
    slots: [[0, 40, 'The Late Bunch'], [40, 68, 'Corner Store'], [68, 90, 'Roommates']],
  },
  {
    num: 304, logo: '304', name: 'Sci-Fi', short: 'SF', c1: '#16364b', c2: '#07131b',
    now: 'Orbit Nine', start: '10:15', ends: '11:05', progress: 24,
    next: 'Signal Lost', nextTime: '11:05', after: 'Deep Space', afterTime: '11:40',
    year: 2025, genre: 'Sci-Fi', runtime: '50 min',
    synopsis: 'A station crew receives a transmission that appears to come from its own future.',
    schedule: [
      { time: '10:15', title: 'Orbit Nine', meta: 'Now · 2025 · Sci-Fi · 50 min', current: true, progress: 24 },
      { time: '11:05', title: 'Signal Lost', meta: '2023 · Sci-Fi · 35 min' },
      { time: '11:40', title: 'Deep Space', meta: '2024 · Sci-Fi · 45 min' },
    ],
    slots: [[0, 15, 'Countdown'], [15, 65, 'Orbit Nine'], [65, 90, 'Signal Lost']],
  },
  {
    num: 990, logo: '990', name: 'Music', short: 'MIX', c1: '#283348', c2: '#090e18',
    now: 'Hall of Hits', start: '10:00', ends: '10:45', progress: 60,
    next: 'After Hours', nextTime: '10:45', after: 'Slow Jams', afterTime: '11:15',
    year: 2026, genre: 'Music', runtime: '45 min',
    synopsis: 'Non-stop videos, new releases and a few favorites from the archive.',
    schedule: [
      { time: '10:00', title: 'Hall of Hits', meta: 'Now · 2026 · Music · 45 min', current: true, progress: 60 },
      { time: '10:45', title: 'After Hours', meta: '2026 · Music · 30 min' },
      { time: '11:15', title: 'Slow Jams', meta: '2026 · Music · 45 min' },
    ],
    slots: [[0, 45, 'Hall of Hits'], [45, 75, 'After Hours'], [75, 90, 'Slow Jams']],
  },
  {
    num: 351, logo: '351', name: 'Western', short: '351', c1: '#2d3a49', c2: '#0a1017',
    now: 'Dust & Iron', start: '09:55', ends: '10:58', progress: 51,
    next: 'The Long Ride', nextTime: '10:58', after: 'Frontier Law', afterTime: '11:50',
    year: 2024, genre: 'Western', runtime: '63 min',
    synopsis: 'A quiet drifter rides into a town where the railway has gone missing.',
    schedule: [
      { time: '09:55', title: 'Dust & Iron', meta: 'Now · 2024 · Western · 63 min', current: true, progress: 51 },
      { time: '10:58', title: 'The Long Ride', meta: '2023 · Western · 52 min' },
      { time: '11:50', title: 'Frontier Law', meta: '2025 · Western · 45 min' },
    ],
    slots: [[0, 58, 'Dust & Iron'], [58, 90, 'The Long Ride']],
  },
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
  chevronLeft: '<path d="m15 18-6-6 6-6"/>',
  chevronRight: '<path d="m9 18 6-6-6-6"/>',
  clock: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
  monitor: '<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M8 20h8M12 16v4"/>',
  server: '<rect x="4" y="4" width="16" height="7" rx="2"/><rect x="4" y="13" width="16" height="7" rx="2"/><path d="M8 7.5h.01M8 16.5h.01"/>',
  remote: '<rect x="7" y="3" width="10" height="18" rx="3"/><path d="M11 7h2M12 12v.01M9.5 16h5"/>',
  download: '<path d="M12 3v12M7 10l5 5 5-5M4 20h16"/>',
  plugin: '<path d="M9 3v5M15 3v5M7 8h10v4a5 5 0 0 1-10 0V8ZM12 17v4"/>',
  log: '<path d="M5 5h14M5 10h10M5 15h14M5 20h7"/>',
  info: '<circle cx="12" cy="12" r="9"/><path d="M12 11v5M12 8v.01"/>',
  play: '<path d="m8 5 11 7-11 7V5Z"/>',
};

const state = { screen: 'home', selected: 200 };
const toggles = { clock: false, guidePicture: false, levelChannels: true };

const $ = (sel, root = document) => root.querySelector(sel);
const currentChannel = () => CHANNELS.find((c) => c.num === state.selected) || CHANNELS[0];
const icon = (name) => `<svg class="ic" viewBox="0 0 24 24" aria-hidden="true">${ICONS[name] || ''}</svg>`;

function topbar(variant) {
  return `<header class="topbar">
    <span class="brand-lockup">
      <img class="brand-mark" src="assets/logo-mark.png" alt="">
      <span class="brand-copy"><span class="brand-name">Playhead TV</span><span class="brand-sub">Web</span></span>
    </span>
    <div class="top-right">
      <span class="clock">10:27</span>
      <button class="icon-btn" data-action="nav" data-screen="settings" aria-label="Settings">${icon('settings')}</button>
    </div>
  </header>`;
}

function subHeader(variant, title, sub, badge) {
  return `<header class="screen-head">
    <button class="back-btn" data-action="nav" data-screen="home" aria-label="Back to player">${icon('chevronLeft')}</button>
    <div class="screen-head-copy">
      <h1 class="screen-title">${title}</h1>
      <div class="screen-sub">${sub}</div>
    </div>
    ${badge ? `<span class="head-badge">${badge}</span>` : ''}
  </header>`;
}

function tabs(active, variant) {
  const items = [
    ['home', 'tv', 'TV'],
    ['guide', 'guide', 'Guide'],
    ['channels', 'channels', 'Channels'],
    ['settings', 'settings', 'Settings'],
  ];
  return `<nav class="tabs" aria-label="Main navigation">
    ${items.map(([screen, ic, label]) => `<button class="tab ${active === screen ? 'active' : ''}" data-action="nav" data-screen="${screen}" aria-current="${active === screen ? 'page' : 'false'}">${icon(ic)}<span>${label}</span></button>`).join('')}
  </nav>`;
}

function osdChannel(ch) {
  return `<div class="osd-channel"><span class="ch-num">${ch.num}</span><span>${ch.name}</span></div>`;
}

function osdMeta(ch) {
  return `<div class="osd-meta"><span>${ch.year}</span><span class="dot"></span><span>${ch.genre}</span><span class="dot"></span><span>${ch.runtime}</span><span class="chip-hd">HD</span><span class="chip-hd">1080p</span></div>`;
}

function progressBlock(ch) {
  return `<div class="progress"><span style="--progress:${ch.progress}%"></span></div>
    <div class="osd-times"><span>${ch.start}</span><span>Ends ${ch.ends}</span></div>`;
}

function videoMarkup(ch, variant) {
  const minimal = variant === 'c' || variant === 'e';
  const markClass = ch.logo.length > 3 ? 'art-mark small' : 'art-mark';
  const overlay = minimal
    ? `<div class="video-osd">${osdChannel(ch)}</div>`
    : `<div class="video-osd">${osdChannel(ch)}<div class="osd-title">${ch.now}</div>${osdMeta(ch)}${progressBlock(ch)}</div>`;
  return `<div class="video-wrap">
    <div class="video" data-action="toggle-osd" role="button" tabindex="0" aria-label="Video placeholder: tap to toggle the player controls">
      <div class="video-art" style="--c1:${ch.c1};--c2:${ch.c2}">
        <div class="art-center">
          <span class="${markClass}">${ch.logo}</span>
          <span class="art-program">${ch.now}</span>
          <span class="art-kicker">Video placeholder · 16:9</span>
        </div>
      </div>
      <div class="video-top"><span class="live-pill"><i></i>LIVE</span><span class="quality">HD · 1080p</span></div>
      ${overlay}
      <span class="osd-hint">${icon('sliders')} Controls</span>
    </div>
  </div>`;
}

function actionButtons(variant) {
  return `<button class="action primary" data-action="nav" data-screen="guide">${icon('guide')}Guide</button>
    <button class="action" data-action="nav" data-screen="channels">${icon('channels')}Channels</button>
    <button class="action" data-action="placeholder" data-toast="Subtitle tracks are a placeholder">${icon('cc')}CC</button>
    <button class="action" data-action="placeholder" data-toast="Audio tracks are a placeholder">${icon('volume')}Audio</button>
    <button class="action" data-action="placeholder" data-toast="Dimmer level is a placeholder">${icon('sun')}Dimmer</button>`;
}

function nextMarkup(ch) {
  return `<div class="card upnext">
    <span class="next-mark">${ch.nextTime}</span>
    <div class="upnext-copy"><b>Up next · ${ch.next}</b><span>Stay on ${ch.num} · ${ch.name}</span></div>
  </div>`;
}

function channelCards(ch) {
  return CHANNELS.map((c) => `<button class="ch-card ${c.num === ch.num ? 'active' : ''}" data-action="tune" data-num="${c.num}">
    <div class="ch-mini"><span class="ch-badge">${c.logo}</span><span class="ch-name">${c.name}</span></div>
    <div class="ch-now">${c.now}</div>
    <div class="ch-time">${c.start}–${c.ends}</div>
  </button>`).join('');
}

function channelStrip(ch, variant) {
  return `<div class="section-title strip-label"><h2>${variant === 'e' ? 'Switch channel' : 'Channels'}</h2><span>${CHANNELS.length} placeholders</span></div>
    <div class="h-strip ${variant === 'a' || variant === 'e' ? 'tight' : ''}">${channelCards(ch)}</div>`;
}

function programCard(ch) {
  return `<section class="program-card">
    ${osdChannel(ch)}
    <div class="osd-title">${ch.now}</div>
    ${osdMeta(ch)}
    <p class="synopsis">${ch.synopsis}</p>
    ${progressBlock(ch)}
    <div class="actions">${actionButtons('c')}</div>
  </section>`;
}

function agendaMarkup(ch) {
  return `<div class="agenda">
    ${ch.schedule.map((item) => `<button class="ag-item ${item.current ? 'current' : ''}" data-action="placeholder" data-toast="Program details are a placeholder">
      <span class="ag-time">${item.time}</span>
      <span class="ag-body">
        <span class="ag-title">${item.title}${item.current ? '<span class="now-tag">NOW</span>' : ''}</span>
        <span class="ag-meta">${item.meta}</span>
        ${item.current ? `<span class="ag-progress"><span style="--progress:${item.progress}%"></span></span>` : ''}
      </span>
    </button>`).join('')}
  </div>`;
}

function dialRows(ch) {
  return CHANNELS.map((c) => `<button class="dial-row ${c.num === ch.num ? 'active' : ''}" data-action="tune" data-num="${c.num}">
    <span class="dial-num">${c.num}</span>
    <span class="dial-copy"><span class="dial-name">${c.name}</span><span class="dial-now">${c.now}</span></span>
    <span class="dial-meta">${c.num === ch.num ? 'ON AIR' : c.ends}</span>
  </button>`).join('');
}

/* ---------- home ---------- */
function screenHome(variant) {
  const ch = currentChannel();
  if (variant === 'a') {
    return `<section class="screen screen-home">
      ${topbar(variant)}
      <div class="screen-body home-body">
        ${videoMarkup(ch, variant)}
        <div class="actions now-actions">${actionButtons(variant)}</div>
        ${nextMarkup(ch)}
        ${channelStrip(ch, variant)}
      </div>
      ${tabs('home', variant)}
    </section>`;
  }
  if (variant === 'b') {
    return `<section class="screen screen-home">
      ${topbar(variant)}
      <div class="screen-body home-body">
        ${videoMarkup(ch, variant)}
        <div class="home-actions">${actionButtons(variant)}</div>
        <div class="dial-head"><h2>Channel dial</h2><span>${ch.num} tuned</span></div>
        <div class="dial">${dialRows(ch)}</div>
      </div>
      ${tabs('home', variant)}
    </section>`;
  }
  if (variant === 'c') {
    return `<section class="screen screen-home">
      ${topbar(variant)}
      <div class="screen-body home-body">
        <div class="player-card">${videoMarkup(ch, variant)}</div>
        ${programCard(ch)}
        ${nextMarkup(ch)}
        ${channelStrip(ch, variant)}
      </div>
      ${tabs('home', variant)}
    </section>`;
  }
  if (variant === 'd') {
    return `<section class="screen screen-home">
      ${topbar(variant)}
      <div class="screen-body home-body">
        ${videoMarkup(ch, variant)}
        <div class="imm-sheet">
          <p class="eyebrow">Tap the picture to toggle the OSD</p>
          <p class="synopsis">${ch.synopsis}</p>
          <div class="actions">${actionButtons(variant)}</div>
          ${nextMarkup(ch)}
          ${channelStrip(ch, variant)}
        </div>
      </div>
      ${tabs('home', variant)}
    </section>`;
  }
  return `<section class="screen screen-home">
    ${topbar(variant)}
    <div class="screen-body home-body">
      ${videoMarkup(ch, variant)}
      <div class="actions home-actions">${actionButtons(variant)}</div>
      <section class="on-air-card">
        <div class="card-kicker"><span>Today on ${ch.num} · ${ch.name}</span><time>${ch.start}–${ch.ends}</time></div>
        ${agendaMarkup(ch)}
      </section>
      ${channelStrip(ch, variant)}
    </div>
    ${tabs('home', variant)}
  </section>`;
}

/* ---------- guide ---------- */
function guideList(ch) {
  return `<div class="list">
    ${CHANNELS.map((c) => `<button class="g-row ${c.num === ch.num ? 'active' : ''}" data-action="tune" data-num="${c.num}">
      <span class="g-num">${c.num}</span>
      <span class="g-main">
        <span class="g-title">${c.now}</span>
        <span class="g-sub">${c.name} · Next: ${c.next} at ${c.nextTime}</span>
        <span class="g-progress"><span style="--progress:${c.progress}%"></span></span>
      </span>
      <span class="g-time">ends<br>${c.ends}</span>
    </button>`).join('')}
  </div>`;
}

function guideAgenda(ch) {
  return `<div class="chips">
      ${CHANNELS.map((c) => `<button class="chip ${c.num === ch.num ? 'active' : ''}" data-action="guide-channel" data-num="${c.num}"><b>${c.num}</b>${c.name}</button>`).join('')}
    </div>
    <div class="card" style="margin:2px 14px 10px;padding:12px 13px">
      ${osdChannel(ch)}
      <div class="osd-title" style="color:var(--text);text-shadow:none;font-size:18px">${ch.now}</div>
      ${osdMeta(ch)}
      <p class="synopsis" style="margin-top:8px">${ch.synopsis}</p>
      ${progressBlock(ch)}
    </div>
    ${agendaMarkup(ch)}`;
}

function guideTimeline(ch) {
  const nowPct = (31 / 90) * 100;
  return `<div class="card guide-spot">
      ${osdChannel(ch)}
      <div class="osd-title">${ch.now}</div>
      ${osdMeta(ch)}
      <p class="synopsis" style="margin:7px 0 0;font-size:11.5px;line-height:1.45;color:var(--muted)">${ch.synopsis}</p>
    </div>
    <div class="tl-wrap">
      <div class="tl-head"><span></span><span>10:00</span><span>10:30</span><span>11:00</span><span>11:30</span></div>
      ${CHANNELS.slice(0, 5).map((c) => `<div class="tl-row">
        <button class="tl-chan" data-action="tune" data-num="${c.num}"><b>${c.num}</b><span>${c.name}</span></button>
        <div class="tl-track">
          <div class="tl-now" style="--now:${nowPct}%"></div>
          ${c.slots.filter(([a]) => a < 90).map(([a, b, title]) => {
            const left = Math.max(0, a) / 90 * 100;
            const width = Math.max(0, Math.min(90, b) - Math.max(0, a)) / 90 * 100;
            const active = a <= 31 && 31 < b;
            const end = Math.min(90, b) + 600;
            const hh = String(Math.floor(end / 60)).padStart(2, '0');
            const mm = String(end % 60).padStart(2, '0');
            return `<button class="tl-block ${active ? 'active' : ''}" style="left:${left}%;width:${width}%" data-action="tune" data-num="${c.num}">
              <b>${title}</b><span>to ${hh}:${mm}</span>
            </button>`;
          }).join('')}
        </div>
      </div>`).join('')}
    </div>`;
}

function screenGuide(variant) {
  const ch = currentChannel();
  const title = variant === 'd' ? 'Guide' : variant === 'b' ? 'Guide' : variant === 'e' ? 'Guide' : 'Guide';
  const sub = variant === 'd' ? '90 min · 10:00–11:30 · timeline' : variant === 'c' ? `${ch.num} · ${ch.name} · today` : `${channelsCount()} channels · now & next`;
  const badge = variant === 'd' ? '90 min' : 'Today 10:27';
  const body = variant === 'd' ? guideTimeline(ch) : variant === 'c' ? guideAgenda(ch) : guideList(ch);
  return `<section class="screen">
    ${subHeader(variant, title, sub, badge)}
    <div class="screen-body">
      ${variant === 'e' ? `<div class="chips"><button class="chip active"><b>All</b>channels</button><button class="chip"><b>200</b>Action</button><button class="chip"><b>4</b>News</button></div>` : ''}
      ${body}
    </div>
    ${tabs('guide', variant)}
  </section>`;
}

const channelsCount = () => `${CHANNELS.length}`;

/* ---------- channels ---------- */
function channelsList(ch) {
  return `<div class="chan-list">
    ${CHANNELS.map((c) => `<button class="ch-row ${c.num === ch.num ? 'active' : ''}" data-action="tune" data-num="${c.num}">
      <span class="ch-badge">${c.logo}</span>
      <span class="ch-row-copy"><span class="ch-row-name">${c.num} · ${c.name}</span><span class="ch-row-now">${c.now}</span></span>
      <span class="ch-row-time">${c.num === ch.num ? 'ON AIR' : c.ends}</span>
    </button>`).join('')}
  </div>`;
}

function channelsGrid(ch) {
  return `<div class="chan-grid">
    ${CHANNELS.map((c) => `<button class="chan-tile ${c.num === ch.num ? 'active' : ''}" data-action="tune" data-num="${c.num}">
      <span class="tile-mark">${c.short}</span>
      <span class="num">${c.num}</span>
      <span class="tile-name">${c.name}</span>
      <span class="tile-now">${c.now}<br><span style="opacity:.72">${c.start}–${c.ends}</span></span>
    </button>`).join('')}
  </div>`;
}

function screenChannels(variant) {
  const ch = currentChannel();
  const body = (variant === 'c' || variant === 'd') ? channelsGrid(ch) : channelsList(ch);
  return `<section class="screen">
    ${subHeader(variant, 'Channels', `${CHANNELS.length} placeholder channels · ${ch.num} tuned`, 'Placeholder')}
    <div class="screen-body">${body}</div>
    ${tabs('channels', variant)}
  </section>`;
}

/* ---------- settings ---------- */
function settingRow({ ico, label, sub, value, toggle, key }) {
  const right = toggle
    ? `<span class="switch ${toggles[key] ? 'on' : ''}" role="switch" aria-checked="${toggles[key] ? 'true' : 'false'}"></span>`
    : value
      ? `<span class="set-value">${value}</span>`
      : `<span style="color:var(--muted);display:grid;place-items:center">${icon('chevronRight')}</span>`;
  const action = toggle ? `data-action="toggle-setting" data-key="${key}" aria-pressed="${toggles[key] ? 'true' : 'false'}"` : `data-action="placeholder" data-toast="${label} is a placeholder"`;
  return `<button class="set-row" ${action}>
    <span class="set-ico">${icon(ico)}</span>
    <span class="set-copy"><span class="set-label">${label}</span>${sub ? `<span class="set-sub">${sub}</span>` : ''}</span>
    ${right}
  </button>`;
}

function settingsGroup(label, rows) {
  return `<div class="settings-group">
    <div class="group-label">${label}</div>
    <div class="set-list">${rows.map(settingRow).join('')}</div>
  </div>`;
}

function screenSettings(variant) {
  const groups = [
    settingsGroup('Connection', [
      { ico: 'server', label: 'Server', sub: 'Connected to the placeholder server', value: 'Connected' },
      { ico: 'remote', label: 'Remap controls', sub: 'Keyboard, remote and gamepad' },
      { ico: 'download', label: 'Offline cache', sub: 'Guide and schedule stored locally', value: 'Ready' },
      { ico: 'plugin', label: 'Plugins', sub: 'Content sources outside the media server' },
    ]),
    settingsGroup('Picture & playback', [
      { ico: 'monitor', label: 'Interface size', value: 'Auto' },
      { ico: 'clock', label: 'Always show the clock', toggle: true, key: 'clock' },
      { ico: 'guide', label: 'Live picture in the guide', sub: 'Off · the picture leaves while the guide is open', toggle: true, key: 'guidePicture' },
      { ico: 'volume', label: 'Level the channels', sub: 'Keep loudness even between channels', toggle: true, key: 'levelChannels' },
      { ico: 'sliders', label: 'Preload lead', value: '20 s' },
      { ico: 'sliders', label: 'Channel switch delay', value: '3 s' },
    ]),
    settingsGroup('Device', [
      { ico: 'log', label: 'Log level', value: 'Info' },
      { ico: 'info', label: 'Diagnostics', sub: 'Recent log in memory' },
    ]),
  ];
  return `<section class="screen">
    ${subHeader(variant, 'Settings', 'Placeholder controls · mock only', 'v0.11.6 mock')}
    <div class="screen-body"><div style="height:2px"></div>${groups.join('')}<div style="height:16px"></div></div>
    ${tabs('settings', variant)}
  </section>`;
}

/* ---------- variant switcher ---------- */
function mountChrome(variant) {
  const tab = document.createElement('button');
  tab.className = 'variant-tab';
  tab.type = 'button';
  tab.setAttribute('aria-label', `Switch mockup variant (current ${VARIANTS[variant].letter}: ${VARIANTS[variant].name})`);
  tab.innerHTML = `${VARIANTS[variant].letter}<span class="dot"></span>`;
  tab.addEventListener('click', () => $('#variant-sheet')?.classList.add('open'));

  const sheet = document.createElement('div');
  sheet.id = 'variant-sheet';
  sheet.className = 'variant-sheet';
  sheet.innerHTML = `<div class="vs-card" role="dialog" aria-modal="true" aria-label="Choose a mockup variant">
    <div class="vs-head"><h2>Choose a mockup</h2><button class="vs-close" type="button" aria-label="Close">✕</button></div>
    <p class="vs-note">Same placeholder content and same screens in every variant — only hierarchy, positions, sizes and colors change. Open one, tap the picture to toggle the OSD, and use the tabs to visit Guide, Channels and Settings.</p>
    <div class="vs-list">
      ${Object.entries(VARIANTS).map(([key, info]) => `<a class="vs-item ${key === variant ? 'current' : ''}" href="variant-${key}.html">
        <span class="vs-letter">${info.letter}</span>
        <span><b>${info.name}</b><small>${info.blurb}</small></span>
        <span class="vs-check">${key === variant ? '✓' : ''}</span>
      </a>`).join('')}
    </div>
    <a class="vs-all" href="index.html">All mockups & comparison</a>
  </div>`;
  sheet.addEventListener('click', (e) => {
    if (e.target === sheet || e.target.closest('.vs-close')) sheet.classList.remove('open');
  });
  document.body.append(tab, sheet);
}

function showToast(text) {
  let el = $('#mock-toast');
  if (!el) {
    el = document.createElement('div');
    el.id = 'mock-toast';
    el.className = 'toast';
    document.body.append(el);
  }
  el.textContent = text;
  el.classList.add('show');
  clearTimeout(showToast._timer);
  showToast._timer = setTimeout(() => el.classList.remove('show'), 1700);
}

function handleClick(event, variant) {
  const el = event.target.closest('[data-action]');
  if (!el) return;
  const action = el.dataset.action;
  if (action === 'nav') {
    state.screen = el.dataset.screen || 'home';
    render(variant);
  } else if (action === 'tune') {
    state.selected = Number(el.dataset.num) || CHANNELS[0].num;
    state.screen = 'home';
    render(variant);
  } else if (action === 'guide-channel') {
    state.selected = Number(el.dataset.num) || CHANNELS[0].num;
    render(variant);
  } else if (action === 'toggle-osd') {
    el.classList.toggle('osd-hidden');
  } else if (action === 'toggle-setting') {
    const key = el.dataset.key;
    toggles[key] = !toggles[key];
    const sw = el.querySelector('.switch');
    sw.classList.toggle('on', toggles[key]);
    sw.setAttribute('aria-checked', toggles[key] ? 'true' : 'false');
    el.setAttribute('aria-pressed', toggles[key] ? 'true' : 'false');
  } else if (action === 'placeholder') {
    showToast(el.dataset.toast || 'Placeholder control');
  }
}

function render(variant) {
  const app = $('#app');
  if (!app) return;
  if (state.screen === 'guide') app.innerHTML = screenGuide(variant);
  else if (state.screen === 'channels') app.innerHTML = screenChannels(variant);
  else if (state.screen === 'settings') app.innerHTML = screenSettings(variant);
  else app.innerHTML = screenHome(variant);
}

function init() {
  const app = $('#app');
  if (!app) return;
  const variant = (app.dataset.variant || 'a').toLowerCase();
  const params = new URLSearchParams(location.search);
  const screen = params.get('screen');
  if (['home', 'guide', 'channels', 'settings'].includes(screen)) state.screen = screen;
  const num = Number(params.get('channel'));
  if (CHANNELS.some((c) => c.num === num)) state.selected = num;
  document.documentElement.dataset.variant = variant;
  app.classList.add(`v-${variant}`);
  document.documentElement.classList.add(`v-${variant}`);
  mountChrome(variant);
  app.addEventListener('click', (e) => handleClick(e, variant));
  app.addEventListener('keydown', (e) => {
    if ((e.key === 'Enter' || e.key === ' ') && e.target.matches('[data-action="toggle-osd"]')) {
      e.preventDefault();
      e.target.classList.toggle('osd-hidden');
    }
  });
  render(variant);
}

document.addEventListener('DOMContentLoaded', init);
