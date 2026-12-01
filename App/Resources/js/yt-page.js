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
  // The main player's own <video> — never an inline preview from the page feed.
  function video() {
    var p = player();
    return (p && p.querySelector && p.querySelector('video')) || document.querySelector('#player video, ytm-player video') || document.querySelector('video');
  }
  // An ad is playing only when the MAIN player says so. (Sponsored videos in the feed below the
  // player used to count too, so the dub thought an ad was running for the whole video.)
  function isAd() {
    var p = player();
    if (!p) return false;
    if (p.classList && (p.classList.contains('ad-showing') || p.classList.contains('ad-interrupting'))) return true;
    return !!(p.querySelector && p.querySelector('.ytp-ad-player-overlay, .ytp-ad-player-overlay-layout, .ytp-ad-preview-container, .ytp-ad-skip-button-container'));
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
    try { window.__vdScanPerf && window.__vdScanPerf(); } catch (e) {}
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
  // Any caption file the player already downloaded for this video (no translation) — it carries
  // the player's own access token, so the same URL works for every other track too.
  // A file the player fetched already translated (its own auto-translate) still works as a URL
  // template — capFromTemplate drops tlang — but its text is never used as the source captions.
  function anyCap(vid) {
    try { window.__vdScanPerf && window.__vdScanPerf(); } catch (e) {}
    var caps = window.__vdCaps || [], translatedTpl = null;
    for (var i = caps.length - 1; i >= 0; i--) {
      var c = C.timedtextInfo(caps[i].url);
      if (c.v !== vid) continue;
      if (!c.tlang) return caps[i];
      if (!translatedTpl) translatedTpl = caps[i];
    }
    return translatedTpl;
  }
  function plain(cap) { return cap && !C.timedtextInfo(cap.url).tlang ? cap : null; }
  async function waitAnyCap(vid, ms) {
    var t0 = Date.now();
    while (Date.now() - t0 < ms) {
      var c = anyCap(vid);
      if (c) return c;
      await sleep(150);
    }
    return null;
  }
  // Re-use a captured caption URL (token included) to fetch the track we actually want.
  async function capFromTemplate(tpl, track) {
    try {
      var u = new URL(tpl.url, location.href);
      var info = C.timedtextInfo(u.toString());
      if (!info.tlang && info.lang === track.languageCode && (info.kind || '') === (track.kind || '')) return tpl;
      u.searchParams.set('lang', track.languageCode);
      if (track.kind) u.searchParams.set('kind', track.kind); else u.searchParams.delete('kind');
      u.searchParams.delete('tlang');
      u.searchParams.delete('name');
      u.searchParams.set('fmt', 'json3');
      var b = await get(u.toString());
      if (b && b.length > 20) return { url: u.toString(), body: b };
    } catch (e) {}
    return null;
  }
  // Turn the captions on in the player (so it downloads them with its token), even when the
  // person has them switched off: player API first, then the CC button itself.
  function captionsOn(track) {
    var ok = setTrack(track);
    try {
      var btn = document.querySelector('.ytp-subtitles-button, button.ytmClosedCaptioningButtonButton, .ytm-closed-captioning-button button, button[aria-label*="aption" i]');
      if (btn && btn.getAttribute('aria-pressed') === 'false') btn.click();
    } catch (e) {}
    return ok;
  }
  async function get(url) {
    try { var r = await fetch(url, { credentials: 'include' }); return r.ok ? await r.text() : ''; } catch (e) { return ''; }
  }

  // If YouTube itself offers an audio track in the target language (its own multi-language /
  // auto-dub audio), switch the player to it and let it play — real dubbed audio beats any TTS.
  // The audio track's language is read from the caption track YouTube pairs it with.
  function audioLangIndex(target) {
    var r = response();
    var tl = (r && r.captions && r.captions.playerCaptionsTracklistRenderer) || {};
    var ats = tl.audioTracks || [], caps = tl.captionTracks || [];
    for (var i = 0; i < ats.length; i++) {
      var ci = ats[i].defaultCaptionTrackIndex;
      var lc = (caps[ci] && caps[ci].languageCode) || '';
      if (T.sameLang(lc, target)) return i;
    }
    return -1;
  }
  // Only the track's own name/id decide its language (the whole JSON matched too much before).
  function trackHasLang(tr, target) {
    try {
      var bits = [];
      ['id', 'name', 'displayName', 'languageCode', 'lang'].forEach(function (k) { if (tr && tr[k]) bits.push(String(tr[k])); });
      if (tr && tr.captionTrack && tr.captionTrack.languageCode) bits.push(tr.captionTrack.languageCode);
      var s = bits.join(' | ');
      var names = { hi: 'hindi|हिन्दी|हिंदी', en: 'english', ja: 'japanese|日本語', zh: 'chinese|中文' }[target] || target;
      return new RegExp('(^|[^a-z])' + target + '([-_.]|$|[^a-z])|' + names, 'i').test(s);
    } catch (e) { return false; }
  }
  function audioTrackKey(t) {
    try { return t && (t.id || t.name || JSON.stringify(t)); } catch (e) { return ''; }
  }
  // Switch to YouTube's own audio in the target language, and confirm the player really did.
  async function useTargetAudio(target) {
    var p = player();
    if (!p || !p.getAvailableAudioTracks || !p.setAudioTrack) return false;
    var tracks = [];
    try { tracks = p.getAvailableAudioTracks() || []; } catch (e) {}
    if (tracks.length < 2) return false;            // only one track — nothing to switch to
    var pick = null, idx = audioLangIndex(target);
    if (idx >= 0 && tracks[idx] && trackHasLang(tracks[idx], target)) pick = tracks[idx];
    if (!pick) { for (var i = 0; i < tracks.length; i++) { if (trackHasLang(tracks[i], target)) { pick = tracks[i]; break; } } }
    if (!pick) return false;
    try { p.setAudioTrack(pick); } catch (e) { return false; }
    await sleep(900);
    try {
      var now = p.getAudioTrack && p.getAudioTrack();
      if (now && audioTrackKey(now) !== audioTrackKey(pick) && !trackHasLang(now, target)) return false;
    } catch (e) {}
    return true;
  }
  function hideCaptions() {
    if (document.getElementById('vd-style')) return;
    var st = document.createElement('style');
    st.id = 'vd-style';
    st.textContent = '.ytp-caption-window-container,.caption-window,.captions-text,.ytp-caption-segment{display:none!important}';
    document.documentElement.appendChild(st);
  }

  // While the dub is being prepared the video waits, so nothing is missed; when it is ready the
  // video goes back to where it was held (or to the start) and plays with the dub.
  var holding = false, holdAt = 0;
  function hold() {
    if (holding || isAd()) return;
    var v = video();
    if (!v) return;
    holding = true;
    holdAt = v.currentTime || 0;
    if (!v.paused) v.pause();
  }
  document.addEventListener('play', function (e) {
    if (holding && !isAd() && e.target && e.target.tagName === 'VIDEO') e.target.pause();
  }, true);
  function release(seekBack) {
    if (!holding) return;
    holding = false;
    var v = video();
    if (!v) return;
    if (seekBack) { try { v.currentTime = holdAt < 5 ? 0 : holdAt; } catch (e) {} }
    var p = v.play();
    if (p && p.catch) p.catch(function () {});
  }

  async function start(target, wantedTrack) {
    var my = ++token;
    var alive = function () { return my === token; };
    post({ type: 'status', text: 'वीडियो देख रहा हूँ…' });
    var inf = null;
    for (var i = 0; i < 80 && alive(); i++) {
      if (!isAd()) {
        hold();
        inf = info();
        if (inf.videoId && inf.pr.length) break;
      } else if (i % 10 === 0) {
        post({ type: 'status', text: 'विज्ञापन चल रहा है — वीडियो शुरू होते ही डब चलेगा' });
      }
      await sleep(250);
    }
    if (!alive()) return;
    if (!inf || !inf.pr.length) {
      release(false);
      post({ type: 'cues', none: true, videoId: inf && inf.videoId || currentId(), tracks: [] });
      return;
    }
    hold();
    // Does YouTube already have its own audio in the target language? If so, play that and skip
    // the whole synthesize-the-dub path — it sounds like a proper human dub, not TTS.
    if (!wantedTrack && inf.audio && inf.audio.tracks && inf.audio.tracks.length > 1 && await useTargetAudio(target)) {
      release(true);
      post({ type: 'audio', ok: true, lang: target });
      return;
    }
    post({ type: 'status', text: 'डब तैयार हो रहा है — तब तक वीडियो रुका है…' });
    var tracks = T.normTracks(inf);
    var trackList = tracks.map(function (t) {
      return {
        id: (t.languageCode || '') + '|' + (t.kind || ''),
        title: (t.displayName || t.languageCode || '') + (t.kind === 'asr' ? ' (Auto)' : ''),
        lang: t.languageCode || ''
      };
    });
    var pick;
    if (wantedTrack && wantedTrack !== 'auto') {
      var parts = String(wantedTrack).split('|');
      var wLang = parts[0] || '';
      var wKind = parts[1] || '';
      var exact = tracks.find(function (t) { return t.languageCode === wLang && (t.kind || '') === wKind; })
        || tracks.find(function (t) { return t.languageCode === wLang; });
      pick = exact ? { track: exact, reason: 'chosen', warn: false } : T.pickTrack(tracks, 'auto', inf);
    } else {
      pick = T.pickTrack(tracks, 'auto', inf);
    }
    var src = pick.track;
    if (!src) { release(false); post({ type: 'cues', none: true, videoId: inf.videoId, tracks: trackList }); return; }
    var chosenTrackId = (src.languageCode || '') + '|' + (src.kind || '');
    post({ type: 'status', text: 'सबटाइटल ला रहा हूँ (' + src.displayName + ')…' });
    hideCaptions();

    // 1. captions already on (or downloaded) in the player -> use them right away
    var cap = findCap(inf.videoId, src.languageCode, src.kind, '');
    var tpl = cap || anyCap(inf.videoId);
    if (!cap && tpl) cap = await capFromTemplate(tpl, src);
    // 2. switch them on ourselves and catch the file the player downloads
    if (!cap && alive()) {
      captionsOn(src);
      tpl = await waitAnyCap(inf.videoId, 2500);
      if (tpl) cap = findCap(inf.videoId, src.languageCode, src.kind, '') || await capFromTemplate(tpl, src) || plain(tpl);
    }
    if (!cap && alive()) {
      // some players only fetch captions while playing: play silently for a moment, the video
      // is put back to the held position afterwards
      var vv = video();
      if (vv) { holding = false; vv.muted = true; var pp = vv.play(); if (pp && pp.catch) pp.catch(function () {}); }
      captionsOn(src);
      tpl = await waitAnyCap(inf.videoId, 6000);
      if (tpl) cap = findCap(inf.videoId, src.languageCode, src.kind, '') || await capFromTemplate(tpl, src) || plain(tpl);
      if (vv) { vv.muted = false; holding = true; vv.pause(); }
    }
    // a different track than planned may have come back (the player's own default): use it
    if (cap) {
      var ci = C.timedtextInfo(cap.url);
      if (ci.lang && (ci.lang !== src.languageCode || (ci.kind || '') !== (src.kind || ''))) {
        var other = tracks.find(function (t) { return t.languageCode === ci.lang && (t.kind || '') === (ci.kind || ''); });
        if (other) { src = other; chosenTrackId = (src.languageCode || '') + '|' + (src.kind || ''); }
      }
    }
    if (!cap && src.baseUrl && alive()) {
      var u = new URL(src.baseUrl, location.href); u.searchParams.set('fmt', 'json3');
      var b = await get(u.toString());
      if (b && b.length > 20) cap = { url: u.toString(), body: b };
    }
    if (!alive()) return;
    if (!cap) {
      release(false);
      post({ type: 'diag', text: capDiag(inf.videoId) });
      post({ type: 'cues', none: true, videoId: inf.videoId, reason: 'no-capture', tracks: trackList });
      watchLateCaptions(inf.videoId, src, target, wantedTrack, my);
      watchDomCaptions(inf.videoId, my, src, target);
      return;
    }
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
        if (tcues.length) { chunks = C.alignChunks ? C.alignChunks(srcChunks, tcues) : C.buildChunks(tcues); translated = true; }
      }
    }
    if (!alive()) return;
    release(true);
    post({ type: 'cues', videoId: inf.videoId, title: inf.title, srcLang: src.languageCode, kind: src.kind,
      trackId: chosenTrackId, tracks: trackList,
      reason: pick.reason, translated: translated, chunks: chunks, srcChunks: srcChunks });
  }

  // The player often downloads its captions only once the video really plays (with its own
  // token). If we could not get them up front, keep the CC switched on while it plays and start
  // the caption dub the moment the file shows up — instead of staying on screen-OCR for good.
  // One line for the app's log: what the hook caught and what the browser saw for captions.
  function capDiag(vid) {
    var caps = (window.__vdCaps || []).map(function (c) { var i = C.timedtextInfo(c.url); return (i.v === vid ? '' : 'other:') + i.lang + '/' + (i.kind || '') + (i.tlang ? '>' + i.tlang : ''); });
    var perf = 0, segs = 0;
    try { perf = performance.getEntriesByType('resource').filter(function (e) { return e.name.indexOf('timedtext') >= 0; }).length; } catch (e) {}
    try { segs = document.querySelectorAll('.ytp-caption-segment, .captions-text, .caption-window').length; } catch (e) {}
    return 'late-cc caps=[' + caps.join(',') + '] perf=' + perf + ' onscreen=' + segs;
  }
  // Until the caption file itself is caught, read the captions the player is drawing (exact text,
  // unlike screen OCR, and it works with the small inline player too). YouTube's auto captions
  // roll word by word, so a line is sent once it has stood still for a moment, and only the
  // words not sent before.
  // The player is also asked to draw them already translated (its own auto-translate), so the
  // app does not need an on-device translation model for this.
  function shownTlang() {
    try { var c = player().getOption('captions', 'track'); return (c && c.translationLanguage && c.translationLanguage.languageCode) || ''; } catch (e) { return ''; }
  }
  function watchDomCaptions(vid, my, track, target) {
    var last = '', since = 0, sent = '', said = [], n = 0;
    var wantTl = track && target && !T.sameLang(track.languageCode, target);
    var iv = setInterval(function () {
      if (my !== token || currentId() !== vid) { clearInterval(iv); return; }
      var v = video();
      if (!v || v.paused || isAd()) return;
      n++;
      if (wantTl && n % 25 === 5 && !T.sameLang(shownTlang(), target)) setTrack(track, target);
      var p = player(), segs = [];
      try {
        segs = (p && p.querySelectorAll) ? p.querySelectorAll('.ytp-caption-segment') : [];
        if (!segs.length) segs = document.querySelectorAll('.ytp-caption-segment, .captions-text .caption-visual-line');
      } catch (e) {}
      var txt = Array.prototype.map.call(segs, function (x) { return x.textContent || ''; }).join(' ').replace(/\s+/g, ' ').trim();
      var now = Date.now();
      if (txt !== last) { last = txt; since = now; return; }
      if (!txt || txt === sent || now - since < 600) return;
      sent = txt;
      var tl = shownTlang();
      var words = txt.split(' '), from = 0;
      if (said.length) {
        var k = Math.min(3, said.length), tail = said.slice(-k).join(' ');
        for (var j = words.length - k; j >= 0; j--) { if (words.slice(j, j + k).join(' ') === tail) { from = j + k; break; } }
      }
      var fresh = words.slice(from);
      if (!fresh.length) return;
      said = said.concat(fresh).slice(-40);
      var t0 = Math.max(0, v.currentTime - 0.3);
      post({ type: 'domcue', videoId: vid, start: t0, end: t0 + Math.min(6, Math.max(1.2, fresh.length * 0.38)), text: fresh.join(' '), lang: tl || (track && track.languageCode) || '' });
    }, 200);
  }
  function captionsDrawn() {
    try { return !!document.querySelector('.ytp-caption-segment'); } catch (e) { return false; }
  }
  function watchLateCaptions(vid, track, target, wantedTrack, my) {
    var n = 0;
    var iv = setInterval(function () {
      n++;
      if (my !== token || n > 900 || currentId() !== vid) { clearInterval(iv); return; }
      var v = video();
      if (v && !v.paused && !isAd() && n % 5 === 1 && !captionsDrawn()) captionsOn(track);
      if (n % 15 === 0) post({ type: 'diag', text: capDiag(vid) });
      if (anyCap(vid)) {
        clearInterval(iv);
        post({ type: 'status', text: 'YouTube सबटाइटल मिल गए — उनसे डब कर रहा हूँ…' });
        start(target, wantedTrack);
      }
    }, 1000);
  }

  var lastId = '';
  var desiredMuted = false;
  var desiredVolume = 1;
  var desiredMode = 'none'; // 'muted' | 'volume' | 'none'
  var lastRectKey = '';
  var tickCount = 0;

  function applyDuck(v) {
    if (!v || isAd()) return;
    try {
      if (desiredMode === 'muted') {
        if (v.muted !== desiredMuted) v.muted = desiredMuted;
      } else if (desiredMode === 'volume') {
        if (v.muted) v.muted = false;
        if (Math.abs((v.volume || 0) - desiredVolume) > 0.02) {
          v.volume = desiredVolume;
        }
      }
    } catch (e) {}
  }

  document.addEventListener('volumechange', function (e) {
    if (e && e.target && e.target.tagName === 'VIDEO' && desiredMode !== 'none') {
      applyDuck(e.target);
    }
  }, true);

  document.addEventListener('play', function (e) {
    if (e && e.target && e.target.tagName === 'VIDEO' && desiredMode !== 'none') {
      applyDuck(e.target);
    }
  }, true);

  // Throttled to at most 4 messages/sec (250 ms) to keep main thread responsive
  setInterval(function () {
    var v = video();
    var id = currentId();
    if (id && id !== lastId) { lastId = id; post({ type: 'video', videoId: id }); }
    if (!v) return;
    tickCount++;
    if (desiredMode !== 'none') applyDuck(v);
    var vr = null;
    if (tickCount % 4 === 1) {
      try {
        var r = v.getBoundingClientRect();
        if (r && r.width > 40 && r.height > 40) {
          var rk = Math.round(r.left) + ',' + Math.round(r.top) + ',' + Math.round(r.width) + ',' + Math.round(r.height);
          if (rk !== lastRectKey) {
            lastRectKey = rk;
            vr = { x: r.left, y: r.top, w: r.width, h: r.height };
          }
        }
      } catch (e) {}
    }
    var msg = { type: 'tick', t: v.currentTime || 0, d: (isFinite(v.duration) ? v.duration : 0), playing: !v.paused && !v.ended && v.readyState > 2, ad: isAd(), videoId: id };
    if (vr) msg.videoRect = vr;
    post(msg);
  }, 250);

  window.__vd = {
    start: function (target, wantedTrack) { start(target, wantedTrack); return true; },
    stop: function () {
      token++;
      desiredMode = 'none';
      desiredMuted = false;
      desiredVolume = 1;
      release(false);
      var v = video();
      if (v) { v.muted = false; v.volume = 1; v.playbackRate = 1; }
      return true;
    },
    setMuted: function (m) {
      desiredMode = 'muted';
      desiredMuted = !!m;
      var v = video();
      if (v) v.muted = desiredMuted;
      return true;
    },
    // Android WebView honours volume (iOS ignores it, so iOS uses setMuted)
    setVolume: function (x) {
      desiredMode = 'volume';
      desiredVolume = Math.max(0, Math.min(1, x));
      var v = video();
      if (v) { v.muted = false; v.volume = desiredVolume; }
      return true;
    },
    reassertDuck: function () {
      applyDuck(video());
      return true;
    },
    setRate: function (r) { var v = video(); if (v) v.playbackRate = r; return true; },
    // Transport for the app's own fullscreen controls (same functions as YouTube's player bar)
    play: function () { var v = video(); if (v) { try { var p = v.play(); if (p && p.catch) p.catch(function () {}); } catch (e) {} } return true; },
    pause: function () { var v = video(); if (v) v.pause(); return true; },
    togglePlay: function () { var v = video(); if (!v) return false; if (v.paused) { try { var p = v.play(); if (p && p.catch) p.catch(function () {}); } catch (e) {} } else { v.pause(); } return true; },
    seekBy: function (s) { var v = video(); if (v) { var d = isFinite(v.duration) ? v.duration : 1e9; v.currentTime = Math.max(0, Math.min(d - 0.2, (v.currentTime || 0) + s)); } return true; },
    seekTo: function (t) { var v = video(); if (v) { var d = isFinite(v.duration) ? v.duration : 1e9; v.currentTime = Math.max(0, Math.min(d - 0.2, t)); } return true; },
    qualities: function () { try { var p = document.getElementById('movie_player'); return (p && p.getAvailableQualityLevels) ? p.getAvailableQualityLevels() : []; } catch (e) { return []; } },
    setQuality: function (q) { try { var p = document.getElementById('movie_player'); if (p) { if (p.setPlaybackQualityRange) p.setPlaybackQualityRange(q, q); if (p.setPlaybackQuality) p.setPlaybackQuality(q); } } catch (e) {} return true; },
    hideCaptions: function () { hideCaptions(); return true; },
  };
  post({ type: 'ready' });
})();
