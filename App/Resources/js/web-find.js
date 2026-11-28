// Injected into other websites: finds the ONE video the person is actually watching (the big one in
// focus, not an autoplay ad or a thumbnail further down), and reports its downloadable file address
// if it has one. The person can also tap to pick a specific video. web-capture.js dubs the same
// chosen video live when it has no direct file (blob/MSE stream).
(function () {
  if (window.__vdFind) return;
  window.__vdFind = true;
  var post = function (m) { try { window.webkit.messageHandlers.vdweb.postMessage(m); } catch (e) {} };

  function rect(v) { try { return v.getBoundingClientRect(); } catch (e) { return { width: 0, height: 0, top: 0, left: 0, bottom: 0, right: 0 }; } }
  function onScreenArea(v) {
    var r = rect(v), vw = window.innerWidth, vh = window.innerHeight;
    var x = Math.max(0, Math.min(r.right, vw) - Math.max(r.left, 0));
    var y = Math.max(0, Math.min(r.bottom, vh) - Math.max(r.top, 0));
    return x * y;
  }
  // How likely this video is the main one the person is watching.
  function score(v) {
    var r = rect(v);
    if (r.width * r.height < 100) return -1;        // hidden / 1px trackers
    var s = onScreenArea(v);                        // mostly: how big it is on screen right now
    if (!v.paused && !v.ended) s += 3e6;            // the one actually playing wins
    if ((v.duration || 0) > 45) s += 6e5;          // ads are short; real videos are longer
    if (v.muted && v.autoplay) s -= 4e5;           // muted autoplay is usually an ad
    return s;
  }
  // The video the app should act on: the person's pick if they tapped one, else the best-scored.
  window.__vdMain = function () {
    var p = window.__vdPicked;
    if (p && document.contains(p)) return p;
    var best = null, bs = -1;
    document.querySelectorAll('video').forEach(function (v) { var sc = score(v); if (sc > bs) { bs = sc; best = v; } });
    return best;
  };

  function directUrls(v) {
    if (!v) return [];
    var out = [], srcs = [v.currentSrc, v.src];
    v.querySelectorAll('source').forEach(function (s) { srcs.push(s.src); });
    srcs.forEach(function (s) {
      if (!s || /^blob:|^mediasource:/i.test(s)) return;
      if (/^https?:/i.test(s) && out.indexOf(s) < 0) out.push(s);
    });
    return out;
  }

  var last = '';
  function scan() {
    var count = document.querySelectorAll('video').length;
    var main = window.__vdMain();
    var urls = directUrls(main);
    var blob = !!(main && !urls.length);            // a focused video with no direct file = stream → live dub
    var picked = !!(window.__vdPicked && document.contains(window.__vdPicked));
    var key = JSON.stringify([urls, blob, count, picked]);
    if (key !== last) {
      last = key;
      post({ type: 'videos', urls: urls, blob: blob, count: count, picked: picked, page: location.href, title: document.title });
    }
  }

  // Tap-to-pick: an overlay turns the next tap into "use THIS video".
  var overlay = null;
  function nearestVideo(x, y) {
    var el = document.elementFromPoint(x, y);
    if (el && el.tagName === 'VIDEO') return el;
    var best = null, bd = 1e15;
    document.querySelectorAll('video').forEach(function (v) {
      var r = v.getBoundingClientRect(); if (r.width * r.height < 100) return;
      var cx = r.left + r.width / 2, cy = r.top + r.height / 2, d = (cx - x) * (cx - x) + (cy - y) * (cy - y);
      if (d < bd) { bd = d; best = v; }
    });
    return best;
  }
  function pickMode(on) {
    if (on && !overlay) {
      overlay = document.createElement('div');
      overlay.style.cssText = 'position:fixed;inset:0;z-index:2147483647;background:rgba(0,0,0,.28);cursor:crosshair';
      var hint = document.createElement('div');
      hint.textContent = 'जिस वीडियो को डब करना है उस पर टैप करें';
      hint.style.cssText = 'position:fixed;left:0;right:0;top:12px;text-align:center;color:#fff;font:600 15px sans-serif;text-shadow:0 1px 3px #000';
      overlay.appendChild(hint);
      overlay.addEventListener('click', function (e) {
        e.preventDefault(); e.stopPropagation();
        overlay.style.display = 'none';
        var v = nearestVideo(e.clientX, e.clientY);
        overlay.style.display = 'none';
        if (v) { window.__vdPicked = v; post({ type: 'picked', ok: true }); scan(); }
        else post({ type: 'picked', ok: false });
      }, true);
      document.documentElement.appendChild(overlay);
    }
    if (overlay) overlay.style.display = on ? '' : 'none';
  }
  window.__vdPick = function () { pickMode(true); return true; };
  window.__vdClearPick = function () { window.__vdPicked = null; pickMode(false); scan(); return true; };

  setInterval(scan, 1200);
  scan();
})();
