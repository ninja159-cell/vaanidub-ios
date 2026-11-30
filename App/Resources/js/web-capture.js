// Live dub + fullscreen assistant orb for any website (main frame + iframes):
// 1. Detects subtitles from HTML5 <video>.textTracks, intercepted .vtt/.srt files, AND custom DOM
//    caption overlays (Video.js, JWPlayer, Plyr, Shaka, Artplayer, etc.) and posts live cues to the app.
// 2. Broadcasts start/stop/gain/rate/panel state across cross-origin iframes via postMessage.
// 3. Provides a draggable, auto-hiding floating assistant orb + slide-out control panel in fullscreen.
// 4. Preserves Web Audio 16 kHz PCM capture on Android when a video has no captions.
(function () {
  if (window.__vdCap) return;

  var isAndroid = !!window.VDAndroid;
  var post = function (m) {
    try { window.webkit.messageHandlers.vdweb.postMessage(m); } catch (e) {}
  };

  var ctx = null, on = false, gainValue = 1, userSpeed = 1, engineRate = 1, current = null;
  var showCaptions = true;
  var panelState = { on: false, lang: 'hi', captions: true, speed: 1, status: '', line: '' };
  var attached = new WeakMap();
  var audioFailed = new WeakSet();
  var captionsActive = false;

  // Store intercepted .vtt / .srt cue lists so even custom JS players have exact cue timestamps.
  var parsedTracks = []; // [{ url, lang, cues: [{start, end, text}] }]
  var seenSubUrls = {};
  var emittedCues = {};  // dedupe key -> timestamp

  function broadcastFrames(cmd) {
    for (var i = 0; i < window.frames.length; i++) {
      try { window.frames[i].postMessage({ __vdCapCmd: cmd }, '*'); } catch (e) {}
    }
  }

  function stripTags(raw) {
    return String(raw || '')
      .replace(/\\N|\\n/g, ' ')
      .replace(/\{[^}]*\}/g, '')
      .replace(/<[^>]+>/g, ' ')
      .replace(/&nbsp;/gi, ' ')
      .replace(/&amp;/gi, '&')
      .replace(/&lt;/gi, '<')
      .replace(/&gt;/gi, '>')
      .replace(/&quot;/gi, '"')
      .replace(/&#39;/gi, "'")
      .replace(/\s+/g, ' ')
      .trim();
  }

  function parseTime(s) {
    var t = String(s || '').trim().replace(',', '.');
    var p = t.split(':');
    if (p.length === 3) return (+p[0]) * 3600 + (+p[1]) * 60 + (+p[2]);
    if (p.length === 2) return (+p[0]) * 60 + (+p[1]);
    return NaN;
  }

  function parseVttOrSrt(text, url, langHint) {
    if (!text || text.length < 10) return;
    var lines = String(text).replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
    var cues = [];
    var lang = langHint || '';
    for (var i = 0; i < Math.min(lines.length, 8); i++) {
      var lm = lines[i].match(/^Language:\s*([a-zA-Z-]+)/i);
      if (lm) lang = lm[1];
    }
    var idx = 0;
    while (idx < lines.length) {
      var l = lines[idx].trim();
      if (l.indexOf('-->') > 0) {
        var parts = l.split('-->');
        var st = parseTime(parts[0]);
        var en = parseTime((parts[1] || '').trim().split(/\s+/)[0]);
        idx++;
        var body = [];
        while (idx < lines.length && lines[idx].trim() !== '') {
          body.push(lines[idx]);
          idx++;
        }
        var clean = stripTags(body.join(' '));
        if (clean && isFinite(st) && isFinite(en) && en > st) {
          cues.push({ start: st, end: en, text: clean });
        }
        continue;
      }
      idx++;
    }
    if (cues.length) {
      parsedTracks.unshift({ url: url || '', lang: lang, cues: cues });
      if (parsedTracks.length > 6) parsedTracks.pop();
      if (!captionsActive) {
        captionsActive = true;
        post({ type: 'capmode', on: true, lang: lang });
      }
    }
  }

  function looksLikeSubUrl(u) {
    return /\.(vtt|srt|webvtt)(\?|#|$)/i.test(u || '') || /[?&](format|fmt)=(vtt|srv3|srt)/i.test(u || '');
  }

  // Intercept .vtt / .srt network responses so custom players (Shaka, hls.js, JWPlayer, etc.) work seamlessly.
  try {
    var origFetch = window.fetch;
    if (origFetch) {
      window.fetch = function () {
        var a0 = arguments[0];
        var reqUrl = typeof a0 === 'string' ? a0 : (a0 && a0.url) || '';
        var p = origFetch.apply(this, arguments);
        if (looksLikeSubUrl(reqUrl) && !seenSubUrls[reqUrl]) {
          seenSubUrls[reqUrl] = 1;
          p.then(function (r) {
            try { return r.clone().text(); } catch (e) { return ''; }
          }).then(function (txt) {
            if (txt && (txt.indexOf('-->') > 0)) parseVttOrSrt(txt, reqUrl, '');
          }).catch(function () {});
        }
        return p;
      };
    }
  } catch (e) {}

  try {
    var origOpen = XMLHttpRequest.prototype.open;
    var origSend = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function (m, u) {
      this.__vdSubUrl = typeof u === 'string' ? u : String(u || '');
      return origOpen.apply(this, arguments);
    };
    XMLHttpRequest.prototype.send = function () {
      var xhr = this;
      var u = xhr.__vdSubUrl || '';
      if (looksLikeSubUrl(u) && !seenSubUrls[u]) {
        seenSubUrls[u] = 1;
        xhr.addEventListener('load', function () {
          try {
            var txt = typeof xhr.responseText === 'string' ? xhr.responseText : '';
            if (txt && txt.indexOf('-->') > 0) parseVttOrSrt(txt, u, '');
          } catch (e) {}
        });
      }
      return origSend.apply(this, arguments);
    };
  } catch (e) {}

  function emitCue(start, end, rawText, lang) {
    var text = stripTags(rawText);
    if (!text) return false;
    var s = isFinite(start) ? Math.max(0, start) : (current ? current.currentTime || 0 : 0);
    var e = isFinite(end) && end > s ? end : (s + Math.max(2.2, text.length / 13));
    var key = Math.round(s * 4) + '|' + text;
    if (emittedCues[key]) return false;
    emittedCues[key] = Date.now();
    if (!captionsActive) {
      captionsActive = true;
      post({ type: 'capmode', on: true, lang: lang || '' });
    }
    post({ type: 'cue', start: s, end: e, text: text, lang: lang || '' });
    return true;
  }

  // Also fetch <track src="...vtt"> elements directly when accessible
  var checkedTrackEls = new WeakSet();
  function inspectTrackElements(v) {
    var els = v.querySelectorAll ? v.querySelectorAll('track') : [];
    for (var i = 0; i < els.length; i++) {
      var tr = els[i];
      if (checkedTrackEls.has(tr)) continue;
      checkedTrackEls.add(tr);
      var kind = (tr.kind || 'subtitles').toLowerCase();
      if (kind !== 'subtitles' && kind !== 'captions' && kind !== '') continue;
      var src = tr.src || tr.getAttribute('src');
      var srclang = tr.srclang || tr.getAttribute('srclang') || tr.label || '';
      if (src && !seenSubUrls[src]) {
        seenSubUrls[src] = 1;
        try {
          fetch(src, { credentials: 'include' })
            .then(function (r) { return r.ok ? r.text() : ''; })
            .then(function (txt) { if (txt && txt.indexOf('-->') > 0) parseVttOrSrt(txt, src, srclang); })
            .catch(function () {});
        } catch (e) {}
      }
    }
  }

  // Layer 1: HTML5 v.textTracks (both cuechange listener AND activeCues/cues polling for WebKit HLS)
  var hookedTracks = new WeakSet();
  var selectedTrackKey = '';
  var lastTracksJson = '';

  function collectTrackList(v) {
    var out = [];
    var tt = v && v.textTracks;
    if (tt && tt.length) {
      for (var i = 0; i < tt.length; i++) {
        var t = tt[i];
        var k = String(t.kind || '').toLowerCase();
        if (k === 'chapters' || k === 'metadata') continue;
        var label = t.label || t.language || ('Track ' + (i + 1));
        out.push({ id: 'tt:' + i, title: label, lang: t.language || '' });
      }
    }
    for (var j = 0; j < parsedTracks.length; j++) {
      var pt = parsedTracks[j];
      out.push({ id: 'net:' + j, title: (pt.lang || 'Web') + ' (VTT/SRT)', lang: pt.lang || '' });
    }
    return out;
  }

  function pickBestTextTrack(tt) {
    if (!tt || !tt.length) return null;
    if (selectedTrackKey && selectedTrackKey.indexOf('tt:') === 0) {
      var idx = parseInt(selectedTrackKey.slice(3), 10);
      if (isFinite(idx) && idx >= 0 && idx < tt.length) return tt[idx];
    }
    var best = null, bestScore = -1;
    var targetCode = (panelState.lang || 'hi').toLowerCase();
    for (var i = 0; i < tt.length; i++) {
      var t = tt[i];
      var k = String(t.kind || '').toLowerCase();
      if (k === 'chapters' || k === 'metadata') continue;
      var sc = 10;
      if (k === 'subtitles' || k === 'captions') sc += 30;
      if (t.mode === 'showing') sc += 50;
      else if (t.mode === 'hidden') sc += 25;
      if (t.cues && t.cues.length > 0) sc += 40;
      var l = String(t.language || t.label || '').toLowerCase();
      if (l.indexOf(targetCode) === 0) sc += 35;
      else if (l.indexOf('en') === 0 || l.indexOf('english') >= 0) sc += 20;
      if (sc > bestScore) { bestScore = sc; best = t; }
    }
    return best;
  }

  function watchCaptions(v) {
    inspectTrackElements(v);
    var tlist = collectTrackList(v);
    var tJson = JSON.stringify(tlist);
    if (tJson !== lastTracksJson) {
      lastTracksJson = tJson;
      post({ type: 'tracks', tracks: tlist });
    }
    var tt = v.textTracks;
    var track = pickBestTextTrack(tt);
    if (track) {
      // Enable disabled subtitle track so WebKit actually loads its .vtt / HLS subtitle fragments!
      if (track.mode === 'disabled') {
        try { track.mode = showCaptions ? 'showing' : 'hidden'; } catch (e) {}
      }
      var lang = track.language || track.label || '';
      if (!hookedTracks.has(track)) {
        hookedTracks.add(track);
        captionsActive = true;
        post({ type: 'capmode', on: true, lang: lang });
        track.addEventListener('cuechange', function () {
          if (!on) return;
          readActiveFromTrack(track, lang);
        });
      }
      if (on) {
        readActiveFromTrack(track, lang);
        // Pre-feed upcoming cues up to 40s ahead so DubEngine translates & pre-synthesizes before line.start!
        if (track.cues && track.cues.length) {
          var now = v.currentTime || 0;
          var batch = 0;
          for (var ci = 0; ci < track.cues.length && batch < 12; ci++) {
            var c = track.cues[ci];
            if (c.startTime >= now - 0.3 && c.startTime <= now + 40.0 && c.endTime > now) {
              if (emitCue(c.startTime, c.endTime, c.text, lang)) batch++;
            }
          }
        }
      }
    }

    // Layer 2: Check intercepted .vtt / .srt cue lists (40s lookahead)
    if (on && parsedTracks.length) {
      var tNow = v.currentTime || 0;
      var netIdx = 0;
      if (selectedTrackKey && selectedTrackKey.indexOf('net:') === 0) {
        var parsedIdx = parseInt(selectedTrackKey.slice(4), 10);
        if (isFinite(parsedIdx) && parsedIdx >= 0 && parsedIdx < parsedTracks.length) netIdx = parsedIdx;
      }
      var pt = parsedTracks[netIdx];
      var pBatch = 0;
      for (var k = 0; k < pt.cues.length && pBatch < 12; k++) {
        var cue = pt.cues[k];
        if (cue.start <= tNow + 40.0 && cue.end > tNow + 0.15) {
          if (emitCue(cue.start, cue.end, cue.text, pt.lang)) pBatch++;
        }
      }
    }

    // Layer 3: Custom DOM subtitle overlay fallback (Video.js, JWPlayer, Plyr, Shaka, Artplayer, etc.)
    if (on) pollDomCaptions(v);
  }

  function readActiveFromTrack(track, lang) {
    var ac = track.activeCues;
    if (!ac || !ac.length) return;
    var parts = [];
    var minStart = Infinity, maxEnd = 0;
    for (var i = 0; i < ac.length; i++) {
      var txt = stripTags(ac[i].text || '');
      if (txt) parts.push(txt);
      if (isFinite(ac[i].startTime) && ac[i].startTime < minStart) minStart = ac[i].startTime;
      if (isFinite(ac[i].endTime) && ac[i].endTime > maxEnd) maxEnd = ac[i].endTime;
    }
    var joined = parts.join(' ').trim();
    if (joined) emitCue(minStart, maxEnd, joined, lang);
  }

  var domSelectors = [
    '.vjs-text-track-display',
    '.jw-captions',
    '.jw-text-track-container',
    '.plyr__captions',
    '.shaka-text-container',
    '.mejs__captions-text',
    '.art-subtitle',
    '.dplayer-subtitle',
    '.fp-captions',
    '[class*="subtitle-text" i]',
    '[class*="caption-text" i]',
    '[class*="captions-display" i]',
    '[data-testid*="caption" i]',
    '[data-testid*="subtitle" i]'
  ].join(',');

  var lastDomText = '';
  function pollDomCaptions(v) {
    if (v.paused || v.ended) return;
    var nodes = document.querySelectorAll(domSelectors);
    if (!nodes.length) return;
    var vr = v.getBoundingClientRect();
    if (vr.width * vr.height < 400) return;
    for (var i = 0; i < nodes.length; i++) {
      var el = nodes[i];
      if (el.id === 'vd-fs-caption' || (panel && panel.contains(el))) continue;
      var st = window.getComputedStyle(el);
      if (st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity) === 0) continue;
      var txt = stripTags(el.innerText || el.textContent || '');
      if (!txt || txt.length > 260) continue;
      if (txt !== lastDomText) {
        lastDomText = txt;
        var now = v.currentTime || 0;
        emitCue(now, now + Math.max(2.4, txt.length / 13), txt, '');
      }
      return;
    }
  }

  // Web Audio PCM path (used on Android only when no captions exist; skipped on iOS so AudioContext
  // never suspends or silences cross-origin WKWebView <video> playback).
  function b64(int16) {
    var bytes = new Uint8Array(int16.buffer), s = '';
    for (var i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    return btoa(s);
  }
  function unmute(v) {
    if (v.muted) v.muted = false;
    if (v.volume === 0) v.volume = 1;
  }
  function attachAudioIfNeeded(v) {
    current = v;
    if (!isAndroid || captionsActive) return;
    if (attached.has(v) || audioFailed.has(v)) return;
    try {
      ctx = ctx || new (window.AudioContext || window.webkitAudioContext)();
      if (ctx.state === 'suspended') ctx.resume();
      unmute(v);
      var src = ctx.createMediaElementSource(v);
      var gain = ctx.createGain();
      gain.gain.value = gainValue;
      src.connect(gain); gain.connect(ctx.destination);
      var proc = ctx.createScriptProcessor(4096, 1, 1);
      var mute = ctx.createGain(); mute.gain.value = 0;
      src.connect(proc); proc.connect(mute); mute.connect(ctx.destination);
      var ratio = ctx.sampleRate / 16000, carry = 0;
      proc.onaudioprocess = function (e) {
        if (!on || captionsActive || v !== current || v.paused) return;
        var x = e.inputBuffer.getChannelData(0);
        var n = Math.floor((x.length - carry) / ratio);
        var out = new Int16Array(n);
        for (var i = 0; i < n; i++) {
          var p = carry + i * ratio, a = Math.floor(p);
          out[i] = Math.max(-32768, Math.min(32767, Math.round(x[a] * 32767)));
        }
        carry = Math.max(0, (carry + n * ratio) - x.length);
        post({ type: 'pcm', t: v.currentTime, data: b64(out) });
      };
      attached.set(v, { gain: gain });
      post({ type: 'attached', duration: v.duration || 0 });
    } catch (e) {
      audioFailed.add(v);
    }
  }

  function applyEffectiveRate(v) {
    if (!v) return;
    var target = Math.max(0.25, Math.min(3.0, userSpeed * engineRate));
    if (Math.abs((v.playbackRate || 1) - target) > 0.01) {
      try { v.playbackRate = target; } catch (e) {}
    }
  }

  var capTickCount = 0;
  var lastWebRectKey = '';
  setInterval(function () {
    var v = (window.__vdMain && window.__vdMain());
    if (!v || v.paused || v.readyState <= 1) {
      var vids = Array.prototype.slice.call(document.querySelectorAll('video'));
      var playing = vids.filter(function (x) { return !x.paused && !x.ended && x.readyState > 1; });
      if (v && playing.indexOf(v) >= 0) {
        // keep v
      } else if (playing.length) {
        v = playing[0];
      }
    }
    if (v) {
      current = v;
      // Always inspect captions even before dub starts so the app immediately knows captions exist!
      watchCaptions(v);
      if (on) {
        attachAudioIfNeeded(v);
        if (gainValue < 0.99) localSetGain(gainValue);
      }
      applyEffectiveRate(v);
    }
    var c = current;
    if (c && (on || !c.paused)) {
      capTickCount++;
      var curT = c.currentTime || 0;
      if (typeof c.__vdLastT === 'number' && Math.abs(curT - c.__vdLastT) > 2.0) {
        emittedCues = {};
      }
      c.__vdLastT = curT;
      var vr = null;
      var ovRects = null;
      if (capTickCount % 4 === 1) {
        try {
          var isTop = (window === window.top);
          var r = c.getBoundingClientRect();
          if (isTop && r && r.width > 40 && r.height > 40) {
            var rk = Math.round(r.left) + ',' + Math.round(r.top) + ',' + Math.round(r.width) + ',' + Math.round(r.height);
            if (rk !== lastWebRectKey) {
              lastWebRectKey = rk;
              vr = { x: r.left, y: r.top, w: r.width, h: r.height };
            }
          }
          if (isTop) {
            ovRects = [];
            [capBanner, panel].forEach(function (el) {
              if (!el || el.style.display === 'none') return;
              var er = el.getBoundingClientRect();
              if (er && er.width > 4 && er.height > 4) {
                ovRects.push({ x: er.left, y: er.top, w: er.width, h: er.height });
              }
            });
          }
        } catch (e) {}
      }
      var tickMsg = {
        type: 'tick',
        t: curT,
        d: (isFinite(c.duration) ? c.duration : 0),
        playing: !c.paused && !c.ended,
        hasCaptions: captionsActive,
        src: c.currentSrc ? c.currentSrc.slice(0, 80) : ''
      };
      if (vr) tickMsg.videoRect = vr;
      if (ovRects) tickMsg.overlayRects = ovRects;
      post(tickMsg);
    }
    // Clear stale emitted keys older than 90s (exceeding the 40s prefetch window)
    if (capTickCount % 12 === 0) {
      var cutoff = Date.now() - 90000;
      for (var k in emittedCues) {
        if (emittedCues[k] < cutoff) delete emittedCues[k];
      }
    }
  }, 250);

  function localStart() {
    on = true;
    emittedCues = {};
    lastDomText = '';
    if (ctx && ctx.state === 'suspended') ctx.resume();
    if (current) {
      watchCaptions(current);
      if (!captionsActive && isAndroid) unmute(current);
    }
  }

  function localStop() {
    on = false;
    engineRate = 1;
    if (current) {
      if (attached.has(current)) attached.get(current).gain.gain.value = 1;
      else { try { current.muted = false; current.volume = 1; } catch (e) {} }
      applyEffectiveRate(current);
    }
  }

  function localSetGain(g) {
    gainValue = g;
    if (!current) return;
    if (attached.has(current)) {
      attached.get(current).gain.gain.value = g;
    } else {
      try {
        current.volume = Math.max(0, Math.min(1, g));
        current.muted = g < 0.99;
      } catch (e) {}
    }
  }

  function localSetRate(r) {
    engineRate = r || 1;
    applyEffectiveRate(current);
  }

  function localSetUserSpeed(s) {
    userSpeed = s || 1;
    applyEffectiveRate(current);
  }

  function localSetCaptions(flag) {
    showCaptions = !!flag;
    if (current && current.textTracks) {
      for (var i = 0; i < current.textTracks.length; i++) {
        var tr = current.textTracks[i];
        if (tr.mode === 'showing' || tr.mode === 'hidden') {
          try { tr.mode = showCaptions && !on ? 'showing' : 'hidden'; } catch (e) {}
        }
      }
    }
    renderPanel();
  }

  function localSelectTrack(id) {
    selectedTrackKey = id || '';
    emittedCues = {};
    if (current) watchCaptions(current);
  }

  // Transport for the app's own fullscreen controls (play/pause, seek) on the active video in any frame
  function localTransport(a, v) {
    var c = current;
    if (!c) return;
    try {
      var d = isFinite(c.duration) ? c.duration : 1e9;
      if (a === 'toggle') { if (c.paused) { var p = c.play(); if (p && p.catch) p.catch(function () {}); } else { c.pause(); } }
      else if (a === 'seekBy') { c.currentTime = Math.max(0, Math.min(d - 0.2, (c.currentTime || 0) + v)); }
      else if (a === 'seekTo') { c.currentTime = Math.max(0, Math.min(d - 0.2, v)); }
    } catch (e) {}
  }

  window.__vdCap = {
    transport: function (a, v) { localTransport(a, v); broadcastFrames({ type: 'tport', a: a, v: v }); return true; },
    start: function () { localStart(); broadcastFrames({ type: 'start' }); return true; },
    stop: function () { localStop(); broadcastFrames({ type: 'stop' }); return true; },
    setGain: function (g) { localSetGain(g); broadcastFrames({ type: 'gain', g: g }); return true; },
    setRate: function (r) { localSetRate(r); broadcastFrames({ type: 'rate', r: r }); return true; },
    setUserSpeed: function (s) { localSetUserSpeed(s); broadcastFrames({ type: 'speed', s: s }); return true; },
    setCaptions: function (c) { localSetCaptions(c); broadcastFrames({ type: 'captions', c: c }); return true; },
    selectTrack: function (id) { localSelectTrack(id); broadcastFrames({ type: 'selectTrack', id: id }); return true; },
  };

  // =========================================================================
  // Fullscreen Floating Assistant Orb + Slide-Out Panel + Live Caption Banner
  // =========================================================================
  var panel = null, orb = null, panelBody = null, capBanner = null;
  var panelOpen = false, dockedLeft = false, orbTopPct = 42;
  var hideTimer = null;

  function scheduleOrbHide() {
    if (hideTimer) clearTimeout(hideTimer);
    if (!panel) return;
    panel.style.opacity = '1';
    panel.style.pointerEvents = 'auto';
    if (panelOpen) return;
    hideTimer = setTimeout(function () {
      if (!panelOpen && panel && current && !current.paused) {
        panel.style.opacity = '0';
        panel.style.pointerEvents = 'none';
      }
    }, 3500);
  }

  function wakeOrb() {
    if (!panel || panel.style.display === 'none') return;
    scheduleOrbHide();
  }

  function buildPanel() {
    if (panel) return;
    panel = document.createElement('div');
    panel.id = 'vd-panel';
    panel.style.cssText = 'position:fixed;right:12px;top:42%;z-index:2147483646;display:none;align-items:center;gap:8px;font-family:-apple-system,BlinkMacSystemFont,sans-serif;transition:opacity .22s ease;touch-action:none';

    panelBody = document.createElement('div');
    panelBody.style.cssText = 'background:rgba(6,32,33,.92);backdrop-filter:blur(12px);-webkit-backdrop-filter:blur(12px);border:1px solid rgba(33,199,168,.45);padding:12px;border-radius:16px;display:none;flex-direction:column;gap:10px;width:228px;box-shadow:0 8px 28px rgba(0,0,0,.55);color:#fff';

    orb = document.createElement('button');
    orb.type = 'button';
    orb.setAttribute('aria-label', 'VaaniDub Assistant');
    orb.style.cssText = 'width:44px;height:44px;border-radius:50%;background:rgba(6,32,33,.72);backdrop-filter:blur(8px);-webkit-backdrop-filter:blur(8px);border:1.8px solid rgba(33,199,168,.85);color:#21c7a8;display:flex;align-items:center;justify-content:center;cursor:pointer;box-shadow:0 4px 14px rgba(0,0,0,.5);padding:0;font-size:18px;font-weight:700;user-select:none;-webkit-user-select:none';
    orb.innerHTML = '<svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><path d="M4 10v4M8 7v10M12 4v16M16 7v10M20 10v4"/></svg>';

    // Drag + Tap handling on Orb
    var startX = 0, startY = 0, dragging = false;
    orb.addEventListener('touchstart', function (e) {
      e.stopPropagation();
      wakeOrb();
      var t = e.touches[0];
      startX = t.clientX; startY = t.clientY; dragging = false;
    }, { passive: true });
    orb.addEventListener('touchmove', function (e) {
      var t = e.touches[0];
      if (Math.abs(t.clientX - startX) > 10 || Math.abs(t.clientY - startY) > 10) {
        dragging = true;
        e.preventDefault();
        e.stopPropagation();
        var vh = window.innerHeight || 400, vw = window.innerWidth || 800;
        orbTopPct = Math.max(10, Math.min(82, (t.clientY / vh) * 100));
        dockedLeft = t.clientX < vw / 2;
        applyDockLayout();
      }
    }, { passive: false });
    orb.addEventListener('touchend', function (e) {
      e.stopPropagation();
      if (!dragging) {
        panelOpen = !panelOpen;
        renderPanel();
        scheduleOrbHide();
      }
    });
    orb.addEventListener('click', function (e) {
      e.preventDefault(); e.stopPropagation();
      if (dragging) { dragging = false; return; }
      panelOpen = !panelOpen;
      renderPanel();
      scheduleOrbHide();
    }, true);

    capBanner = document.createElement('div');
    capBanner.id = 'vd-fs-caption';
    capBanner.style.cssText = 'position:fixed;left:8%;right:8%;bottom:44px;z-index:2147483645;display:none;justify-content:center;pointer-events:none;text-align:center';

    applyDockLayout();
    renderPanel();
  }

  function applyDockLayout() {
    if (!panel || !orb || !panelBody) return;
    panel.style.top = orbTopPct + '%';
    panel.innerHTML = '';
    if (dockedLeft) {
      panel.style.left = '12px';
      panel.style.right = 'auto';
      panel.appendChild(orb);
      panel.appendChild(panelBody);
    } else {
      panel.style.right = '12px';
      panel.style.left = 'auto';
      panel.appendChild(panelBody);
      panel.appendChild(orb);
    }
  }

  function chip(label, active, onClick) {
    var b = document.createElement('button');
    b.type = 'button';
    b.textContent = label;
    b.style.cssText = 'flex:1;min-width:44px;padding:6px 8px;border-radius:8px;font-size:12px;font-weight:600;cursor:pointer;border:1px solid ' +
      (active ? '#21c7a8' : 'rgba(255,255,255,.18)') + ';background:' +
      (active ? '#21c7a8' : 'rgba(255,255,255,.08)') + ';color:' + (active ? '#03201e' : '#fff');
    b.addEventListener('click', function (e) {
      e.preventDefault(); e.stopPropagation();
      wakeOrb();
      onClick();
    }, true);
    return b;
  }

  function renderPanel() {
    if (!panel || !panelBody || !orb) return;
    var isOn = !!panelState.on;
    orb.style.borderColor = isOn ? '#21c7a8' : 'rgba(255,255,255,.45)';
    orb.style.color = isOn ? '#21c7a8' : '#fff';
    orb.style.boxShadow = isOn ? '0 0 14px rgba(33,199,168,.55)' : '0 4px 14px rgba(0,0,0,.5)';
    panelBody.style.display = panelOpen ? 'flex' : 'none';

    if (capBanner) {
      var fs = fsElement();
      if (fs && isOn && panelState.captions && panelState.line) {
        capBanner.style.display = 'flex';
        capBanner.innerHTML = '<span style="background:rgba(0,0,0,.74);color:#fff;padding:6px 14px;border-radius:10px;font:600 16px -apple-system,sans-serif">' +
          panelState.line.replace(/</g, '&lt;') + '</span>';
      } else {
        capBanner.style.display = 'none';
      }
    }

    if (!panelOpen) return;
    panelBody.innerHTML = '';

    // Header + status
    var hdr = document.createElement('div');
    hdr.style.cssText = 'display:flex;justify-content:space-between;align-items:center;font-size:13px;font-weight:700;color:#21c7a8';
    hdr.innerHTML = '<span>VaaniDub</span>';
    var closeBtn = document.createElement('button');
    closeBtn.type = 'button';
    closeBtn.textContent = '✕';
    closeBtn.style.cssText = 'background:none;border:none;color:#fff;opacity:.75;font-size:14px;cursor:pointer;padding:2px 6px';
    closeBtn.addEventListener('click', function (e) {
      e.preventDefault(); e.stopPropagation();
      panelOpen = false; renderPanel(); scheduleOrbHide();
    }, true);
    hdr.appendChild(closeBtn);
    panelBody.appendChild(hdr);

    if (panelState.status) {
      var st = document.createElement('div');
      st.textContent = panelState.status;
      st.style.cssText = 'font-size:11px;color:rgba(255,255,255,.8);background:rgba(33,199,168,.14);padding:5px 8px;border-radius:7px';
      panelBody.appendChild(st);
    }

    // 1. Dub On/Off + Captions On/Off row
    var row1 = document.createElement('div');
    row1.style.cssText = 'display:flex;gap:6px';
    row1.appendChild(chip(isOn ? 'डब चालू ✓' : 'डब बंद', isOn, function () {
      post({ type: 'panel', action: 'toggle' });
    }));
    row1.appendChild(chip(panelState.captions ? 'कैप्शन ✓' : 'कैप्शन बंद', !!panelState.captions, function () {
      panelState.captions = !panelState.captions;
      localSetCaptions(panelState.captions);
      post({ type: 'panel', action: 'captions', on: panelState.captions });
    }));
    panelBody.appendChild(row1);

    // 2. Dub Language selector
    var langLbl = document.createElement('div');
    langLbl.textContent = 'डब की भाषा';
    langLbl.style.cssText = 'font-size:11px;opacity:.7;margin-top:2px';
    panelBody.appendChild(langLbl);
    var langRow = document.createElement('div');
    langRow.style.cssText = 'display:flex;gap:4px;flex-wrap:wrap';
    [['hi', 'हिंदी'], ['en', 'EN'], ['ja', '日本語'], ['zh', '中文']].forEach(function (pair) {
      langRow.appendChild(chip(pair[1], panelState.lang === pair[0], function () {
        panelState.lang = pair[0];
        renderPanel();
        post({ type: 'panel', action: 'lang', lang: pair[0] });
      }));
    });
    panelBody.appendChild(langRow);

    // 3. Playback Speed selector
    var spdLbl = document.createElement('div');
    spdLbl.textContent = 'स्पीड (Speed)';
    spdLbl.style.cssText = 'font-size:11px;opacity:.7;margin-top:2px';
    panelBody.appendChild(spdLbl);
    var spdRow = document.createElement('div');
    spdRow.style.cssText = 'display:flex;gap:4px;flex-wrap:wrap';
    [0.75, 1, 1.25, 1.5, 2].forEach(function (r) {
      spdRow.appendChild(chip(r + '×', Math.abs((panelState.speed || 1) - r) < 0.05, function () {
        panelState.speed = r;
        localSetUserSpeed(r);
        renderPanel();
        post({ type: 'panel', action: 'speed', rate: r });
      }));
    });
    panelBody.appendChild(spdRow);

    // 4. Pick video button
    var pickRow = document.createElement('div');
    pickRow.style.cssText = 'display:flex;margin-top:2px';
    pickRow.appendChild(chip('वीडियो चुनें (टैप)', false, function () {
      panelOpen = false;
      renderPanel();
      if (window.__vdPick) window.__vdPick();
      post({ type: 'panel', action: 'pick' });
    }));
    panelBody.appendChild(pickRow);
  }

  function fsElement() {
    return document.fullscreenElement || document.webkitFullscreenElement || null;
  }

  var boundFsEl = null;
  function onFs() {
    if (window.__vdAppFullscreen) {
      if (panel) panel.style.display = 'none';
      if (capBanner) capBanner.style.display = 'none';
      return;
    }
    buildPanel();
    var fe = fsElement();
    if (fe) {
      if (boundFsEl !== fe) {
        boundFsEl = fe;
        fe.addEventListener('touchstart', wakeOrb, { passive: true });
        fe.addEventListener('mousemove', wakeOrb, { passive: true });
        fe.addEventListener('click', wakeOrb, { passive: true });
      }
      fe.appendChild(panel);
      if (capBanner) fe.appendChild(capBanner);
      panel.style.display = 'flex';
      renderPanel();
      scheduleOrbHide();
    } else {
      panelOpen = false;
      panel.style.display = 'none';
      panelBody.style.display = 'none';
      if (capBanner) capBanner.style.display = 'none';
    }
  }

  document.addEventListener('fullscreenchange', onFs);
  document.addEventListener('webkitfullscreenchange', onFs, true);

  function applyPanelState(s) {
    if (!s) return;
    if (typeof s.on === 'boolean') panelState.on = s.on;
    if (s.lang) panelState.lang = s.lang;
    if (typeof s.captions === 'boolean') { panelState.captions = s.captions; showCaptions = s.captions; }
    if (typeof s.speed === 'number') { panelState.speed = s.speed; localSetUserSpeed(s.speed); }
    if (typeof s.status === 'string') panelState.status = s.status;
    if (typeof s.line === 'string') panelState.line = s.line;
    buildPanel();
    renderPanel();
  }

  window.__vdPanelSet = function (s) {
    applyPanelState(s);
    broadcastFrames({ type: 'panelSet', s: s });
  };

  window.addEventListener('message', function (ev) {
    var d = ev && ev.data;
    if (!d || !d.__vdCapCmd) return;
    var c = d.__vdCapCmd;
    if (c.type === 'start') localStart();
    else if (c.type === 'stop') localStop();
    else if (c.type === 'gain') localSetGain(c.g);
    else if (c.type === 'rate') localSetRate(c.r);
    else if (c.type === 'speed') localSetUserSpeed(c.s);
    else if (c.type === 'captions') localSetCaptions(c.c);
    else if (c.type === 'selectTrack') localSelectTrack(c.id);
    else if (c.type === 'panelSet') applyPanelState(c.s);
    else if (c.type === 'tport') localTransport(c.a, c.v);
    broadcastFrames(c);
  });
})();
