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
