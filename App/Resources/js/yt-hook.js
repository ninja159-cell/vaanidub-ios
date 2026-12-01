// Injected at document start into m.youtube.com: remembers every caption file the player
// downloads (/api/timedtext, with the player's own access token), so VaaniDub can re-ask
// YouTube for the same captions translated into the dub language.
(function () {
  if (window.__vdHook) return;
  window.__vdHook = true;
  window.__vdCaps = [];

  function keep(url, body) {
    try {
      if (!url || String(url).indexOf('/api/timedtext') < 0 || !body || body.length < 20) return;
      var u = new URL(String(url), location.href).toString();
      window.__vdCaps.push({ url: u, body: body });
      if (window.__vdCaps.length > 16) window.__vdCaps.shift();
    } catch (e) {}
  }

  var origFetch = window.fetch;
  if (origFetch) {
    window.fetch = function (input, init) {
      var url = typeof input === 'string' ? input : input && input.url;
      var p = origFetch.apply(this, arguments);
      if (url && String(url).indexOf('/api/timedtext') >= 0) {
        p.then(function (r) { return r.clone().text(); }).then(function (b) { keep(url, b); }).catch(function () {});
      }
      return p;
    };
  }

  // Safety net: the browser's own resource list sees every caption request, even ones made with a
  // fetch reference the player grabbed before this hook (or from a worker). Re-ask for the same
  // URL (it carries the player's token) and keep the answer like a hooked one.
  var asked = {};
  function seen(url) {
    try {
      if (!url || url.indexOf('/api/timedtext') < 0 || asked[url]) return;
      for (var i = 0; i < window.__vdCaps.length; i++) if (window.__vdCaps[i].url === url) return;
      asked[url] = true;
      (origFetch || fetch).call(window, url, { credentials: 'include' })
        .then(function (r) { return r.ok ? r.text() : ''; })
        .then(function (b) { keep(url, b); }).catch(function () {});
    } catch (e) {}
  }
  window.__vdScanPerf = function () {
    try { performance.getEntriesByType('resource').forEach(function (e) { seen(e.name); }); } catch (e) {}
  };
  try { performance.setResourceTimingBufferSize(4000); } catch (e) {}
  try {
    new PerformanceObserver(function (list) { list.getEntries().forEach(function (e) { seen(e.name); }); })
      .observe({ type: 'resource', buffered: true });
  } catch (e) {}

  var open = XMLHttpRequest.prototype.open;
  var send = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function (m, u) {
    this.__vdUrl = u;
    return open.apply(this, arguments);
  };
  XMLHttpRequest.prototype.send = function () {
    var xhr = this;
    if (xhr.__vdUrl && String(xhr.__vdUrl).indexOf('/api/timedtext') >= 0) {
      xhr.addEventListener('load', function () {
        try {
          var body = '';
          if (!xhr.responseType || xhr.responseType === 'text') body = xhr.responseText;
          else if (xhr.responseType === 'json') body = JSON.stringify(xhr.response);
          else if (xhr.responseType === 'arraybuffer') body = new TextDecoder().decode(xhr.response);
          keep(xhr.__vdUrl, body);
        } catch (e) {}
      });
    }
    return send.apply(this, arguments);
  };
})();
