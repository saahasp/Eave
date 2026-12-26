/* Eave site. Vanilla JS, no dependencies, no build step.
   The island here is a small re-creation of the app's notch: one black shape, sprung with the app's
   own numbers (open: response 0.34 s, damping 0.9; close: response 0.26 s, critically damped). */

// Change the repository in one place. The <html data-repo> attribute wins if present.
const CONFIG = {
  repo: document.documentElement.dataset.repo || 'saahasp/Eave',
  autoPeekEveryMs: 6500,
};

(() => {
  'use strict';

  const root = document.documentElement;
  const repoUrl = `https://github.com/${CONFIG.repo}`;
  const mqReduce = matchMedia('(prefers-reduced-motion: reduce)');
  const mqFine = matchMedia('(hover: hover) and (pointer: fine)');
  let reduce = mqReduce.matches;
  root.classList.toggle('rm', reduce);

  const $ = (s, el = document) => el.querySelector(s);
  const $$ = (s, el = document) => Array.from(el.querySelectorAll(s));
  const clamp = (v, a, b) => Math.min(b, Math.max(a, v));
  const icon = (name, cls = '') => `<svg aria-hidden="true" class="${cls}"><use href="#i-${name}"/></svg>`;

  /* ---------- Repository links ---------- */
  $$('[data-repo-link]').forEach((a) => { a.href = repoUrl + a.dataset.repoLink; });
  $$('[data-repo-text]').forEach((el) => { el.textContent = CONFIG.repo; });

  /* ---------- Springs ---------- */
  const SPRINGS = {
    open: { response: 0.34, damping: 0.9 },
    close: { response: 0.26, damping: 1.0 },
    proximity: { response: 0.32, damping: 0.55 },
    snappy: { response: 0.22, damping: 0.7 },
    smooth: { response: 0.34, damping: 0.9 },
    relaxed: { response: 0.55, damping: 1.0 },
    bouncy: { response: 0.42, damping: 0.62 },
  };

  function stepSpring(s, dt, p) {
    const k = (2 * Math.PI / p.response) ** 2;
    const c = (4 * Math.PI * p.damping) / p.response;
    const a = -k * (s.x - s.t) - c * s.v;
    s.v += a * dt;
    s.x += s.v * dt;
  }
  const settled = (s) => Math.abs(s.x - s.t) < 0.01 && Math.abs(s.v) < 0.01;

  // Sample a spring into a CSS linear() easing so CSS transitions move like the app.
  function springEasing(p, points = 48) {
    const s = { x: 0, v: 0, t: 1 };
    const dt = 1 / 600;
    const xs = [0];
    let t = 0;
    while (t < 3 && !(t > 0.05 && Math.abs(1 - s.x) < 0.0015 && Math.abs(s.v) < 0.02)) { stepSpring(s, dt, p); t += dt; xs.push(s.x); }
    const out = [];
    for (let i = 0; i <= points; i++) out.push(+xs[Math.round((i / points) * (xs.length - 1))].toFixed(4));
    out[out.length - 1] = 1;
    return { easing: `linear(${out.join(', ')})`, duration: t };
  }
  if (CSS.supports('transition-timing-function', 'linear(0, 1)')) {
    const set = (name, p) => root.style.setProperty(name, springEasing(p).easing);
    set('--spring-open', SPRINGS.open);
    set('--spring-bouncy', SPRINGS.bouncy);
    set('--spring-snappy', SPRINGS.snappy);
    set('--spring-smooth', SPRINGS.smooth);
    set('--spring-relaxed', SPRINGS.relaxed);
  }

  /* ---------- Shared fake data (all fictional) ---------- */
  const TRACKS = [
    { t: 'Glass Harbor', a: 'The Quiet Hours', art: 'linear-gradient(135deg, #ffb36b 0%, #e0574f 48%, #3b1e5a 100%)', tint: '#f4a77a', dur: 222 },
    { t: 'Low Orbit', a: 'Paper Satellites', art: 'linear-gradient(140deg, #b6f0f7 0%, #3fb5c8 45%, #1b3f7a 100%)', tint: '#8fdcec', dur: 198 },
    { t: 'Night Market', a: 'Sora Lane', art: 'linear-gradient(150deg, #ffe08a 0%, #ff7a59 50%, #7a2f6b 100%)', tint: '#ffc27a', dur: 245 },
  ];
  const music = { i: 0, elapsed: 71, playing: true, listeners: new Set() };
  const notifyMusic = (why) => music.listeners.forEach((fn) => fn(why));
  function skipTrack(dir = 1) {
    music.i = (music.i + dir + TRACKS.length) % TRACKS.length;
    music.elapsed = 0;
    notifyMusic('track');
  }
  const FOCUS_TOTAL = 25 * 60;
  const timer = { left: 24 * 60 + 18, listeners: new Set() };
  setInterval(() => {
    timer.left = timer.left > 0 ? timer.left - 1 : FOCUS_TOTAL;
    timer.listeners.forEach((fn) => fn());
    if (music.playing) {
      music.elapsed += 1;
      if (music.elapsed >= TRACKS[music.i].dur) skipTrack(1); else notifyMusic('tick');
    }
  }, 1000);
  const mmss = (n) => `${Math.floor(n / 60)}:${String(Math.floor(n % 60)).padStart(2, '0')}`;

  /* ---------- Module views ---------- */
  const MODULES = [
    { id: 'focus', label: 'Focus', icon: 'timer', h: 170 },
    { id: 'music', label: 'Music', icon: 'music', h: 142 },
    { id: 'calendar', label: 'Calendar', icon: 'calendar', h: 176 },
    { id: 'shelf', label: 'Shelf', icon: 'tray', h: 128 },
    { id: 'clipboard', label: 'Clipboard', icon: 'clipboard', h: 168 },
    { id: 'notes', label: 'Notes', icon: 'note', h: 188 },
    { id: 'system', label: 'System', icon: 'gauge', h: 160 },
    { id: 'agents', label: 'Agents', icon: 'sparkle', h: 226 },
  ];
  const modIndex = (id) => MODULES.findIndex((m) => m.id === id);

  function calendarGrid() {
    const now = new Date();
    const y = now.getFullYear(); const m = now.getMonth(); const today = now.getDate();
    const first = new Date(y, m, 1).getDay();
    const days = new Date(y, m + 1, 0).getDate();
    const prevDays = new Date(y, m, 0).getDate();
    const cells = Math.ceil((first + days) / 7) * 7;
    const ev = new Set([today, today + 1, today + 3, today + 6, today - 2, today - 5]);
    const dl = new Set([today + 2, today + 8, today - 1]);
    let html = ['S', 'M', 'T', 'W', 'T', 'F', 'S'].map((d) => `<span class="wd">${d}</span>`).join('');
    for (let i = 0; i < cells; i++) {
      const d = i - first + 1;
      if (d < 1) html += `<span class="d dim">${prevDays + d}</span>`;
      else if (d > days) html += `<span class="d dim">${d - days}</span>`;
      else {
        const cls = ['d', d === today ? 'today' : '', dl.has(d) ? 'dl' : ev.has(d) ? 'ev' : ''].join(' ');
        html += `<span class="${cls}">${d}</span>`;
      }
    }
    const month = now.toLocaleDateString(undefined, { month: 'long' });
    return `<div class="c-month-h"><b>${month}</b><span>${y}</span></div><div class="c-grid">${html}</div>`;
  }

  function moduleHTML(id) {
    const tr = TRACKS[music.i];
    switch (id) {
      case 'focus': {
        const bars = [0.55, 0.8, 0.35, 0.95, 0.6, 0.7, 0.25];
        const letters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
        return `<div class="m m-focus" data-m="focus">
          <div class="f-ring"><svg viewBox="0 0 140 140"><circle class="rt" cx="70" cy="70" r="62"/><circle class="rf" cx="70" cy="70" r="62" data-ring-big/></svg>
            <div class="f-center"><span class="f-time" data-timer>24:18</span><span class="f-phase">Focus</span></div></div>
          <div class="f-side">
            <p class="n-label">Linked task</p><p class="n-title">Problem set 4</p><p class="n-sub">Linear algebra, due tomorrow</p>
            <div class="f-actions"><span class="n-pill">${icon('pause')}Pause</span><span class="n-pill">${icon('plus')}5 min</span><span class="n-pill">${icon('stop')}Stop</span></div>
            <div class="f-week"><div class="f-bars">${bars.map((h, i) => `<span class="f-bar${i === 4 ? ' is-today' : ''}" style="--h:${h};--d:${i}"><i></i><span>${letters[i]}</span></span>`).join('')}</div>
              <div><p class="f-streak">6-day streak</p><p class="n-sub">3 h 10 min this week</p></div></div>
          </div></div>`;
      }
      case 'music':
        return `<div class="m m-music" data-m="music" style="--art:${tr.art};--tint:${tr.tint}">
          <div class="mu-art"><div class="mu-cover"></div></div>
          <div class="mu-info">
            <div class="mu-top"><p class="mu-title" data-mu-title>${tr.t}</p><span class="wave">${'<i></i>'.repeat(5)}</span></div>
            <p class="mu-artist" data-mu-artist>${tr.a}</p>
            <div class="mu-bar"><div class="mu-fill" data-mu-fill></div></div>
            <div class="mu-times"><span data-mu-el>1:11</span><span data-mu-dur>${mmss(tr.dur)}</span></div>
            <div class="mu-ctrls">
              <button type="button" class="mu-btn is-on" aria-label="Shuffle" aria-pressed="true" data-mu="shuffle">${icon('shuffle')}</button>
              <button type="button" class="mu-btn" aria-label="Previous track" data-mu="prev">${icon('prev')}</button>
              <button type="button" class="mu-btn mu-btn--play" aria-label="Pause" data-mu="play">${icon('pause')}</button>
              <button type="button" class="mu-btn" aria-label="Next track" data-mu="next">${icon('next')}</button>
              <button type="button" class="mu-btn" aria-label="Repeat" aria-pressed="false" data-mu="repeat">${icon('repeat')}</button>
            </div>
          </div></div>`;
      case 'calendar':
        return `<div class="m m-cal" data-m="calendar">
          <div class="c-month">${calendarGrid()}</div>
          <div class="c-agenda">
            <div class="c-next"><div><b>Design review</b><span>in 12 min, Google Meet</span></div><span class="c-join">Join</span></div>
            <div class="c-rows">
              <div class="c-r"><time>10:30</time><i></i><span>Study block: linear algebra</span></div>
              <div class="c-r"><time>1:00 PM</time><i class="dl"></i><span>Lab 3 write-up due (Canvas)</span></div>
              <div class="c-r"><time>4:15 PM</time><i></i><span>Office hours</span></div>
            </div>
            <div class="c-weather">${icon('weather')}12°, partly cloudy. High 15°.</div>
          </div></div>`;
      case 'shelf': {
        const tiles = [
          `<span class="s-ico">${icon('doc')}<b style="--c:#ff6b5e">PDF</b></span><span class="s-name">lab-report.pdf</span>`,
          `<span class="s-thumb"></span><span class="s-name">diagram.png</span>`,
          `<span class="s-ico">${icon('doc')}<b style="--c:#ffd36b">ZIP</b></span><span class="s-name">slides.zip</span>`,
          `<span class="s-ico">${icon('text')}</span><span class="s-name">Snippet</span>`,
        ];
        return `<div class="m m-shelf" data-m="shelf">
          <div class="s-tiles">${tiles.map((t, i) => `<span class="s-tile" style="--d:${i}">${t}</span>`).join('')}<span class="s-tile s-drop" style="--d:4">${icon('plus')}Drop files</span></div>
          <div class="s-actions"><span class="n-pill">${icon('airdrop')}AirDrop</span><span class="n-pill">${icon('share')}Share</span><span class="n-pill">${icon('doc')}Combine PDF</span><span class="n-pill">${icon('tray')}Zip</span></div>
        </div>`;
      }
      case 'clipboard': {
        const items = [
          [icon('text'), 'Meeting notes: launch moves to Friday', 'now'],
          [icon('link'), `github.com/${CONFIG.repo}`, '2 min'],
          ['<span class="k-sw"></span>', '#3FB5C8', `${icon('star')}pinned`],
          [icon('doc'), 'diagram.png, 1.2 MB', '1 h'],
        ];
        return `<div class="m m-clip" data-m="clipboard">
          <div class="k-search"><span class="k-field">${icon('search')}Search clipboard</span><span class="k-pick" title="Color picker">${icon('dropper')}</span></div>
          <div class="k-list">${items.map(([ic, t, m], i) => `<div class="k-item" style="--d:${i}"><span class="k-i">${ic}</span><span class="k-t">${t}</span><span class="k-m">${m}</span></div>`).join('')}</div>
        </div>`;
      }
      case 'notes':
        return `<div class="m m-notes" data-m="notes">
          <div class="no-list">
            <span class="k-field">${icon('search')}Search notes</span>
            <div class="no-item is-sel"><b>${icon('pin')}Lab write-up</b><span>Intro, method, results</span></div>
            <div class="no-item"><b>Gift ideas</b><span>Film camera, a good pen</span></div>
            <div class="no-item"><b>Questions for Friday</b><span>Ask about the deadline</span></div>
          </div>
          <div class="no-ed"><h4>Lab write-up</h4><p>Intro: what we measured and why. Method: three titrations, average the last two. Results table, then the error discussion<span class="caret"></span></p>
            <div class="no-foot"><span>Saved</span><span class="n-pill">${icon('check')}Send to Google Tasks</span></div></div>
        </div>`;
      case 'system': {
        const pts = [14, 18, 12, 22, 19, 26, 21, 17, 24, 30, 23, 19, 25, 21, 16, 22];
        const doubled = pts.concat(pts);
        const d = `M${doubled.map((v, i) => `${(i / (doubled.length - 1)) * 200},${30 - v * 0.8}`).join(' L')}`;
        return `<div class="m m-sys" data-m="system">
          <div class="y-tiles">
            <div class="y-tile"><span class="n-label">CPU</span><b>23%</b><svg class="spark" viewBox="0 0 100 30" preserveAspectRatio="none"><g class="spark-run"><path class="area" d="${d} L200,30 L0,30 Z"/><path d="${d}"/></g></svg></div>
            <div class="y-tile"><span class="n-label">Memory</span><b>11.2 GB</b><span class="y-meter"><i style="--v:.7"></i></span></div>
            <div class="y-tile y-batt"><span class="n-label">Battery<em>12.4 W</em></span><b>86%</b><span class="y-left">5 h 20 min left</span></div>
          </div>
          <div class="y-procs">
            <div class="y-p"><span>Xcode</span><span class="y-meter"><i style="--v:.62"></i></span><em>18.4%</em></div>
            <div class="y-p"><span>Safari</span><span class="y-meter"><i style="--v:.24;--c:#b9a2ff"></i></span><em>6.1%</em></div>
            <div class="y-p"><span>Eave</span><span class="y-meter"><i style="--v:.03;--c:#5fe0b0"></i></span><em>0.4%</em></div>
          </div>
        </div>`;
      }
      case 'agents':
        return `<div class="m m-agents" data-m="agents">
          <div class="a-run">${icon('sparkle')}<div><b>Claude Code</b><small>Eave, refactoring the shelf</small></div><span class="a-chip a-chip--run" data-agent-time>Running 4:12</span><span class="a-line"><i></i></span></div>
          <div class="a-run">${icon('sparkle')}<div><b>Claude Code</b><small>site, wants to run a command</small></div><span class="a-chip a-chip--wait"><i></i>Needs you</span></div>
          <div class="a-run">${icon('sparkle')}<div><b>Claude Code</b><small>docs, finished</small></div><span class="a-chip a-chip--done">Done 2 min ago</span></div>
          <div class="a-usage"><span>Today on this Mac (opt-in)</span><b>182k tokens</b></div>
        </div>`;
      default: return '';
    }
  }

  /* ---------- Peeks ---------- */
  const PEEKS = {
    meeting: () => ({ icon: icon('calendar'), color: 'var(--amber)', label: 'In 1 min', text: 'Design review', ms: 4000 }),
    track: () => { const t = TRACKS[music.i]; return { icon: `<i class="act-art" style="--art:${t.art}"></i>`, color: t.tint, label: t.a, text: t.t, ms: 3500, wave: true }; },
    headphones: () => ({ icon: icon('headphones'), color: '#fff', label: 'Connected', text: 'Headphones', ms: 3000 }),
    task: () => ({ icon: icon('check'), color: 'var(--mint)', label: 'Done', text: 'Submit lab report', ms: 3500 }),
    online: () => ({ icon: icon('wifi'), color: 'var(--cyan)', label: 'Back online', text: '2 changes sent', ms: 3000 }),
    deadline: () => ({ icon: icon('hourglass'), color: 'var(--amber)', label: '15 min left', text: 'Lab 3 write-up', ms: 4000 }),
    power: () => ({ icon: icon('battery'), color: 'var(--mint)', label: '86%', text: '5 h 20 min left', ms: 3500 }),
    charging: () => ({ icon: icon('bolt'), color: 'var(--mint)', label: '64%', text: '1 h 10 min to full', ms: 3500 }),
    welcome: () => ({ icon: icon('sun'), color: '#ffd36b', label: 'Welcome back', text: 'Design review at 10:30', ms: 4000 }),
  };

  /* ---------- The island ---------- */
  const BOX_W = 640, BOX_H = 420, CX = BOX_W / 2;
  const HOUSING_W = 168, HOUSING_H = 32;
  const OPEN_W = 560;

  function islandPath(w, h, s, r) {
    const x0 = CX - w / 2, x1 = CX + w / 2;
    r = Math.max(0, Math.min(r, h - s, w / 2));
    s = Math.max(0, s);
    const f = (n) => n.toFixed(2);
    return `M${f(x0 - s)},0 Q${f(x0)},0 ${f(x0)},${f(s)} L${f(x0)},${f(h - r)} Q${f(x0)},${f(h)} ${f(x0 + r)},${f(h)} L${f(x1 - r)},${f(h)} Q${f(x1)},${f(h)} ${f(x1)},${f(h - r)} L${f(x1)},${f(s)} Q${f(x1)},0 ${f(x1 + s)},0 Z`;
  }

  const islands = [];

  class Island {
    constructor(el, { interactive = false, module = 'music', activity = 'timer', secondary = true } = {}) {
      this.el = el;
      this.name = el.dataset.island;
      this.interactive = interactive;
      this.mod = module;
      this.activity = activity; // 'timer' | null
      this.secondary = secondary;
      this.state = 'closed'; // closed | peek | open
      this.pinned = false;
      this.peek = null;
      this.g = {};
      for (const k of ['w', 'h', 's', 'r', 'p', 'e', 'dw', 'dh']) this.g[k] = { x: 0, v: 0, t: 0 };
      this.params = SPRINGS.open;
      this.running = false;
      this.build();
      this.layout(true);
      if (interactive) this.bind();
      timer.listeners.add(() => this.tick());
      music.listeners.add((why) => this.onMusic(why));
      this.tick();
      this.onMusic('init');
      islands.push(this);
    }

    build() {
      const id = `${this.name}-panel`;
      this.el.innerHTML = `
        <svg class="is-svg" viewBox="0 0 ${BOX_W} ${BOX_H}" aria-hidden="true"><path class="is-shadow"/><path class="is-shape"/><circle class="is-lens" cx="${CX}" cy="15" r="4.6"/><circle class="is-lens-glint" cx="${CX - 1.2}" cy="13.8" r="1.3"/></svg>
        <div class="is-clip">
          <div class="is-layer is-ears">
            <div class="ear ear-l"><i class="act-art" data-sec style="--art:${TRACKS[0].art}"></i><span class="act-ring"><svg viewBox="0 0 22 22"><circle class="rt" cx="11" cy="11" r="9"/><circle class="rf" cx="11" cy="11" r="9" data-ring/></svg><span class="rg">${icon('timer')}</span></span></div>
            <div class="ear ear-r"><span class="act-digits" data-timer>24:18</span></div>
          </div>
          <div class="is-layer is-peek"><div class="ear ear-l"><span class="pk-icon" data-pk-icon></span></div><div class="ear ear-r"><span class="pk-label" data-pk-label></span><span class="pk-text" data-pk-text></span><span class="wave wave--sm" data-pk-wave hidden>${'<i></i>'.repeat(4)}</span></div></div>
          <div class="is-panel" id="${id}" role="region" aria-label="Eave notch, open" inert>
            <div class="p-band"><span class="p-title"><i class="live"></i><span data-p-title></span></span>
              <span class="p-btns">
                ${this.interactive ? `<button type="button" class="p-btn" aria-label="Keep open" aria-pressed="false" data-pin>${icon('pin')}</button>` : `<span class="p-btn">${icon('pin')}</span>`}
                <span class="p-btn" aria-hidden="true">${icon('gear')}</span>
                ${this.interactive ? `<button type="button" class="p-btn" aria-label="Close the notch" data-collapse>${icon('collapse')}</button>` : `<span class="p-btn">${icon('collapse')}</span>`}
              </span></div>
            <div class="p-tabs" role="tablist" aria-label="Modules"><span class="p-cap" aria-hidden="true"></span>
              ${MODULES.map((m) => `<button type="button" class="p-tab" role="tab" aria-label="${m.label}" aria-selected="false" tabindex="-1" data-tab="${m.id}">${icon(m.icon)}</button>`).join('')}
            </div>
            <div class="p-view">${MODULES.map((m) => moduleHTML(m.id)).join('')}</div>
          </div>
        </div>
        ${this.interactive ? `<button type="button" class="is-hit" aria-label="Eave notch. Focus timer running." aria-expanded="false" aria-controls="${id}"></button>` : ''}`;
      const q = (s) => this.el.querySelector(s);
      this.shape = q('.is-shape');
      this.shadow = q('.is-shadow');
      this.clip = q('.is-clip');
      this.ears = $$('.is-ears .ear', this.el);
      this.peekLayer = q('.is-peek');
      this.peekEars = $$('.is-peek .ear', this.el);
      this.panel = q('.is-panel');
      this.view = q('.p-view');
      this.cap = q('.p-cap');
      this.title = q('[data-p-title]');
      this.hit = q('.is-hit');
      this.tabs = $$('.p-tab', this.el);
      this.mods = Object.fromEntries($$('.m', this.el).map((m) => [m.dataset.m, m]));
      // Each module's height comes from its laid-out content, so the shape always fits it.
      MODULES.forEach((m) => { const el = this.mods[m.id]; if (el) m.h = Math.max(m.h, el.offsetHeight, el.scrollHeight); });
      this.secEl = q('[data-sec]');
      if (!this.secondary) this.secEl.remove();
      this.setModule(this.mod, true);
    }

    earWidth(ears) { return Math.max(...ears.map((e) => e.offsetWidth)); }

    // Compute spring targets for the current state.
    layout(snap = false) {
      const g = this.g;
      if (this.state === 'open') {
        const m = MODULES[modIndex(this.mod)];
        g.w.t = OPEN_W; g.h.t = m.h + 86; g.s.t = 19; g.r.t = 24; g.p.t = 1;
      } else if (this.state === 'peek') {
        const ear = this.earWidth(this.peekEars);
        g.w.t = HOUSING_W + 2 * ear; g.h.t = HOUSING_H; g.s.t = 6; g.r.t = 12; g.p.t = 0;
      } else {
        const ear = this.activity ? this.earWidth(this.ears) : 0;
        g.w.t = HOUSING_W + 2 * ear; g.h.t = HOUSING_H; g.s.t = 6; g.r.t = 12; g.p.t = 0;
      }
      if (this.state === 'open') { g.dw.t = 0; g.dh.t = 0; }
      g.e.t = this.state === 'closed' && this.activity ? 1 : 0;
      if (snap || reduce) {
        for (const k in g) { g[k].x = g[k].t; g[k].v = 0; }
        this.render();
        return;
      }
      this.kick();
    }

    kick() {
      if (this.running) return;
      this.running = true;
      let last = performance.now();
      const frame = (now) => {
        const dt = Math.min(0.05, (now - last) / 1000);
        last = now;
        const steps = Math.max(1, Math.ceil(dt / (1 / 240)));
        const h = dt / steps;
        const g = this.g;
        let done = true;
        for (const k in g) {
          const p = k === 'dw' || k === 'dh' ? SPRINGS.proximity : k === 'e' ? SPRINGS.close : this.params;
          for (let i = 0; i < steps; i++) stepSpring(g[k], h, p);
          if (!settled(g[k])) done = false; else { g[k].x = g[k].t; g[k].v = 0; }
        }
        this.render();
        if (done) { this.running = false; return; }
        requestAnimationFrame(frame);
      };
      requestAnimationFrame(frame);
    }

    render() {
      const g = this.g;
      const w = Math.max(HOUSING_W, g.w.x + g.dw.x);
      const h = Math.max(HOUSING_H, g.h.x + g.dh.x);
      const p = clamp(g.p.x, 0, 1);
      const d = islandPath(w, h, g.s.x, g.r.x);
      this.shape.setAttribute('d', d);
      this.shadow.setAttribute('d', d);
      this.shadow.style.opacity = (p * 0.6).toFixed(3);
      const side = Math.max(0, (BOX_W - w) / 2);
      this.clip.style.clipPath = `inset(0px ${side.toFixed(1)}px ${Math.max(0, BOX_H - h).toFixed(1)}px ${side.toFixed(1)}px round 0px 0px ${g.r.x.toFixed(1)}px ${g.r.x.toFixed(1)}px)`;
      const earAlpha = clamp(g.e.x, 0, 1) * (1 - p);
      const sc = 1 - 0.45 * Math.max(p, 1 - clamp(g.e.x, 0, 1));
      for (const e of this.ears) {
        e.style.opacity = earAlpha.toFixed(3);
        e.style.transform = `scale(${sc.toFixed(3)})`;
      }
    }

    setHit() {
      if (!this.hit) return;
      const g = this.g;
      if (this.state === 'open') { this.hit.style.width = `${OPEN_W}px`; this.hit.style.height = `${HOUSING_H}px`; }
      else { this.hit.style.width = `${Math.max(HOUSING_W, g.w.t)}px`; this.hit.style.height = `${HOUSING_H}px`; }
    }

    setState(state, why = '') {
      if (state === this.state) { this.layout(); return; }
      const opening = state === 'open' || (state === 'peek' && this.state === 'closed');
      this.params = opening ? SPRINGS.open : SPRINGS.close;
      const was = this.state;
      this.state = state;
      this.el.classList.toggle('is-open', state === 'open');
      this.el.classList.toggle('is-peeking', state === 'peek');
      if (state === 'open') this.panel.removeAttribute('inert'); else this.panel.setAttribute('inert', '');
      if (this.hit) this.hit.setAttribute('aria-expanded', String(state === 'open'));
      this.el.closest('.screen')?.classList.toggle('has-open', state === 'open');
      if (was === 'peek' && state !== 'peek') { clearTimeout(this.peekTimer); this.peek = null; }
      this.layout();
      this.setHit();
      if (state === 'open') this.onOpenModule();
      this.el.dispatchEvent(new CustomEvent('island:state', { detail: { state, was, why } }));
    }

    open(why) { this.setState('open', why); }
    close(why) { this.pinned = false; this.syncPin(); this.setState('closed', why); }

    setModule(id, instant = false) {
      const prev = this.mod;
      const prevEl = this.mods[prev];
      const nextEl = this.mods[id];
      if (!nextEl) return;
      this.mod = id;
      const i = modIndex(id);
      this.tabs.forEach((t, k) => { const sel = k === i; t.setAttribute('aria-selected', String(sel)); t.tabIndex = sel ? 0 : -1; });
      this.cap.style.transform = `translateX(${i * 40}px)`;
      this.title.textContent = MODULES[i].label;
      this.view.style.height = `${MODULES[i].h}px`;
      if (instant || prev === id || !prevEl) {
        Object.values(this.mods).forEach((m) => m.classList.toggle('is-active', m === nextEl));
      } else {
        const dir = modIndex(id) > modIndex(prev) ? 1 : -1;
        const dur = reduce ? 120 : 300;
        const ease = 'cubic-bezier(.2,.8,.2,1)';
        const out = reduce ? [{ opacity: 1 }, { opacity: 0 }] : [{ opacity: 1, transform: 'none' }, { opacity: 0, transform: `translateX(${-dir * 40}px)` }];
        const inn = reduce ? [{ opacity: 0 }, { opacity: 1 }] : [{ opacity: 0, transform: `translateX(${dir * 40}px)` }, { opacity: 1, transform: 'none' }];
        prevEl.getAnimations().forEach((a) => a.cancel());
        nextEl.getAnimations().forEach((a) => a.cancel());
        const a = prevEl.animate(out, { duration: dur * 0.8, easing: ease, fill: 'forwards' });
        a.onfinish = () => { if (this.mod !== prev) { prevEl.classList.remove('is-active'); a.cancel(); } };
        nextEl.classList.add('is-active');
        nextEl.animate(inn, { duration: dur, easing: ease });
        // Re-run the module's own entrance details.
        nextEl.querySelectorAll('.f-bar i, .s-tile, .k-item').forEach((n) => { n.style.animation = 'none'; void n.offsetWidth; n.style.animation = ''; });
      }
      if (this.state === 'open') this.layout();
    }

    onOpenModule() {
      const el = this.mods[this.mod];
      el.querySelectorAll('.f-bar i, .s-tile, .k-item').forEach((n) => { n.style.animation = 'none'; void n.offsetWidth; n.style.animation = ''; });
    }

    showPeek(kind) {
      const make = PEEKS[kind];
      if (!make) return false;
      if (this.state === 'open') return false; // never over an open panel
      const pk = make();
      this.peek = kind;
      const [l, r] = this.peekEars;
      l.style.setProperty('--pk', pk.color);
      r.style.setProperty('--pk', pk.color);
      l.querySelector('[data-pk-icon]').innerHTML = pk.icon;
      r.querySelector('[data-pk-label]').textContent = pk.label;
      r.querySelector('[data-pk-text]').textContent = pk.text;
      const wave = r.querySelector('[data-pk-wave]');
      wave.hidden = !pk.wave;
      wave.style.setProperty('--tint', pk.color);
      // Restart the content reveal if a peek replaces a peek (coalescing).
      if (this.state === 'peek') { this.el.classList.remove('is-peeking'); void this.el.offsetWidth; this.el.classList.add('is-peeking'); }
      this.setState('peek', 'peek');
      this.layout();
      this.setHit();
      clearTimeout(this.peekTimer);
      this.peekTimer = setTimeout(() => { if (this.state === 'peek') this.setState('closed', 'peek-end'); }, pk.ms);
      return pk;
    }

    tick() {
      const left = timer.left;
      const frac = left / FOCUS_TOTAL;
      $$('[data-timer]', this.el).forEach((t) => { t.textContent = mmss(left); });
      const ring = this.el.querySelector('[data-ring]');
      if (ring) ring.style.strokeDashoffset = (56.55 * (1 - frac)).toFixed(2);
      const big = this.el.querySelector('[data-ring-big]');
      if (big) big.style.strokeDashoffset = (389.6 * (1 - frac)).toFixed(2);
      const at = this.el.querySelector('[data-agent-time]');
      if (at) { this.agentT = (this.agentT ?? 252) + 1; at.textContent = `Running ${mmss(this.agentT)}`; }
    }

    onMusic(why) {
      const tr = TRACKS[music.i];
      const m = this.mods.music;
      if (!m) return;
      const fill = m.querySelector('[data-mu-fill]');
      if (why === 'track' || why === 'init') {
        m.style.setProperty('--art', tr.art);
        m.style.setProperty('--tint', tr.tint);
        m.querySelector('[data-mu-title]').textContent = tr.t;
        m.querySelector('[data-mu-artist]').textContent = tr.a;
        m.querySelector('[data-mu-dur]').textContent = mmss(tr.dur);
        if (this.secEl) this.secEl.style.setProperty('--art', tr.art);
        fill.style.transition = 'none';
        if (why === 'track' && !reduce) {
          const cover = m.querySelector('.mu-cover');
          cover.classList.remove('flip'); void cover.offsetWidth; cover.classList.add('flip');
        }
      } else {
        fill.style.transition = 'transform 1s linear';
      }
      fill.style.transform = `scaleX(${(music.elapsed / tr.dur).toFixed(4)})`;
      m.querySelector('[data-mu-el]').textContent = mmss(music.elapsed);
      m.classList.toggle('is-paused', !music.playing);
      const play = m.querySelector('[data-mu="play"]');
      play.setAttribute('aria-label', music.playing ? 'Pause' : 'Play');
      play.innerHTML = icon(music.playing ? 'pause' : 'play');
    }

    syncPin() {
      const pin = this.el.querySelector('[data-pin]');
      if (pin) pin.setAttribute('aria-pressed', String(this.pinned));
    }

    bind() {
      const screen = this.el.closest('.screen');
      this.screen = screen;
      let hoverTimer = 0, leaveTimer = 0, inside = false, suppress = false;
      let rect = null;
      let s = 1;
      const scale = () => parseFloat(getComputedStyle(screen).getPropertyValue('--s')) || 1;
      const getRect = () => { if (!rect) { rect = this.el.getBoundingClientRect(); s = scale(); } return rect; };
      const invalidate = () => { rect = null; };
      addEventListener('scroll', invalidate, { passive: true });
      addEventListener('resize', invalidate);
      const local = (e) => { const r = getRect(); return { x: (e.clientX - r.left) / s, y: (e.clientY - r.top) / s }; };

      const insideShape = (pt) => {
        const g = this.g;
        const w = Math.max(HOUSING_W, g.w.t) + 8;
        const h = Math.max(HOUSING_H, g.h.t) + 6;
        return Math.abs(pt.x - CX) <= w / 2 && pt.y >= -4 && pt.y <= h;
      };

      screen.addEventListener('pointerenter', invalidate);
      screen.addEventListener('pointermove', (e) => {
        if (e.pointerType === 'touch') return;
        const pt = local(e);
        // Proximity: grow up to 16 wide and 8 tall as the pointer approaches.
        if (this.state !== 'open' && !reduce) {
          const g = this.g;
          const dx = Math.max(0, Math.abs(pt.x - CX) - g.w.t / 2);
          const dy = Math.max(0, pt.y - g.h.t);
          const f = clamp(1 - Math.hypot(dx, dy) / 110, 0, 1);
          const tw = 16 * f, th = 8 * f;
          if (Math.abs(g.dw.t - tw) > 0.3) { g.dw.t = tw; g.dh.t = th; this.kick(); }
        }
        const now = insideShape(pt);
        if (now === inside) return;
        inside = now;
        clearTimeout(hoverTimer); clearTimeout(leaveTimer);
        if (inside) {
          if (!suppress && this.state !== 'open') hoverTimer = setTimeout(() => { if (this.peek) { clearTimeout(this.peekTimer); } this.open('hover'); }, 140);
        } else {
          suppress = false;
          if (this.state === 'open' && !this.pinned) leaveTimer = setTimeout(() => this.close('leave'), 260);
        }
      });
      screen.addEventListener('pointerleave', () => {
        inside = false; suppress = false;
        clearTimeout(hoverTimer);
        const g = this.g; g.dw.t = 0; g.dh.t = 0; this.kick();
        if (this.state === 'open' && !this.pinned) leaveTimer = setTimeout(() => this.close('leave'), 260);
      });

      // Click / tap / keyboard on the notch itself.
      let down = null, swiped = false;
      this.hit.addEventListener('pointerdown', (e) => {
        if (this.state === 'open') return;
        down = { x: e.clientX, id: e.pointerId }; swiped = false;
        this.hit.setPointerCapture(e.pointerId);
      });
      this.hit.addEventListener('pointermove', (e) => {
        if (!down || e.pointerId !== down.id) return;
        const dx = e.clientX - down.x;
        if (!swiped && Math.abs(dx) > 28 * Math.max(s, 0.6)) {
          swiped = true;
          clearTimeout(hoverTimer);
          skipTrack(dx > 0 ? 1 : -1);
          this.showPeek('track');
          announce(`Skipped to ${TRACKS[music.i].t}`);
          if (!reduce) this.el.animate([{ transform: 'translateX(0)' }, { transform: `translateX(${dx > 0 ? 10 : -10}px)` }, { transform: 'translateX(0)' }], { duration: 380, easing: 'cubic-bezier(.3,1.4,.5,1)' });
        }
      });
      const endDown = () => { down = null; };
      this.hit.addEventListener('pointerup', endDown);
      this.hit.addEventListener('pointercancel', endDown);
      this.hit.addEventListener('click', (e) => {
        if (swiped) { swiped = false; e.preventDefault(); return; }
        clearTimeout(hoverTimer); clearTimeout(leaveTimer);
        if (this.state === 'open' && (this.pinned || e.detail === 0)) { this.close('click'); suppress = true; announce('Notch closed'); }
        else if (this.state === 'open') { this.pinned = true; this.syncPin(); announce('Notch kept open'); }
        else { this.pinned = true; this.syncPin(); this.open('click'); announce(`Notch open, ${MODULES[modIndex(this.mod)].label}`); }
      });

      this.el.addEventListener('click', (e) => {
        if (e.target === this.hit) return;
        // Any click inside a hover-opened panel pins it, like the app.
        if (this.state === 'open' && !this.pinned && !e.target.closest('[data-pin], [data-collapse]')) { this.pinned = true; this.syncPin(); }
        const tab = e.target.closest('[data-tab]');
        if (tab) { this.setModule(tab.dataset.tab); return; }
        if (e.target.closest('[data-pin]')) { this.pinned = !this.pinned; this.syncPin(); if (!this.pinned && !inside) this.close('unpin'); return; }
        if (e.target.closest('[data-collapse]')) { this.close('collapse'); suppress = true; this.hit.focus({ preventScroll: true }); return; }
        const mu = e.target.closest('[data-mu]');
        if (mu) {
          const k = mu.dataset.mu;
          if (k === 'play') { music.playing = !music.playing; notifyMusic('play'); }
          else if (k === 'next') skipTrack(1);
          else if (k === 'prev') skipTrack(-1);
          else { const on = mu.getAttribute('aria-pressed') !== 'true'; mu.setAttribute('aria-pressed', String(on)); mu.classList.toggle('is-on', on); }
        }
      });

      this.el.addEventListener('keydown', (e) => {
        if (e.key === 'Escape' && this.state === 'open') { this.close('esc'); this.hit.focus({ preventScroll: true }); e.stopPropagation(); }
        const tab = e.target.closest('[data-tab]');
        if (tab && (e.key === 'ArrowRight' || e.key === 'ArrowLeft')) {
          const i = (modIndex(this.mod) + (e.key === 'ArrowRight' ? 1 : -1) + MODULES.length) % MODULES.length;
          this.setModule(MODULES[i].id);
          this.tabs[i].focus();
          e.preventDefault();
        }
      });
    }
  }

  /* ---------- Fit each mock screen: a fixed design size scaled to the frame ---------- */
  const screens = $$('.screen');
  const mqNarrow = matchMedia('(max-width: 720px)');
  function fit(screen) {
    const scaler = $('.scaler', screen);
    if (!scaler) return;
    const W = screen.clientWidth;
    const dw = +(mqNarrow.matches ? screen.dataset.designWidthNarrow : screen.dataset.designWidth) || 1000;
    const s = W / dw;
    screen.style.setProperty('--s', s.toFixed(4));
    scaler.style.width = `${dw}px`;
    scaler.style.height = `${Math.ceil(screen.clientHeight / s)}px`;
  }
  const ro = new ResizeObserver((entries) => entries.forEach((en) => fit(en.target)));
  screens.forEach((sc) => { fit(sc); ro.observe(sc); });

  // The springs card: each dot travels the width of its track.
  const springTracks = $$('.art-springs i');
  const sizeTracks = () => springTracks.forEach((t) => t.style.setProperty('--travel', `${Math.max(0, t.clientWidth - 16)}px`));
  if (springTracks.length) { sizeTracks(); new ResizeObserver(sizeTracks).observe(springTracks[0]); }

  /* ---------- Live region ---------- */
  const live = $('[data-hero-live]');
  function announce(msg) { if (!live) return; live.textContent = ''; setTimeout(() => { live.textContent = msg; }, 30); }

  /* ---------- Hero island ---------- */
  const heroEl = $('[data-island="hero"]');
  const hero = heroEl && new Island(heroEl, { interactive: true, module: 'music', activity: null });
  if (hero) {
    // Intro: the island starts hidden in the housing, grows ears for the timer, then peeks.
    const growEars = () => { hero.activity = 'timer'; hero.layout(); hero.setHit(); };
    if (reduce) growEars(); else setTimeout(growEars, 700);

    const order = ['meeting', 'track', 'power', 'headphones', 'task', 'charging', 'online', 'deadline'];
    let k = 0, auto = !reduce, heroVisible = true, hovering = false;
    const autoBtn = $('[data-peek-auto]');
    const syncAuto = () => { autoBtn.setAttribute('aria-pressed', String(auto)); autoBtn.textContent = auto ? 'Auto peeks on' : 'Auto peeks off'; };
    syncAuto();
    autoBtn.addEventListener('click', () => { auto = !auto; syncAuto(); });
    heroEl.closest('.screen').addEventListener('pointerenter', () => { hovering = true; });
    heroEl.closest('.screen').addEventListener('pointerleave', () => { hovering = false; });
    new IntersectionObserver(([en]) => { heroVisible = en.isIntersecting; }, { threshold: 0.25 }).observe(heroEl.closest('.screen'));
    const cycle = () => {
      if (auto && heroVisible && !hovering && !document.hidden && hero.state === 'closed' && hero.activity) {
        const kind = order[k++ % order.length];
        if (kind === 'track') skipTrack(1);
        hero.showPeek(kind);
      }
    };
    setTimeout(() => { cycle(); setInterval(cycle, CONFIG.autoPeekEveryMs); }, reduce ? 1500 : 2600);

    $$('[data-peek]').forEach((b) => b.addEventListener('click', () => {
      const kind = b.dataset.peek;
      const go = () => {
        if (kind === 'track') skipTrack(1);
        const pk = hero.showPeek(kind);
        if (pk) announce(`Peek: ${pk.label}, ${pk.text}`);
      };
      if (hero.state === 'open') { hero.close('peek'); setTimeout(go, reduce ? 50 : 280); } else go();
    }));
  }

  /* ---------- Tour island: scroll picks the module ---------- */
  const tourEl = $('[data-island="tour"]');
  if (tourEl) {
    const tour = new Island(tourEl, { interactive: false, module: 'focus', activity: 'timer', secondary: false });
    const stage = $('.tour-stage');
    stage.inert = true;
    const steps = $$('.tour-step');
    const rail = $$('.tour-rail li');
    let current = null;
    const activate = (id) => {
      if (id === current) return;
      current = id;
      steps.forEach((s) => s.classList.toggle('is-active', s.dataset.step === id));
      rail.forEach((r) => r.classList.toggle('is-active', r.dataset.rail === id));
      if (id === 'closed') tour.close('scroll');
      else if (tour.state !== 'open') { tour.setModule(id, true); tour.open('scroll'); }
      else tour.setModule(id);
    };
    const io = new IntersectionObserver((entries) => {
      entries.forEach((en) => { if (en.isIntersecting) activate(en.target.dataset.step); });
    }, { rootMargin: matchMedia('(max-width: 900px)').matches ? '-52% 0px -36% 0px' : '-45% 0px -45% 0px' });
    steps.forEach((s) => io.observe(s));
    activate('closed');
  }

  /* ---------- Guided setup: a step list that plays through the twelve steps ---------- */
  const setupWin = $('[data-setup]');
  if (setupWin) {
    const items = $$('[data-setup-step]', setupWin);
    const total = items.length;
    const title = $('[data-setup-title]', setupWin);
    const text = $('[data-setup-text]', setupWin);
    const kicker = $('[data-setup-kicker]', setupWin);
    const count = $('[data-setup-count]', setupWin);
    const meter = $('[data-setup-meter]', setupWin);
    const chipIcon = $('[data-setup-icon]', setupWin);
    const chip = $('[data-setup-chip]', setupWin);
    const railEl = $('[data-setup-rail]', setupWin);
    const main = $('.sw-main', setupWin);
    const playBtn = $('[data-setup-play]');
    railEl.innerHTML = items.map(() => '<i></i>').join('');
    const segs = $$('i', railEl);
    let cur = -1, playing = !reduce, visible = false, held = false, timerId = 0;
    setupWin.classList.add('is-live');

    const syncPlay = () => {
      if (!playBtn) return;
      playBtn.setAttribute('aria-pressed', String(playing));
      playBtn.innerHTML = `${icon(playing ? 'pause' : 'play')}<span>${playing ? 'Pause the walkthrough' : 'Play the walkthrough'}</span>`;
    };
    const schedule = () => {
      clearTimeout(timerId);
      if (!playing || !visible || held || document.hidden) return;
      timerId = setTimeout(() => show(cur + 1), cur === total - 1 ? 4200 : 2600);
    };
    const show = (i, user = false) => {
      i = (i + total) % total;
      if (i === cur) return;
      const dir = i > cur ? 1 : -1;
      cur = i;
      const li = items[i];
      items.forEach((el, k) => {
        el.classList.toggle('is-current', k === i);
        el.classList.toggle('is-done', k < i);
        const b = $('button', el);
        if (k === i) b.setAttribute('aria-current', 'step'); else b.removeAttribute('aria-current');
      });
      segs.forEach((sg, k) => sg.classList.toggle('is-on', k <= i));
      const label = `Step ${i + 1} of ${total}`;
      kicker.textContent = label;
      count.textContent = label;
      meter.style.transform = `scaleX(${((i + 1) / total).toFixed(4)})`;
      title.textContent = $('.sw-name', li).textContent;
      text.textContent = $('p', li).textContent;
      chipIcon.innerHTML = icon(li.dataset.icon);
      chip.textContent = li.dataset.chip;
      setupWin.dataset.current = li.dataset.setupStep;
      if (!reduce) {
        main.getAnimations().forEach((a) => a.cancel());
        main.animate([
          { opacity: 0, transform: `translateX(${dir * 28}px)`, filter: 'blur(6px)' },
          { opacity: 1, transform: 'none', filter: 'none' },
        ], { duration: 420, easing: 'cubic-bezier(.2,.8,.2,1)' });
      }
      if (user) { playing = false; syncPlay(); }
      schedule();
    };
    items.forEach((li, k) => $('button', li).addEventListener('click', () => show(k, true)));
    playBtn?.addEventListener('click', () => { playing = !playing; syncPlay(); if (playing && cur === total - 1) show(0); else schedule(); });
    setupWin.addEventListener('pointerenter', (e) => { if (e.pointerType === 'mouse') { held = true; schedule(); } });
    setupWin.addEventListener('pointerleave', () => { held = false; schedule(); });
    setupWin.addEventListener('focusin', () => { held = true; schedule(); });
    setupWin.addEventListener('focusout', () => { held = false; schedule(); });
    document.addEventListener('visibilitychange', schedule);
    new IntersectionObserver(([en]) => { visible = en.isIntersecting; schedule(); }, { threshold: 0.4 }).observe(setupWin);
    mqReduce.addEventListener('change', () => { if (reduce) { playing = false; syncPlay(); schedule(); } });
    syncPlay();
    show(0);
  }

  /* ---------- Clock ---------- */
  const clocks = $$('[data-clock]');
  const updateClock = () => {
    const d = new Date();
    const txt = `${d.toLocaleDateString(undefined, { weekday: 'short' })} ${d.toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })}`;
    clocks.forEach((c) => { c.textContent = txt; });
  };
  updateClock();
  setInterval(updateClock, 20000);

  /* ---------- Text reveals: split headings into words that focus in ---------- */
  $$('.split').forEach((el) => {
    const words = el.textContent.trim().split(/\s+/);
    el.setAttribute('aria-label', el.textContent.trim());
    el.innerHTML = words.map((w, i) => `<span class="w" aria-hidden="true" style="--i:${i}">${w}</span>`).join(' ');
  });
  const heroTitle = $('.hero h1.split');
  requestAnimationFrame(() => setTimeout(() => heroTitle?.classList.add('in'), 120));

  const sda = CSS.supports('animation-timeline: view()') && !reduce;
  root.classList.add(sda ? 'sda' : 'io');
  $$('.section-head .lede, .tour-head .lede, .card, .privacy-demo, .setup-win, .setup-copy, .shot, .install-col, .faq-list, .download-hero .lede, .magnet-wrap').forEach((el) => el.classList.add('reveal'));
  $$('.card').forEach((c, i) => { c.style.transitionDelay = ''; c.style.setProperty('--d', i % 3); });
  $$('.art-activities .mini').forEach((m, i) => m.style.setProperty('--d', i));
  $$('.art-keys kbd').forEach((kbd, i) => kbd.style.setProperty('--k', i));

  const revealIO = new IntersectionObserver((entries) => {
    entries.forEach((en) => { if (en.isIntersecting) { en.target.classList.add('in'); revealIO.unobserve(en.target); } });
  }, { threshold: 0.15, rootMargin: '0px 0px -8% 0px' });
  $$('.split, .art-activities, .stats').filter((el) => el !== heroTitle).forEach((el) => revealIO.observe(el));
  if (!sda) $$('.reveal').forEach((el) => revealIO.observe(el));

  /* ---------- Counters ---------- */
  const counters = $$('[data-count]');
  const fmt = (n) => Math.round(n).toLocaleString('en-US');
  counters.forEach((el) => {
    const sr = document.createElement('span');
    sr.className = 'sr-only';
    sr.textContent = fmt(+el.dataset.count);
    el.after(sr);
    el.setAttribute('aria-hidden', 'true');
    if (!reduce) el.textContent = '0';
  });
  const countIO = new IntersectionObserver((entries) => {
    entries.forEach((en) => {
      if (!en.isIntersecting) return;
      countIO.unobserve(en.target);
      $$('[data-count]', en.target).forEach((el, i) => {
        const to = +el.dataset.count;
        if (reduce || to === 0) { el.textContent = fmt(to); return; }
        const dur = 1500 + i * 120;
        const t0 = performance.now();
        const step = (now) => {
          const t = clamp((now - t0) / dur, 0, 1);
          const e = t === 1 ? 1 : 1 - 2 ** (-10 * t);
          el.textContent = fmt(to * e);
          if (t < 1) requestAnimationFrame(step);
        };
        requestAnimationFrame(step);
      });
    });
  }, { threshold: 0.35 });
  const stats = $('.stats');
  if (stats) countIO.observe(stats);

  /* ---------- Pointer effects (fine pointers only, never under reduced motion) ---------- */
  const pointerFX = () => mqFine.matches && !reduce;

  // Cursor glow
  const glow = $('.cursor-glow');
  let gx = innerWidth / 2, gy = innerHeight / 3, tx = gx, ty = gy, glowRun = false;
  const glowFrame = () => {
    gx += (tx - gx) * 0.14; gy += (ty - gy) * 0.14;
    glow.style.transform = `translate3d(${gx.toFixed(1)}px, ${gy.toFixed(1)}px, 0)`;
    if (Math.abs(tx - gx) + Math.abs(ty - gy) > 0.5) requestAnimationFrame(glowFrame); else glowRun = false;
  };
  addEventListener('pointermove', (e) => {
    if (!pointerFX() || e.pointerType !== 'mouse') return;
    tx = e.clientX; ty = e.clientY;
    root.classList.add('has-glow');
    if (!glowRun) { glowRun = true; requestAnimationFrame(glowFrame); }
  }, { passive: true });

  // Light on the hero wallpaper follows the pointer
  const heroScreen = $('.screen--hero');
  const sGlow = $('.screen-glow');
  if (heroScreen && sGlow) {
    let r = null;
    heroScreen.addEventListener('pointerenter', () => { r = heroScreen.getBoundingClientRect(); if (pointerFX()) heroScreen.classList.add('is-pointer'); });
    heroScreen.addEventListener('pointerleave', () => heroScreen.classList.remove('is-pointer'));
    heroScreen.addEventListener('pointermove', (e) => {
      if (!pointerFX() || !r) return;
      sGlow.style.transform = `translate3d(${e.clientX - r.left}px, ${e.clientY - r.top}px, 0)`;
    }, { passive: true });
    addEventListener('scroll', () => { r = null; heroScreen.classList.remove('is-pointer'); }, { passive: true });
  }

  // Bento tilt + glow
  $$('[data-tilt]').forEach((card) => {
    let r = null, raf = 0, last = null;
    const apply = () => {
      raf = 0;
      if (!last || !r) return;
      const x = (last.clientX - r.left) / r.width, y = (last.clientY - r.top) / r.height;
      card.style.setProperty('--mx', `${(x * 100).toFixed(1)}%`);
      card.style.setProperty('--my', `${(y * 100).toFixed(1)}%`);
      card.style.setProperty('--rx', `${((0.5 - y) * 6).toFixed(2)}deg`);
      card.style.setProperty('--ry', `${((x - 0.5) * 7).toFixed(2)}deg`);
    };
    card.addEventListener('pointerenter', (e) => { if (!pointerFX() || e.pointerType !== 'mouse') return; r = card.getBoundingClientRect(); card.classList.add('is-tilting'); });
    card.addEventListener('pointermove', (e) => { if (!r) return; last = e; if (!raf) raf = requestAnimationFrame(apply); }, { passive: true });
    card.addEventListener('pointerleave', () => {
      r = null; last = null; card.classList.remove('is-tilting');
      card.style.setProperty('--rx', '0deg'); card.style.setProperty('--ry', '0deg');
    });
  });

  // Magnetic download button
  const magnet = $('[data-magnetic]');
  if (magnet) {
    const wrap = magnet.parentElement;
    let r = null, raf = 0, last = null;
    const inner = $('.bd-inner', magnet);
    const apply = () => {
      raf = 0;
      if (!last || !r) return;
      const cx = r.left + r.width / 2, cy = r.top + r.height / 2;
      const dx = last.clientX - cx, dy = last.clientY - cy;
      magnet.style.setProperty('--tx', `${clamp(dx * 0.28, -22, 22).toFixed(1)}px`);
      magnet.style.setProperty('--ty', `${clamp(dy * 0.36, -16, 16).toFixed(1)}px`);
      inner.style.setProperty('--ix', `${clamp(dx * 0.1, -8, 8).toFixed(1)}px`);
      inner.style.setProperty('--iy', `${clamp(dy * 0.12, -6, 6).toFixed(1)}px`);
    };
    wrap.addEventListener('pointerenter', (e) => { if (!pointerFX() || e.pointerType !== 'mouse') return; r = magnet.getBoundingClientRect(); magnet.classList.add('is-magnet'); });
    wrap.addEventListener('pointermove', (e) => { if (!r) return; last = e; if (!raf) raf = requestAnimationFrame(apply); }, { passive: true });
    wrap.addEventListener('pointerleave', () => {
      r = null; last = null; magnet.classList.remove('is-magnet');
      ['--tx', '--ty'].forEach((p) => magnet.style.setProperty(p, '0px'));
      ['--ix', '--iy'].forEach((p) => inner.style.setProperty(p, '0px'));
    });
  }

  /* ---------- Privacy demo ---------- */
  const privacy = $('.privacy');
  if (privacy) {
    const shareBtn = $('[data-share]');
    const shotBtn = $('[data-screenshot]');
    const status = $('[data-privacy-status]');
    const flash = $('.flash', privacy);
    const thumb = $('.shot-thumb', privacy);
    let touched = false, thumbTimer = 0;
    const setSharing = (on) => {
      privacy.classList.toggle('is-sharing', on);
      shareBtn.setAttribute('aria-pressed', String(on));
      $('span', shareBtn).textContent = on ? 'Stop screen share' : 'Start screen share';
      status.textContent = on
        ? 'Screen share detected. Privacy mode is on: titles, artwork and the clipboard are hidden.'
        : 'Privacy mode is off. Titles are visible.';
      if (on && !reduce) {
        privacy.classList.add('is-blurring');
        setTimeout(() => privacy.classList.remove('is-blurring'), 520);
      }
    };
    shareBtn.addEventListener('click', () => { touched = true; setSharing(!privacy.classList.contains('is-sharing')); });
    shotBtn.addEventListener('click', () => {
      touched = true;
      if (!reduce) { flash.classList.remove('go'); void flash.offsetWidth; flash.classList.add('go'); }
      thumb.classList.add('show');
      status.textContent = 'Screenshot taken. The notch is left out of it.';
      clearTimeout(thumbTimer);
      thumbTimer = setTimeout(() => thumb.classList.remove('show'), 3600);
    });
    if (!reduce) {
      const pio = new IntersectionObserver(([en]) => {
        if (!en.isIntersecting) return;
        pio.disconnect();
        setTimeout(() => { if (!touched) setSharing(true); }, 1400);
      }, { threshold: 0.6 });
      pio.observe($('.privacy-demo'));
    }
  }

  /* ---------- Screenshots: fade in when present, styled placeholder when missing ---------- */
  $$('.shot').forEach((fig) => {
    const img = $('img', fig);
    if (!img) return;
    const ok = () => fig.classList.add('is-loaded');
    const bad = () => fig.classList.add('is-missing');
    if (img.complete) { if (img.naturalWidth > 0) ok(); else if (img.currentSrc || img.src) img.decode().then(ok, bad); }
    img.addEventListener('load', ok);
    img.addEventListener('error', bad);
  });

  /* ---------- Copy buttons ---------- */
  $$('.copy').forEach((btn) => btn.addEventListener('click', async () => {
    const text = btn.dataset.copy ?? btn.parentElement.querySelector('code').textContent;
    const label = $('span', btn);
    try { await navigator.clipboard.writeText(text.trim()); label.textContent = 'Copied'; }
    catch { label.textContent = 'Select and copy'; }
    setTimeout(() => { label.textContent = 'Copy'; }, 1800);
  }));

  /* ---------- Nav state ---------- */
  const nav = $('#nav');
  const onScroll = () => nav.classList.toggle('is-scrolled', scrollY > 8);
  addEventListener('scroll', onScroll, { passive: true });
  onScroll();

  /* ---------- Live reduced-motion changes ---------- */
  mqReduce.addEventListener('change', (e) => {
    reduce = e.matches;
    root.classList.toggle('rm', reduce);
    islands.forEach((i) => i.layout(true));
  });
})();
