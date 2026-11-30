// Parse YouTube caption payloads (json3 / srv3 / legacy XML) and group them into
// speakable chunks. Pure functions — unit tested in test/captions.test.js.
'use strict';

function decodeEntities(s) {
  return s
    .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(+n))
    .replace(/&#x([0-9a-f]+);/gi, (_, n) => String.fromCodePoint(parseInt(n, 16)))
    .replace(/&quot;/g, '"').replace(/&#39;|&apos;/g, "'")
    .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&');
}

function clean(s) {
  return s.replace(/\s+/g, ' ').trim();
}

function finishCues(cues) {
  cues = cues.filter((c) => c.text && c.end >= c.start).sort((a, b) => a.start - b.start);
  for (let i = 0; i < cues.length; i++) {
    const next = cues[i + 1];
    if (cues[i].end <= cues[i].start) cues[i].end = cues[i].start + 2;
    if (next && cues[i].end > next.start && next.start > cues[i].start) cues[i].end = next.start;
  }
  return cues;
}

function parseJson3(txt) {
  const j = JSON.parse(txt);
  const cues = [];
  for (const e of j.events || []) {
    if (!e.segs) continue;
    const text = clean(e.segs.map((s) => s.utf8 || '').join(''));
    if (!text) continue;
    const start = (e.tStartMs || 0) / 1000;
    const end = start + (e.dDurationMs || 0) / 1000;
    cues.push({ start, end, text });
  }
  return finishCues(cues);
}

function parseXml(txt) {
  const cues = [];
  // srv3: <p t="ms" d="ms">...</p>
  const pRe = /<p\b([^>]*)>([\s\S]*?)<\/p>/g;
  let m;
  while ((m = pRe.exec(txt))) {
    const t = /\bt="(\d+)"/.exec(m[1]);
    const d = /\bd="(\d+)"/.exec(m[1]);
    if (!t) continue;
    const text = clean(decodeEntities(m[2].replace(/<[^>]+>/g, '')));
    if (!text) continue;
    const start = +t[1] / 1000;
    cues.push({ start, end: start + (d ? +d[1] / 1000 : 2), text });
  }
  if (!cues.length) {
    // legacy: <text start="1.2" dur="3.4">...</text>
    const tRe = /<text\b([^>]*)>([\s\S]*?)<\/text>/g;
    while ((m = tRe.exec(txt))) {
      const s = /\bstart="([\d.]+)"/.exec(m[1]);
      const d = /\bdur="([\d.]+)"/.exec(m[1]);
      if (!s) continue;
      const text = clean(decodeEntities(decodeEntities(m[2].replace(/<[^>]+>/g, ''))));
      if (!text) continue;
      cues.push({ start: +s[1], end: +s[1] + (d ? +d[1] : 2), text });
    }
  }
  return finishCues(cues);
}

function parseCaptions(body) {
  if (!body) return [];
  const t = body.trim();
  if (t.startsWith('{')) return parseJson3(t);
  if (t.startsWith('<')) return parseXml(t);
  return [];
}

const SOUND_TAG = /\[[^\]]*\]|\([^)]*(?:music|applause|laughter|संगीत|तालियाँ|हंसी)[^)]*\)|♪+|♫+/gi;
const SENTENCE_END = /[.?!।॥。？！؟…]["'”’)\]]*$/;

function buildChunks(cues, opts = {}) {
  const maxDur = opts.maxDur || 8;
  const maxChars = opts.maxChars || 220;
  const gap = opts.gap == null ? 0.8 : opts.gap;
  const out = [];
  let cur = null;
  for (const c0 of cues) {
    const raw = clean(c0.text || '');
    if (!raw) continue;
    const text = clean(raw.replace(SOUND_TAG, ' ').replace(/^[-–—>]+\s*/, ''));
    if (!text || !/[\p{L}\p{N}]/u.test(text)) {
      // Tag-only SDH cue (e.g. [Music], (laughs), ♪): emit standalone so the app can display without dubbing
      if (cur) { out.push(cur); cur = null; }
      out.push({ start: c0.start, end: c0.end, text: raw, tagOnly: true });
      continue;
    }
    const c = { start: c0.start, end: c0.end, text, tagOnly: false };
    if (
      cur &&
      !cur.tagOnly &&
      c.start - cur.end <= gap &&
      c.end - cur.start <= maxDur &&
      cur.text.length + c.text.length + 1 <= maxChars &&
      !SENTENCE_END.test(cur.text)
    ) {
      cur.text += ' ' + c.text;
      cur.end = Math.max(cur.end, c.end);
    } else {
      if (cur) out.push(cur);
      cur = c;
    }
  }
  if (cur) out.push(cur);
  return out.map((c, i) => ({
    i,
    start: +c.start.toFixed(3),
    end: +c.end.toFixed(3),
    text: c.text,
    tagOnly: !!c.tagOnly,
  }));
}

// Info from a /api/timedtext URL.
function timedtextInfo(url) {
  try {
    const u = new URL(url);
    const p = u.searchParams;
    return {
      v: p.get('v') || '',
      lang: p.get('lang') || '',
      kind: p.get('kind') || '',
      tlang: p.get('tlang') || '',
      fmt: p.get('fmt') || '',
    };
  } catch {
    return { v: '', lang: '', kind: '', tlang: '', fmt: '' };
  }
}

function withTlang(url, tlang) {
  const u = new URL(url);
  u.searchParams.set('tlang', tlang);
  u.searchParams.set('fmt', 'json3');
  return u.toString();
}


// Group translated cues into the SAME chunks as the source (by time), so source text, translation
// and timing always stay aligned (building chunks separately from translated text mis-aligns them).
function alignChunks(srcChunks, tcues) {
  const t = (tcues || []).filter((c) => c && c.text && clean(c.text)).sort((a, b) => a.start - b.start);
  return srcChunks.map((ch) => {
    if (ch.tagOnly) return { ...ch };
    const parts = [];
    for (const c of t) {
      const mid = (c.start + Math.max(c.start, c.end)) / 2;
      if (mid >= ch.start - 0.05 && mid < ch.end + 0.05) parts.push(clean(c.text.replace(SOUND_TAG, ' ')));
      else if (c.start > ch.end + 0.5) break;
    }
    let text = clean(parts.join(' '));
    if (!text) {
      // nearest translated cue that overlaps this chunk at all
      const ov = t.find((c) => c.start < ch.end && c.end > ch.start);
      text = ov ? clean(ov.text.replace(SOUND_TAG, ' ')) : '';
    }
    return { ...ch, text: text || ch.text, untranslated: !text };
  });
}

module.exports = { parseCaptions, parseJson3, parseXml, buildChunks, alignChunks, timedtextInfo, withTlang };
