// Injected at document end into m.youtube.com, after the shared modules (__vdMods.tracks,
// __vdMods.captions — the same code as the desktop app). Finds the right caption track,
// gets it translated by YouTube, sends the lines to the app and reports the video clock.
(function () {
  if (window.__vd) return;
  var T = __vdMods.tracks, C = __vdMods.captions;
  var post = function (m) { try { window.webkit.messageHandlers.vd.postMessage(m); } catch (e) {} };
  var sleep = function (ms) { return new Promise(function (r) { setTimeout(r, ms); }); };
  var token = 0;

  function player() { return document.getElementById('movie_player') || document.querySelector('.html5-video-player'); }
  function video() { return document.querySelector('video'); }
  function isAd() {
    var p = player();
    return !!(p && p.classList && (p.classList.contains('ad-showing') || p.classList.contains('ad-interrupting'))) ||
      !!document.querySelector('.ad-showing, .ytp-ad-player-overlay, .ytm-promoted-video-renderer video');
  }
  function response() {
    var p = player(), r = null;
    try { r = p && p.getPlayerResponse && p.getPlayerResponse(); } catch (e) {}
    return r || window.ytInitialPlayerResponse || null;
  }
  function currentId() {
    var r = response();
    var id = r && r.videoDetails && r.videoDetails.videoId;
    if (!id) { try { id = new URL(location.href).searchParams.get('v'); } catch (e) {} }
    return id || '';
  }

  function info() {
    var r = response(), p = player();
    var tl = r && r.captions && r.captions.playerCaptionsTracklistRenderer || {};
    var pr = (tl.captionTracks || []).map(function (t) {
      return {
        languageCode: t.languageCode, kind: t.kind || '', baseUrl: t.baseUrl, vssId: t.vssId,
        displayName: (t.name && (t.name.simpleText || (t.name.runs || []).map(function (x) { return x.text; }).join(''))) || t.languageCode,
      };
    });
    var list = [];
    try { list = (p && p.getOption && p.getOption('captions', 'tracklist')) || []; } catch (e) {}
    var audio = null;
    if (tl.audioTracks && tl.audioTracks.length) {
      audio = {
        tracks: tl.audioTracks.map(function (a) {
          return { audioTrackId: a.audioTrackId, defaultCaptionTrackIndex: a.defaultCaptionTrackIndex, captionTrackIndices: a.captionTrackIndices };
        }),
        defaultIndex: tl.defaultAudioTrackIndex,
      };
    }
    var playerLang = '', playerKind = '';
    try {
      var cur = p && p.getOption && p.getOption('captions', 'track');
      if (cur && cur.languageCode && !cur.translationLanguage) { playerLang = cur.languageCode; playerKind = cur.kind || ''; }
    } catch (e) {}
    return {
      videoId: (r && r.videoDetails && r.videoDetails.videoId) || currentId(),
      title: (r && r.videoDetails && r.videoDetails.title) || document.title,
      pr: pr, list: JSON.parse(JSON.stringify(list)), audio: audio, playerLang: playerLang, playerKind: playerKind,
    };
  }

  function findCap(vid, lang, kind, tlang) {
    var caps = window.__vdCaps || [];
    for (var i = caps.length - 1; i >= 0; i--) {
      var c = C.timedtextInfo(caps[i].url);
      if (c.v === vid && c.lang === lang && (c.kind || '') === (kind || '') &&
          (tlang ? (c.tlang || '').toLowerCase() === tlang.toLowerCase() : !c.tlang)) return caps[i];
    }
    return null;
  }
  async function waitCap(vid, lang, kind, tlang, ms) {
    var t0 = Date.now();
    while (Date.now() - t0 < ms) {
      var c = findCap(vid, lang, kind, tlang);
      if (c) return c;
      await sleep(200);
    }
    return null;
  }
  function setTrack(track, tlang) {
    var p = player();
    if (!p || !p.setOption) return false;
    var t = { languageCode: track.languageCode, kind: track.kind || '', vss_id: track.vss_id || track.vssId };
    if (tlang) t.translationLanguage = { languageCode: tlang, languageName: tlang };
    try { p.loadModule && p.loadModule('captions'); } catch (e) {}
    try { p.setOption('captions', 'track', t); return true; } catch (e) { return false; }
  }
  async function get(url) {
    try { var r = await fetch(url, { credentials: 'include' }); return r.ok ? await r.text() : ''; } catch (e) { return ''; }
  }
  function hideCaptions() {
    if (document.getElementById('vd-style')) return;
    var st = document.createElement('style');
    st.id = 'vd-style';
    st.textContent = '.ytp-caption-window-container,.caption-window,.captions-text,.ytp-caption-segment{display:none!important}';
    document.documentElement.appendChild(st);
  }

  async function start(target) {
    var my = ++token;
    var alive = function () { return my === token; };
    post({ type: 'status', text: 'वीडियो देख रहा हूँ…' });
    var inf = null;
    for (var i = 0; i < 80 && alive(); i++) {
      if (!isAd()) {
        inf = info();
        if (inf.videoId && inf.pr.length) break;
      } else if (i % 10 === 0) {
        post({ type: 'status', text: 'विज्ञापन चल रहा है — वीडियो शुरू होते ही डब चलेगा' });
      }
      await sleep(250);
    }
    if (!alive()) return;
    if (!inf || !inf.pr.length) {
      post({ type: 'cues', none: true, videoId: inf && inf.videoId || currentId() });
      return;
    }
    var tracks = T.normTracks(inf);
    var pick = T.pickTrack(tracks, 'auto', inf);
    var src = pick.track;
    if (!src) { post({ type: 'cues', none: true, videoId: inf.videoId }); return; }
    post({ type: 'status', text: 'सबटाइटल ला रहा हूँ (' + src.displayName + ')…' });
    hideCaptions();

    var cap = findCap(inf.videoId, src.languageCode, src.kind, '');
    if (!cap) { setTrack(src); cap = await waitCap(inf.videoId, src.languageCode, src.kind, '', 5000); }
    if (!cap && src.baseUrl && alive()) {
      var u = new URL(src.baseUrl, location.href); u.searchParams.set('fmt', 'json3');
      var b = await get(u.toString());
      if (b && b.length > 20) cap = { url: u.toString(), body: b };
    }
    if (!alive()) return;
    if (!cap) { post({ type: 'cues', none: true, videoId: inf.videoId, reason: 'no-capture' }); return; }
    var srcCues = C.parseCaptions(cap.body);
    var srcChunks = C.buildChunks(srcCues);
    var translated = false, chunks = srcChunks;
    if (!T.sameLang(src.languageCode, target)) {
      post({ type: 'status', text: 'YouTube से अनुवाद ला रहा हूँ…' });
      var tb = await get(C.withTlang(cap.url, target));
      if (!(tb && tb.length > 20) && alive()) {
        setTrack(src, target);
        var tc = await waitCap(inf.videoId, src.languageCode, src.kind, target, 7000);
        tb = tc && tc.body;
      }
      if (tb && tb.length > 20) {
        var tcues = C.parseCaptions(tb);
        if (tcues.length) { chunks = C.buildChunks(tcues); translated = true; }
      }
    }
    if (!alive()) return;
    post({ type: 'cues', videoId: inf.videoId, title: inf.title, srcLang: src.languageCode, kind: src.kind,
      reason: pick.reason, translated: translated, chunks: chunks, srcChunks: srcChunks });
  }

  var lastId = '';
  setInterval(function () {
    var v = video();
    var id = currentId();
    if (id && id !== lastId) { lastId = id; post({ type: 'video', videoId: id }); }
    if (!v) return;
    post({ type: 'tick', t: v.currentTime || 0, playing: !v.paused && !v.ended && v.readyState > 2, ad: isAd(), videoId: id });
  }, 150);

  window.__vd = {
    start: function (target) { start(target); return true; },
    stop: function () { token++; var v = video(); if (v) { v.muted = false; v.playbackRate = 1; } return true; },
    setMuted: function (m) { var v = video(); if (v) v.muted = !!m; return true; },
    setRate: function (r) { var v = video(); if (v) v.playbackRate = r; return true; },
  };
  post({ type: 'ready' });
})();
