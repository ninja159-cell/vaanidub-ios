// Injected into other websites: reports videos that have a real (downloadable) file address,
// so VaaniDub can download and dub them.
(function () {
  if (window.__vdFind) return;
  window.__vdFind = true;
  var post = function (m) { try { window.webkit.messageHandlers.vdweb.postMessage(m); } catch (e) {} };
  var last = '';
  function scan() {
    var found = [], blob = false;
    var vids = document.querySelectorAll('video');
    for (var i = 0; i < vids.length; i++) {
      var v = vids[i];
      var srcs = [v.currentSrc, v.src];
      var ss = v.querySelectorAll('source');
      for (var j = 0; j < ss.length; j++) srcs.push(ss[j].src);
      for (var k = 0; k < srcs.length; k++) {
        var s = srcs[k];
        if (!s) continue;
        if (/^blob:|^mediasource:/i.test(s)) { blob = true; continue; }
        if (/^https?:/i.test(s) && found.indexOf(s) < 0) found.push(s);
      }
    }
    var key = JSON.stringify([found, blob, vids.length]);
    if (key !== last) { last = key; post({ type: 'videos', urls: found, blob: blob, count: vids.length, page: location.href, title: document.title }); }
  }
  setInterval(scan, 1500);
  scan();
})();
