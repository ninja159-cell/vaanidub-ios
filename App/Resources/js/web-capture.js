// Live dub for any website (Instagram, Facebook, …): the playing <video>'s sound is routed through
// Web Audio inside the page, down-sampled to 16 kHz and handed to the app in small chunks, so the
// app can listen and dub while the person watches. Nothing is downloaded or saved.
(function () {
  if (window.__vdCap) return;
  var post = function (m) { try { window.webkit.messageHandlers.vdweb.postMessage(m); } catch (e) {} };
  var ctx = null, on = false, gainValue = 1, current = null;
  var attached = new WeakMap(); // video -> {gain}
  var audioFailed = new WeakSet(); // videos whose audio can't be captured (cross-origin, iOS) — captions still work
  var captionsActive = false;   // true once we're reading the video's own subtitles

  function b64(int16) {
    var bytes = new Uint8Array(int16.buffer), s = '';
    for (var i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    return btoa(s);
  }

  function unmute(v) {
    if (v.muted) v.muted = false;
    if (v.volume === 0) v.volume = 1;
  }

  function attach(v) {
    // Even if we can't capture the audio, keep tracking this video so captions, timing and ducking
    // still work (caption-based dub needs no audio at all).
    if (attached.has(v) || audioFailed.has(v)) { current = v; return; }
    try {
      ctx = ctx || new (window.AudioContext || window.webkitAudioContext)();
      if (ctx.state === 'suspended') ctx.resume();
      // A muted <video> feeds silence into Web Audio, and Instagram/Facebook start reels muted and
      // re-mute them on their own. While listening we keep the element unmuted; what the person
      // actually hears is set by our gain node (the app's "original sound" slider).
      unmute(v);
      v.addEventListener('volumechange', function () { if (on && v === current) unmute(v); });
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
          var s = x[a];
          out[i] = Math.max(-32768, Math.min(32767, Math.round(s * 32767)));
        }
        carry = (carry + n * ratio) - x.length;
        if (carry < 0) carry = 0;
        post({ type: 'pcm', t: v.currentTime, data: b64(out) });
      };
      attached.set(v, { gain: gain });
      current = v;
      post({ type: 'attached', duration: v.duration || 0 });
    } catch (e) {
      audioFailed.add(v);
      current = v;                 // still the chosen video — captions/ticks keep flowing
      post({ type: 'capfail', message: String(e) });
    }
  }

  // If the element was routed into Web Audio while the context was still suspended, the video can
  // freeze on one frame even though it reports "playing". Seen on Instagram in testing; a resume plus
  // pause/play gets it moving again.
  var lastT = -1, stuckFor = 0;
  function watchdog(c) {
    if (!on || c.paused || c.ended || c.readyState < 2) { stuckFor = 0; lastT = c.currentTime; return; }
    if (Math.abs(c.currentTime - lastT) < 0.01) stuckFor += 150; else stuckFor = 0;
    lastT = c.currentTime;
    if (stuckFor >= 1200) {
      stuckFor = 0;
      if (ctx && ctx.state === 'suspended') ctx.resume();
      c.pause();
      setTimeout(function () { var p = c.play(); if (p && p.catch) p.catch(function () {}); }, 50);
      post({ type: 'kick', t: c.currentTime });
    }
  }

  // If the chosen video carries its own subtitles, read them and hand the app the text the instant
  // it appears — then it can dub straight from the captions, no listening or downloading needed.
  var capTrack = null, capVideo = null;
  function watchCaptions(v) {
    var tt = v.textTracks;
    if (!tt || !tt.length) return;
    var track = null;
    for (var i = 0; i < tt.length; i++) if (tt[i].mode === 'showing') { track = tt[i]; break; }
    if (!track) for (var j = 0; j < tt.length; j++) {
      var k = tt[j].kind;
      if ((tt[j].cues && tt[j].cues.length) || k === 'subtitles' || k === 'captions') { track = tt[j]; break; }
    }
    if (!track || (track === capTrack && v === capVideo)) return;
    capTrack = track; capVideo = v;
    try { track.mode = 'hidden'; } catch (e) {}   // cues fire; we show our own dubbed line instead
    captionsActive = true;
    var lang = track.language || '';
    post({ type: 'capmode', on: true, lang: lang });
    track.addEventListener('cuechange', function () {
      if (!on) return;
      var ac = track.activeCues;
      if (!ac || !ac.length) return;
      var parts = [];
      for (var i = 0; i < ac.length; i++) parts.push(String(ac[i].text || '').replace(/<[^>]+>/g, '').trim());
      var last = ac[ac.length - 1];
      var text = parts.join(' ').trim();
      if (text) post({ type: 'cue', start: last.startTime, end: last.endTime, text: text, lang: lang });
    });
  }

  setInterval(function () {
    // Capture the SAME video web-find.js chose (the focused/tapped one), so we never dub an ad or a
    // thumbnail instead of what the person is watching. Fall back to the first playing video.
    var v = (window.__vdMain && window.__vdMain());
    if (!v || v.paused || v.readyState <= 2) {
      var vids = Array.prototype.slice.call(document.querySelectorAll('video'));
      var playing = vids.filter(function (x) { return !x.paused && x.readyState > 2; });
      if (window.__vdMain && window.__vdMain() && playing.indexOf(window.__vdMain()) >= 0) v = window.__vdMain();
      else v = playing[0] || v;
    }
    if (v && on) { attach(v); watchCaptions(v); }
    var c = current;
    if (c) watchdog(c);
    if (c) post({ type: 'tick', t: c.currentTime || 0, playing: !c.paused && !c.ended, src: c.currentSrc ? c.currentSrc.slice(0, 64) : '' });
  }, 150);

  window.__vdCap = {
    start: function () {
      on = true;
      if (ctx && ctx.state === 'suspended') ctx.resume();
      if (current) unmute(current);
      return true;
    },
    stop: function () { on = false; return true; },
    setGain: function (g) {
      gainValue = g;
      if (current && attached.has(current)) attached.get(current).gain.gain.value = g;
      else if (current) { try { current.muted = g < 0.99; } catch (e) {} } // caption mode: duck by muting
      return true;
    },
    setRate: function (r) { if (current) current.playbackRate = r; return true; },
  };

  // A small panel that slides out from the side while a video is full-screen (when the app's own
  // buttons are hidden), so the person can start/stop the dub and pick the video from there too.
  var panel = null, panelBody = null, dubBtn = null;
  function buildPanel() {
    if (panel) return;
    panel = document.createElement('div');
    panel.id = 'vd-panel';
    panel.style.cssText = 'position:fixed;right:0;top:35%;z-index:2147483646;display:none;align-items:stretch;font-family:sans-serif';
    panelBody = document.createElement('div');
    panelBody.style.cssText = 'background:#06201fee;backdrop-filter:blur(4px);padding:8px;border-radius:10px 0 0 10px;display:none;flex-direction:column;gap:6px;min-width:150px;box-shadow:0 2px 12px #000a';
    function mkBtn(label, cb) {
      var b = document.createElement('button');
      b.textContent = label;
      b.style.cssText = 'background:#0b3a37;color:#fff;border:1px solid #1fc7a8;border-radius:8px;padding:9px;font-size:14px;cursor:pointer';
      b.addEventListener('click', function (e) { e.preventDefault(); e.stopPropagation(); cb(); }, true);
      return b;
    }
    dubBtn = mkBtn('लाइव डब चालू', function () { post({ type: 'panel', action: 'toggle' }); });
    panelBody.appendChild(dubBtn);
    panelBody.appendChild(mkBtn('वीडियो चुनें', function () { if (window.__vdPick) window.__vdPick(); }));
    var tab = document.createElement('div');
    tab.textContent = '≡ डब';
    tab.style.cssText = 'background:#1fc7a8;color:#032617;padding:10px 7px;border-radius:10px 0 0 10px;font-weight:800;font-size:13px;writing-mode:vertical-rl;cursor:pointer;align-self:center;box-shadow:0 2px 10px #0009';
    tab.addEventListener('click', function (e) { e.preventDefault(); e.stopPropagation(); panelBody.style.display = panelBody.style.display === 'none' ? 'flex' : 'none'; }, true);
    panel.appendChild(panelBody);
    panel.appendChild(tab);
    document.documentElement.appendChild(panel);
  }
  function fsElement() { return document.fullscreenElement || document.webkitFullscreenElement || null; }
  function onFs() {
    buildPanel();
    var fe = fsElement();
    if (fe) { fe.appendChild(panel); panel.style.display = 'flex'; }
    else { panel.style.display = 'none'; panelBody.style.display = 'none'; }
  }
  document.addEventListener('fullscreenchange', onFs);
  document.addEventListener('webkitfullscreenchange', onFs, true);
  // Native calls this to keep the panel button in sync with the real dub state.
  window.__vdPanelSet = function (s) { buildPanel(); if (dubBtn) dubBtn.textContent = s && s.on ? 'लाइव डब बंद' : 'लाइव डब चालू'; };
})();
