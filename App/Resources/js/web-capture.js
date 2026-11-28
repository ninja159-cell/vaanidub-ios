// Live dub for any website (Instagram, Facebook, …): the playing <video>'s sound is routed through
// Web Audio inside the page, down-sampled to 16 kHz and handed to the app in small chunks, so the
// app can listen and dub while the person watches. Nothing is downloaded or saved.
(function () {
  if (window.__vdCap) return;
  var post = function (m) { try { window.webkit.messageHandlers.vdweb.postMessage(m); } catch (e) {} };
  var ctx = null, on = false, gainValue = 1, current = null;
  var attached = new WeakMap(); // video -> {gain}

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
    if (attached.has(v)) { current = v; return; }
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
        if (!on || v !== current || v.paused) return;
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
    if (v && on) attach(v);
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
      return true;
    },
    setRate: function (r) { if (current) current.playbackRate = r; return true; },
  };
})();
