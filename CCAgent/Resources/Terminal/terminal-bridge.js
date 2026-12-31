// The terminal's screen inside the app (TerminalPane.vue's xterm part): the app holds the line to
// the server and sends what arrives here with cc.write; what is typed goes back as "input", the
// size as "size". Nothing here talks to the network.
(function () {
  'use strict';
  const post = (m) => { try { window.webkit.messageHandlers.term.postMessage(m); } catch (e) {} };
  const host = document.getElementById('t');
  const OWN = { theme: { background: '#121212', foreground: '#ececec' }, fontSize: 13 };
  const term = new Terminal({ cursorBlink: true, fontSize: 13, fontFamily: 'Menlo, monospace', scrollback: 5000, theme: OWN.theme, allowProposedApi: false });
  const fit = new FitAddon.FitAddon();
  term.loadAddon(fit);
  term.open(host);
  // xterm draws no cursor until the terminal has had the keyboard once, and iOS gives it the
  // keyboard only on a tap: shown from the start, as an outline until then (as unfocused).
  try { term._core.coreService.isCursorInitialized = true; } catch (e) {}
  let claude = false;

  // Drawn on the GPU where the device allows it, as TerminalPane.vue does: a lost context is
  // retried after 2 s, at most three times in a row unless the last one lasted 10 s.
  let webgl = null, attempts = 0, since = 0, retry = 0;
  function loadWebgl() {
    if (webgl || attempts >= 3 || typeof WebglAddon === 'undefined') return;
    attempts++;
    try {
      const addon = new WebglAddon.WebglAddon();
      webgl = addon;
      addon.onContextLoss(() => {
        if (webgl !== addon) return;
        webgl = null;
        if (Date.now() - since >= 10000) attempts = 0;
        try { addon.dispose(); } catch (e) {}
        if (!retry) retry = setTimeout(() => { retry = 0; if (!document.hidden) loadWebgl(); }, 2000);
      });
      term.loadAddon(addon);
      since = Date.now();
    } catch (e) {
      const a = webgl; webgl = null; try { a && a.dispose(); } catch (x) {}
      if (attempts < 3 && !retry) retry = setTimeout(() => { retry = 0; loadWebgl(); }, 2000);
    }
  }
  loadWebgl();
  document.addEventListener('visibilitychange', () => { if (!document.hidden) { loadWebgl(); term.refresh(0, term.rows - 1); } });

  // The view follows every change of size at once; the size is told once it settles.
  let resizeTimer = 0;
  function resize() {
    if (!host.clientWidth || !host.clientHeight) return;
    try { fit.fit(); } catch (e) {}
    term.refresh(0, term.rows - 1);
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(() => post({ type: 'size', cols: term.cols, rows: term.rows }), 150);
  }
  new ResizeObserver(resize).observe(host);

  term.onData((data) => post({ type: 'input', data }));
  // Shift+Enter is a new line in Claude Code (TerminalPane.vue): sent as Esc+Enter, in Claude's own terminal only.
  term.attachCustomKeyEventHandler((e) => {
    if (!claude || e.key !== 'Enter' || !e.shiftKey || e.ctrlKey || e.altKey || e.metaKey || e.isComposing) return true;
    if (e.type === 'keydown') post({ type: 'input', data: '\x1b\r' });
    return false;
  });

  // Whether the keyboard has the terminal: the app's keyboard button reads it.
  const field = () => host.querySelector('.xterm-helper-textarea');
  document.addEventListener('focusin', () => post({ type: 'focus', on: document.activeElement === field() }));
  document.addEventListener('focusout', () => setTimeout(() => post({ type: 'focus', on: document.activeElement === field() }), 0));

  // Touch scrolling, as js/terminalTouch.js: a vertical drag scrolls the lines (or is sent as the
  // wheel to a program that reads the mouse); a sideways one is left alone; a tap still focuses.
  (function bindTouch() {
    const TAP_SLOP = 8;
    let gesture = null, frame = 0, suppressClickUntil = 0;
    function cancel() { if (gesture && gesture.phase === 'pan') suppressClickUntil = Date.now() + 500; gesture = null; if (frame) cancelAnimationFrame(frame); frame = 0; }
    function scroll() {
      frame = 0; const g = gesture; if (!g) return;
      if (term.buffer.active.type === 'normal' && term.modes.mouseTrackingMode === 'none') {
        const lines = Math.trunc(g.pixels / g.cellHeight); g.pixels -= lines * g.cellHeight; if (lines) term.scrollLines(lines);
      } else if (g.pixels) {
        const r = g.rect;
        g.target.dispatchEvent(new WheelEvent('wheel', { bubbles: true, cancelable: true, deltaMode: 0, deltaY: g.pixels, clientX: Math.max(r.left + 1, Math.min(r.right - 1, g.lastX)), clientY: Math.max(r.top + 1, Math.min(r.bottom - 1, g.lastY)) }));
        g.pixels = 0;
      }
      if (g.ended) gesture = null;
    }
    function schedule() { if (!frame) frame = requestAnimationFrame(scroll); }
    function start(ev) {
      cancel(); if (ev.touches.length !== 1) return; const t = ev.touches[0]; if (t.clientX < 24) return;
      const target = host.querySelector('.xterm-screen'), rect = target && target.getBoundingClientRect(), cellHeight = rect && rect.height / term.rows;
      if (!(cellHeight > 0)) return;
      gesture = { phase: 'pending', id: t.identifier, x: t.clientX, y: t.clientY, lastX: t.clientX, lastY: t.clientY, target, rect, cellHeight, pixels: 0 };
    }
    function move(ev) {
      const g = gesture; if (!g) return; if (ev.touches.length !== 1) { cancel(); return; }
      const t = Array.from(ev.touches).find((x) => x.identifier === g.id); if (!t) { cancel(); return; }
      const dx = t.clientX - g.x, dy = t.clientY - g.y;
      if (g.phase === 'pending') { if (Math.max(Math.abs(dx), Math.abs(dy)) < TAP_SLOP) return; g.phase = Math.abs(dx) > Math.abs(dy) ? 'horizontal' : 'pan'; }
      if (g.phase === 'horizontal') return;
      ev.preventDefault(); ev.stopPropagation(); g.pixels += g.lastY - t.clientY; g.lastX = t.clientX; g.lastY = t.clientY; schedule();
    }
    function end(ev) { const g = gesture; if (!g) return; if (ev.touches.length || g.phase !== 'pan') { cancel(); return; } suppressClickUntil = Date.now() + 500; g.ended = true; if (frame) return; gesture = null; }
    function click(ev) { if (Date.now() < suppressClickUntil) { ev.preventDefault(); ev.stopPropagation(); } }
    const o = { capture: true, passive: false };
    host.addEventListener('touchstart', start, o); host.addEventListener('touchmove', move, o); host.addEventListener('touchend', end, o);
    host.addEventListener('touchcancel', cancel, o); host.addEventListener('pointercancel', cancel, o); host.addEventListener('click', click, o);
  })();

  // A picture or file pasted goes to the terminal as its path, where this terminal takes files.
  // Text copied from an office document also carries a picture of itself: there the text is meant.
  let takesFiles = false;
  host.addEventListener('paste', (e) => {
    // xterm sends the words itself. Left to it, the page puts them in its hidden field too, and
    // with an input method on (⌘V with Zhuyin) xterm sends what that field gained: twice in all.
    e.preventDefault();
    const data = e.clipboardData, list = Array.from((data && data.files) || []);
    if (!takesFiles || !list.length) return;
    const types = Array.from(data.types || []);
    if (types.includes('text/plain') && (types.includes('text/html') || types.includes('text/rtf'))) return;
    e.stopPropagation();
    Promise.all(list.map((f) => new Promise((done) => {
      const rd = new FileReader();
      rd.onload = () => done({ name: f.name, data: String(rd.result).replace(/^[^,]*,/, '') });
      rd.onerror = () => done(null);
      rd.readAsDataURL(f);
    }))).then((files) => post({ type: 'files', files: files.filter(Boolean) }));
  }, true);

  // What the app calls.
  window.cc = {
    write(data) { term.write(typeof data === 'string' ? data.replace(/\u23FA(?!\uFE0E)/g, '\u23FA\uFE0E') : data); },
    reset() { term.reset(); },
    // Enter goes after the paste through the same way out, so it cannot arrive first.
    paste(text, enter) { term.paste(text); if (enter) post({ type: 'input', data: '\r' }); },
    // Words pasted by a key or the edit menu (TerminalScreen.takeWords), where the keyboard is.
    pasteWords(text) { if (document.activeElement === field()) term.paste(text); },
    // The bytes term.paste would send for this text (line breaks as Enter, bracketed when the
    // program asked for that), handed back so the app sends them on the line it checked.
    pasteData(text) {
      // As a paste would: the view goes to the bottom, a selection goes.
      term.scrollToBottom(); term.clearSelection();
      const d = String(text).replace(/\r?\n/g, '\r');
      return term.modes && term.modes.bracketedPasteMode ? '\x1b[200~' + d + '\x1b[201~' : d;
    },
    focus() { term.focus(); },
    blur() { const f = field(); if (f) f.blur(); },
    refresh() { term.refresh(0, term.rows - 1); },
    claude(on) { claude = !!on; },
    files(on) { takesFiles = !!on; },
    // The computer's own colours and size (js/terminalTheme.js), or CC Agent's (null).
    theme(t) {
      const use = t && t.theme ? t : OWN;
      term.options.theme = Object.assign({}, use.theme);
      term.options.fontSize = use.fontSize || OWN.fontSize;
      document.documentElement.style.setProperty('--terminal-bg', use.theme.background || '#121212');
      resize();
      return use.theme.background || '#121212';
    },
    size() { return { cols: term.cols, rows: term.rows }; },
  };
  resize();
  post({ type: 'ready', cols: term.cols, rows: term.rows });
  // A GPU canvas drawn before the view had its real size can stay blank until something moves.
  [300, 1000].forEach((ms) => setTimeout(() => { try { fit.fit(); } catch (e) {} term.refresh(0, term.rows - 1); }, ms));
})();
