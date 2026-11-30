// Injected at document start in ALL frames (iOS WKWebView & Android WebView).
// Routes every fullscreen request (video webkitEnterFullscreen, Element requestFullscreen,
// YouTube's fullscreen button, double-tap/F shortcut, and webkitbeginfullscreen fallback)
// to the native app's own fullscreen (landscape, video fills screen, captions, orb).
(function () {
  if (window.__vdFsHook) return;
  window.__vdFsHook = true;
  window.__vdAppFullscreen = false;

  var isYouTube = /(^|\.)youtube\.com$|(^|\.)youtube-nocookie\.com$/i.test(location.hostname || '');

  function postFS(msg) {
    var sent = false;
    try {
      if (window.webkit && window.webkit.messageHandlers) {
        if (window.webkit.messageHandlers.vd) {
          window.webkit.messageHandlers.vd.postMessage(msg);
          sent = true;
        }
        if (window.webkit.messageHandlers.vdweb) {
          window.webkit.messageHandlers.vdweb.postMessage(msg);
          sent = true;
        }
      }
    } catch (e) {}
    if (!sent) {
      try {
        if (window.top && window.top !== window) {
          window.top.postMessage({ __vdFsForward: msg }, '*');
        }
      } catch (e) {}
    }
  }

  // Forward iframe fullscreen requests up to top frame if needed
  window.addEventListener('message', function (ev) {
    var d = ev && ev.data;
    if (d && d.__vdFsForward) {
      postFS(d.__vdFsForward);
    } else if (d && d.__vdFsStateCmd) {
      applyAppFullscreenCSS(!!d.on);
    }
  });

  // Deduplicate rapid fullscreen triggers (e.g., button click + requestFullscreen in same gesture)
  var lastTriggerMs = 0;
  function requestAppFullscreen(enter, source, toggle) {
    var now = Date.now();
    if (now - lastTriggerMs < 220) return;
    lastTriggerMs = now;
    if (toggle) {
      postFS({ type: 'fullscreen', toggle: true, source: source || 'toggle' });
    } else {
      postFS({ type: 'fullscreen', enter: !!enter, source: source || 'api' });
    }
  }

  // Ensure every <video> plays inline so iOS WebKit does not auto-launch native AVKit fullscreen
  function enforceInline(v) {
    if (!v || v.tagName !== 'VIDEO') return;
    try {
      v.playsInline = true;
      if (!v.hasAttribute('playsinline')) v.setAttribute('playsinline', '');
      if (!v.hasAttribute('webkit-playsinline')) v.setAttribute('webkit-playsinline', '');
    } catch (e) {}
  }

  function scanVideos() {
    try {
      var vids = document.querySelectorAll('video');
      for (var i = 0; i < vids.length; i++) enforceInline(vids[i]);
    } catch (e) {}
  }

  // 1. Override HTMLVideoElement fullscreen methods
  try {
    var vidProto = window.HTMLVideoElement && window.HTMLVideoElement.prototype;
    if (vidProto) {
      var enterFn = function () {
        enforceInline(this);
        requestAppFullscreen(true, 'video-webkit', false);
      };
      try {
        Object.defineProperty(vidProto, 'webkitEnterFullscreen', {
          configurable: true, writable: true, value: enterFn
        });
      } catch (e) { vidProto.webkitEnterFullscreen = enterFn; }
      try {
        Object.defineProperty(vidProto, 'webkitEnterFullScreen', {
          configurable: true, writable: true, value: enterFn
        });
      } catch (e) { vidProto.webkitEnterFullScreen = enterFn; }

      var origSetMode = vidProto.webkitSetPresentationMode;
      if (typeof origSetMode === 'function') {
        try {
          Object.defineProperty(vidProto, 'webkitSetPresentationMode', {
            configurable: true, writable: true,
            value: function (mode) {
              if (mode === 'fullscreen') {
                enforceInline(this);
                requestAppFullscreen(true, 'video-presentation', false);
                return;
              }
              return origSetMode.apply(this, arguments);
            }
          });
        } catch (e) {}
      }
    }
  } catch (e) {}

  // 2. Override Element.prototype.requestFullscreen & prefixed variants
  try {
    var elProto = window.Element && window.Element.prototype;
    if (elProto) {
      var reqFn = function () {
        requestAppFullscreen(true, 'element-request', false);
        return Promise.resolve();
      };
      ['requestFullscreen', 'webkitRequestFullscreen', 'webkitRequestFullScreen', 'mozRequestFullScreen', 'msRequestFullscreen'].forEach(function (name) {
        if (name in elProto || name === 'requestFullscreen' || name === 'webkitRequestFullscreen') {
          try {
            Object.defineProperty(elProto, name, {
              configurable: true, writable: true, value: reqFn
            });
          } catch (e) {
            try { elProto[name] = reqFn; } catch (e2) {}
          }
        }
      });
    }
  } catch (e) {}

  // 3. Override Document.prototype.exitFullscreen & prefixed variants
  try {
    var docProto = window.Document && window.Document.prototype;
    if (docProto) {
      var origExit = docProto.exitFullscreen;
      var origWebkitExit = docProto.webkitExitFullscreen;
      var origWebkitCancel = docProto.webkitCancelFullScreen;
      var exitFn = function () {
        if (window.__vdAppFullscreen) {
          requestAppFullscreen(false, 'doc-exit', false);
          return Promise.resolve();
        }
        try {
          if (origExit) return origExit.apply(this, arguments);
          if (origWebkitExit) return origWebkitExit.apply(this, arguments);
          if (origWebkitCancel) return origWebkitCancel.apply(this, arguments);
        } catch (e) {}
        return Promise.resolve();
      };
      ['exitFullscreen', 'webkitExitFullscreen', 'webkitCancelFullScreen'].forEach(function (name) {
        try {
          Object.defineProperty(docProto, name, {
            configurable: true, writable: true, value: exitFn
          });
        } catch (e) {}
      });
    }
  } catch (e) {}

  // 4. Fallback: if iOS still fires webkitbeginfullscreen on a <video>, immediately exit native
  //    AVKit fullscreen and enter app fullscreen!
  function onWebkitBeginFS(e) {
    var v = e && e.target;
    try { if (e && e.preventDefault) e.preventDefault(); } catch (err) {}
    try { if (e && e.stopImmediatePropagation) e.stopImmediatePropagation(); } catch (err) {}
    try { if (v && typeof v.webkitExitFullscreen === 'function') v.webkitExitFullscreen(); } catch (err) {}
    try { if (v && typeof v.webkitExitFullScreen === 'function') v.webkitExitFullScreen(); } catch (err) {}
    setTimeout(function () {
      try {
        if (v && v.webkitDisplayingFullscreen && typeof v.webkitExitFullscreen === 'function') {
          v.webkitExitFullscreen();
        }
      } catch (err) {}
    }, 60);
    requestAppFullscreen(true, 'webkitbeginfullscreen-fallback', false);
  }

  function onWebkitEndFS() {
    postFS({ type: 'nativeFullscreenEnded' });
  }

  document.addEventListener('webkitbeginfullscreen', onWebkitBeginFS, true);
  window.addEventListener('webkitbeginfullscreen', onWebkitBeginFS, true);
  document.addEventListener('webkitendfullscreen', onWebkitEndFS, true);
  window.addEventListener('webkitendfullscreen', onWebkitEndFS, true);

  // 5. Intercept YouTube's own fullscreen button, fullscreen icons, double-tap & 'f' key
  var fsBtnSelector = [
    '.ytp-fullscreen-button',
    '.fullscreen-icon',
    '.ytm-fullscreen-button',
    'button[aria-label*="Full screen" i]',
    'button[aria-label*="Exit full screen" i]',
    'button[aria-label*="fullscreen" i]',
    'button[title*="Full screen" i]',
    '[data-tooltip-target-id*="fullscreen" i]'
  ].join(',');

  function isFullscreenButton(target) {
    if (!target || !target.closest) return false;
    try {
      if (target.closest(fsBtnSelector)) return true;
      var btn = target.closest('button, [role="button"]');
      if (btn) {
        var lbl = (btn.getAttribute('aria-label') || btn.getAttribute('title') || '').toLowerCase();
        if (lbl.indexOf('full screen') >= 0 || lbl.indexOf('fullscreen') >= 0 || lbl.indexOf('पूर्ण स्क्रीन') >= 0) {
          return true;
        }
        // m.youtube.com icon-button SVG path check (player control bar bottom-right)
        if (isYouTube && btn.classList && btn.classList.contains('icon-button')) {
          var cls = String(btn.className || '');
          if (cls.indexOf('fullscreen') >= 0) return true;
        }
      }
    } catch (e) {}
    return false;
  }

  document.addEventListener('click', function (e) {
    if (isFullscreenButton(e.target)) {
      e.preventDefault();
      e.stopPropagation();
      e.stopImmediatePropagation();
      requestAppFullscreen(true, 'fs-button', true);
    }
  }, true);

  // Double-tap / double-click on YouTube player center toggles app fullscreen
  // (leaving left 35% and right 35% free for YouTube's ±10s double-tap seek!)
  var lastCenterTapMs = 0;
  var lastCenterTapX = 0;
  var lastCenterTapY = 0;
  document.addEventListener('touchend', function (e) {
    if (!isYouTube) return;
    if (!e.changedTouches || e.changedTouches.length !== 1) return;
    var t = e.changedTouches[0];
    if (isFullscreenButton(e.target)) {
      e.preventDefault();
      e.stopPropagation();
      e.stopImmediatePropagation();
      requestAppFullscreen(true, 'fs-button-touch', true);
      return;
    }
    var target = e.target;
    if (!target || !target.closest) return;
    if (target.closest('button, a, input, .player-controls-content button, .ytp-chrome-bottom')) return;
    var v = document.querySelector('video');
    if (!v) return;
    var r = v.getBoundingClientRect();
    if (r.width < 80 || r.height < 60) return;
    if (t.clientX < r.left || t.clientX > r.right || t.clientY < r.top || t.clientY > r.bottom) return;
    var relX = (t.clientX - r.left) / r.width;
    // Center band (35%..65%) double-tap toggles fullscreen without interfering with ±10s seek zones
    if (relX >= 0.35 && relX <= 0.65) {
      var now = Date.now();
      var dist = Math.hypot(t.clientX - lastCenterTapX, t.clientY - lastCenterTapY);
      if (now - lastCenterTapMs < 320 && dist < 44) {
        lastCenterTapMs = 0;
        e.preventDefault();
        e.stopPropagation();
        requestAppFullscreen(true, 'yt-double-tap', true);
        return;
      }
      lastCenterTapMs = now;
      lastCenterTapX = t.clientX;
      lastCenterTapY = t.clientY;
    }
  }, true);

  document.addEventListener('dblclick', function (e) {
    if (!isYouTube) return;
    var target = e.target;
    if (!target || !target.closest) return;
    if (target.closest('button, a, input')) return;
    if (target.tagName === 'VIDEO' || target.closest('#movie_player, .html5-video-player, ytm-player')) {
      var v = document.querySelector('video');
      if (v) {
        var r = v.getBoundingClientRect();
        if (r.width > 80) {
          var relX = (e.clientX - r.left) / r.width;
          if (relX >= 0.30 && relX <= 0.70) {
            e.preventDefault();
            e.stopPropagation();
            requestAppFullscreen(true, 'yt-dblclick', true);
          }
        }
      }
    }
  }, true);

  document.addEventListener('keydown', function (e) {
    if (e.key === 'f' || e.key === 'F') {
      var tag = (e.target && e.target.tagName || '').toLowerCase();
      if (tag === 'input' || tag === 'textarea' || (e.target && e.target.isContentEditable)) return;
      if (document.querySelector('video')) {
        e.preventDefault();
        e.stopPropagation();
        requestAppFullscreen(true, 'key-f', true);
      }
    }
  }, true);

  // Enforce playsinline when videos are played or added
  document.addEventListener('play', function (e) {
    if (e && e.target && e.target.tagName === 'VIDEO') enforceInline(e.target);
  }, true);
  document.addEventListener('loadedmetadata', function (e) {
    if (e && e.target && e.target.tagName === 'VIDEO') enforceInline(e.target);
  }, true);

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', scanVideos, { once: true });
  } else {
    scanVideos();
  }

  // 6. App-controlled fullscreen CSS layout (fills viewport cleanly on m.youtube.com & web sites)
  function ensureFSStyle() {
    if (document.getElementById('vd-app-fs-style')) return;
    var st = document.createElement('style');
    st.id = 'vd-app-fs-style';
    if (isYouTube) {
      st.textContent = [
        'html.vd-app-fs, html.vd-app-fs body { overflow:hidden!important; background:#000!important; margin:0!important; padding:0!important; height:100vh!important; width:100vw!important; }',
        'html.vd-app-fs ytm-mobile-topbar-renderer, html.vd-app-fs #header-bar, html.vd-app-fs ytm-pivot-bar-renderer, html.vd-app-fs .watch-below-the-player, html.vd-app-fs ytm-watch-metadata, html.vd-app-fs ytm-item-section-renderer, html.vd-app-fs ytm-single-column-watch-next-results-renderer > :not(.player-container):not(#player-container-id) { display:none!important; }',
        'html.vd-app-fs #player-container-id, html.vd-app-fs .player-container, html.vd-app-fs ytm-player, html.vd-app-fs #movie_player, html.vd-app-fs .html5-video-player { position:fixed!important; inset:0!important; top:0!important; left:0!important; right:0!important; bottom:0!important; width:100vw!important; height:100vh!important; max-width:100vw!important; max-height:100vh!important; z-index:99999!important; background:#000!important; margin:0!important; padding:0!important; }',
        'html.vd-app-fs .html5-video-container { position:absolute!important; inset:0!important; width:100%!important; height:100%!important; }',
        'html.vd-app-fs #movie_player video, html.vd-app-fs .html5-video-player video, html.vd-app-fs ytm-player video { position:absolute!important; inset:0!important; top:0!important; left:0!important; width:100%!important; height:100%!important; max-width:100%!important; max-height:100%!important; object-fit:contain!important; }',
        // The app draws its own YouTube-style controls in fullscreen, so hide YouTube's (they would sit under the app layer
        // and could not be tapped). Ad UI (Skip button) lives in .video-ads and is NOT hidden.
        'html.vd-app-fs #player-control-container, html.vd-app-fs ytm-custom-control, html.vd-app-fs .player-controls-background-container, html.vd-app-fs .ytp-chrome-bottom, html.vd-app-fs .ytp-chrome-top, html.vd-app-fs .ytp-gradient-bottom, html.vd-app-fs .ytp-gradient-top { display:none!important; }'
      ].join('\n');
    } else {
      st.textContent = [
        'html.vd-app-fs, html.vd-app-fs body { overflow:hidden!important; background:#000!important; }',
        'html.vd-app-fs .vd-fs-video { position:fixed!important; inset:0!important; top:0!important; left:0!important; width:100vw!important; height:100vh!important; max-width:100vw!important; max-height:100vh!important; z-index:2147483640!important; background:#000!important; object-fit:contain!important; }'
      ].join('\n');
    }
    (document.head || document.documentElement).appendChild(st);
  }

  function applyAppFullscreenCSS(on) {
    window.__vdAppFullscreen = !!on;
    ensureFSStyle();
    var root = document.documentElement;
    if (!root) return;
    if (on) {
      root.classList.add('vd-app-fs');
      if (!isYouTube) {
        var v = (window.__vdMain && window.__vdMain()) || document.querySelector('video');
        if (v) {
          enforceInline(v);
          v.classList.add('vd-fs-video');
        }
      } else {
        scanVideos();
      }
      // Hide JS overlay orb if present — native SwiftUI/Compose orb is on top
      var jsPanel = document.getElementById('vd-panel');
      if (jsPanel) jsPanel.style.display = 'none';
      var jsCap = document.getElementById('vd-fs-caption');
      if (jsCap) jsCap.style.display = 'none';
    } else {
      root.classList.remove('vd-app-fs');
      try {
        document.querySelectorAll('.vd-fs-video').forEach(function (el) { el.classList.remove('vd-fs-video'); });
      } catch (e) {}
    }
    try { window.dispatchEvent(new Event('resize')); } catch (e) {}
    setTimeout(function () { try { window.dispatchEvent(new Event('resize')); } catch (e) {} }, 120);
    setTimeout(function () { try { window.dispatchEvent(new Event('resize')); } catch (e) {} }, 320);
  }

  window.__vdSetAppFullscreen = function (on) {
    applyAppFullscreenCSS(!!on);
    for (var i = 0; i < window.frames.length; i++) {
      try { window.frames[i].postMessage({ __vdFsStateCmd: true, on: !!on }, '*'); } catch (e) {}
    }
    return true;
  };
})();
