// Injected into websites (main frame + iframes): finds the ONE video the person is actually watching
// (or the exact video they tapped via tap-to-pick), captures direct file URLs + HLS (.m3u8) stream URLs,
// and coordinates across cross-origin iframes via postMessage.
(function () {
  if (window.__vdFind) return;
  window.__vdFind = true;

  var isTop = false;
  try { isTop = (window === window.top); } catch (e) { isTop = false; }
  var frameId = Math.random().toString(36).slice(2, 10);
  var post = function (m) {
    try { window.webkit.messageHandlers.vdweb.postMessage(m); } catch (e) {}
  };

  // Sniff media requests (.m3u8, .mp4, .mkv, .webm, .mov, .m4v, .avi, .flv) in case <video> uses blob: MSE.
  var seenMedia = [];
  var mediaRe = /\.(m3u8|mp4|mkv|webm|mov|m4v|avi|flv|wmv)(\?|#|$)/i;
  function noteUrl(raw) {
    if (!raw || typeof raw !== 'string') return;
    try {
      var u = new URL(raw, location.href).href;
      if (!/^https?:/i.test(u)) return;
      if (mediaRe.test(u) && seenMedia.indexOf(u) < 0) {
        seenMedia.unshift(u);
        if (seenMedia.length > 12) seenMedia.pop();
      }
    } catch (e) {}
  }

  try {
    var origFetch = window.fetch;
    if (origFetch) {
      window.fetch = function () {
        try {
          var a0 = arguments[0];
          noteUrl(typeof a0 === 'string' ? a0 : (a0 && a0.url));
        } catch (e) {}
        return origFetch.apply(this, arguments);
      };
    }
  } catch (e) {}

  try {
    var origOpen = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function (method, url) {
      try { noteUrl(typeof url === 'string' ? url : String(url || '')); } catch (e) {}
      return origOpen.apply(this, arguments);
    };
  } catch (e) {}

  function rect(v) {
    try { return v.getBoundingClientRect(); }
    catch (e) { return { width: 0, height: 0, top: 0, left: 0, bottom: 0, right: 0 }; }
  }
  function onScreenArea(v) {
    var r = rect(v), vw = window.innerWidth || 1, vh = window.innerHeight || 1;
    var x = Math.max(0, Math.min(r.right, vw) - Math.max(r.left, 0));
    var y = Math.max(0, Math.min(r.bottom, vh) - Math.max(r.top, 0));
    return x * y;
  }

  function score(v) {
    var r = rect(v);
    if (r.width * r.height < 100) return -1;
    var s = onScreenArea(v);
    if (!v.paused && !v.ended) s += 3e6;
    if ((v.duration || 0) > 45) s += 6e5;
    if (v.muted && v.autoplay) s -= 4e5;
    return s;
  }

  window.__vdMain = function () {
    var p = window.__vdPicked;
    if (p && document.contains(p)) return p;
    var best = null, bs = -1;
    document.querySelectorAll('video').forEach(function (v) {
      var sc = score(v);
      if (sc > bs) { bs = sc; best = v; }
    });
    return best;
  };

  function gatherUrls(v) {
    var out = [];
    function add(s) {
      if (!s || /^blob:|^mediasource:|^data:/i.test(s)) return;
      try {
        var abs = new URL(s, location.href).href;
        if (/^https?:/i.test(abs) && out.indexOf(abs) < 0) out.push(abs);
      } catch (e) {}
    }
    if (v) {
      add(v.currentSrc);
      add(v.src);
      add(v.getAttribute && v.getAttribute('data-src'));
      v.querySelectorAll('source').forEach(function (s) {
        add(s.src || (s.getAttribute && s.getAttribute('src')));
      });
    }
    // Include sniffed HLS (.m3u8) or direct media streams from network hooks if <video> uses blob: MSE
    for (var i = 0; i < seenMedia.length; i++) add(seenMedia[i]);
    if (!out.length) {
      var og = document.querySelector('meta[property="og:video:secure_url"], meta[property="og:video:url"], meta[property="og:video"]');
      if (og && og.content && mediaRe.test(og.content)) add(og.content);
    }
    return out;
  }

  function flashPicked(v) {
    if (!v) return;
    try {
      var prev = v.style.outline;
      var prevOff = v.style.outlineOffset;
      v.style.outline = '3px solid #21c7a8';
      v.style.outlineOffset = '-3px';
      setTimeout(function () {
        try { v.style.outline = prev; v.style.outlineOffset = prevOff; } catch (e) {}
      }, 1600);
    } catch (e) {}
  }

  var last = '';
  var hadVideos = false;
  function scan(force) {
    var count = document.querySelectorAll('video').length;
    // Prevent empty background/ad iframes from overwriting the real video frame's state
    if (!isTop && count === 0 && !hadVideos && !force) return;
    if (count > 0) hadVideos = true;

    var main = window.__vdMain();
    var urls = main ? gatherUrls(main) : (isTop ? gatherUrls(null) : []);
    var rawSrc = main ? String(main.currentSrc || main.src || '') : '';
    var isBlob = /^blob:/i.test(rawSrc);
    var blob = !!(main && !urls.length);
    var picked = !!(window.__vdPicked && document.contains(window.__vdPicked));
    var key = JSON.stringify([urls, blob, isBlob, count, picked]);
    if (force || key !== last) {
      last = key;
      post({
        type: 'videos',
        frame: frameId,
        isTop: isTop,
        urls: urls,
        blob: blob,
        hasBlobUrl: isBlob,
        count: count,
        picked: picked,
        page: location.href,
        title: isTop ? document.title : ''
      });
    }
  }

  function broadcastFrames(msg) {
    for (var i = 0; i < window.frames.length; i++) {
      try { window.frames[i].postMessage(msg, '*'); } catch (e) {}
    }
  }

  // Tap-to-pick: works across both main document and nested cross-origin iframes.
  var overlay = null;
  function nearestVideo(x, y) {
    var el = document.elementFromPoint(x, y);
    if (el && el.tagName === 'VIDEO') return el;
    if (el) {
      var inside = el.querySelector && el.querySelector('video');
      if (inside) return inside;
      var parentVid = el.closest && el.closest('div,section,article,figure');
      if (parentVid) {
        var pv = parentVid.querySelector('video');
        if (pv) return pv;
      }
    }
    var best = null, bd = 1e15;
    document.querySelectorAll('video').forEach(function (v) {
      var r = rect(v);
      if (r.width * r.height < 100) return;
      var cx = r.left + r.width / 2, cy = r.top + r.height / 2;
      var d = (cx - x) * (cx - x) + (cy - y) * (cy - y);
      if (d < bd) { bd = d; best = v; }
    });
    return best;
  }

  function pickAtPoint(x, y) {
    var hit = document.elementFromPoint(x, y);
    if (hit && hit.tagName === 'IFRAME' && hit.contentWindow) {
      var ir = rect(hit);
      try {
        hit.contentWindow.postMessage({ __vdFindCmd: 'pickAt', x: x - ir.left, y: y - ir.top }, '*');
        return;
      } catch (e) {}
    }
    var v = nearestVideo(x, y);
    if (v) {
      window.__vdPicked = v;
      flashPicked(v);
      scan(true);
      post({ type: 'picked', ok: true, frame: frameId, urls: gatherUrls(v) });
    } else {
      post({ type: 'picked', ok: false, frame: frameId });
    }
  }

  function pickMode(on) {
    if (on && !overlay) {
      overlay = document.createElement('div');
      overlay.style.cssText = 'position:fixed;inset:0;z-index:2147483647;background:rgba(3,33,35,.42);backdrop-filter:blur(1px);cursor:crosshair;display:flex;flex-direction:column;align-items:center;padding-top:16px';
      var hint = document.createElement('div');
      hint.textContent = 'जिस वीडियो को चुनना है उस पर टैप करें';
      hint.style.cssText = 'background:#062021ee;border:1.5px solid #21c7a8;border-radius:999px;padding:8px 16px;color:#fff;font:600 14px -apple-system,sans-serif;box-shadow:0 4px 14px #0009';
      overlay.appendChild(hint);
      overlay.addEventListener('click', function (e) {
        e.preventDefault();
        e.stopPropagation();
        overlay.style.display = 'none';
        broadcastFrames({ __vdFindCmd: 'clearPick' });
        window.__vdPicked = null;
        pickAtPoint(e.clientX, e.clientY);
      }, true);
      document.documentElement.appendChild(overlay);
    }
    if (overlay) overlay.style.display = on ? 'flex' : 'none';
  }

  // Attempt to read a real in-memory Blob URL (e.g. createObjectURL(File/Blob)) if not MSE.
  async function tryExtractBlob() {
    var v = window.__vdMain && window.__vdMain();
    if (!v) return false;
    var u = v.currentSrc || v.src || '';
    if (!/^blob:/i.test(u)) return false;
    try {
      var resp = await fetch(u);
      if (!resp || !resp.ok) throw new Error('not-fetchable');
      var blob = await resp.blob();
      if (!blob || blob.size <= 0 || blob.size > 120 * 1024 * 1024) {
        post({ type: 'blobfail', reason: blob && blob.size > 120 * 1024 * 1024 ? 'too-large' : 'empty' });
        return true;
      }
      var buf = await blob.arrayBuffer();
      var bytes = new Uint8Array(buf);
      var chunk = 0x8000;
      var parts = [];
      for (var i = 0; i < bytes.length; i += chunk) {
        parts.push(String.fromCharCode.apply(null, bytes.subarray(i, i + chunk)));
      }
      post({
        type: 'blobfile',
        mime: blob.type || 'video/mp4',
        data: btoa(parts.join('')),
        title: document.title || 'video'
      });
      return true;
    } catch (e) {
      post({ type: 'blobfail', reason: 'mse' });
      return true;
    }
  }

  window.addEventListener('message', function (ev) {
    var d = ev && ev.data;
    if (!d || !d.__vdFindCmd) return;
    if (d.__vdFindCmd === 'pickAt') {
      pickAtPoint(d.x || 0, d.y || 0);
    } else if (d.__vdFindCmd === 'clearPick') {
      window.__vdPicked = null;
      pickMode(false);
      scan(true);
      broadcastFrames(d);
    } else if (d.__vdFindCmd === 'rescan') {
      scan(true);
      broadcastFrames(d);
    } else if (d.__vdFindCmd === 'extractBlob') {
      tryExtractBlob();
      broadcastFrames(d);
    }
  });

  window.__vdPick = function () { pickMode(true); return true; };
  window.__vdClearPick = function () {
    window.__vdPicked = null;
    pickMode(false);
    scan(true);
    broadcastFrames({ __vdFindCmd: 'clearPick' });
    return true;
  };
  window.__vdRescan = function () {
    scan(true);
    broadcastFrames({ __vdFindCmd: 'rescan' });
    return true;
  };
  window.__vdExtractBlob = function () {
    tryExtractBlob();
    broadcastFrames({ __vdFindCmd: 'extractBlob' });
    return true;
  };

  setInterval(function () { scan(false); }, 1000);
  scan(false);
})();
