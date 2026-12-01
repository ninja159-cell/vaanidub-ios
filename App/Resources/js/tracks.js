// Choosing which subtitle track to dub from.
//
// YouTube's auto-dub feature gives many videos ~20 auto-generated caption tracks (Arabic,
// Bangla, Dutch, English, …), all with kind "asr". Taking tracks[0] then dubs an Arabic
// machine translation of a dubbed audio track. The right source is the caption track that
// belongs to the video's original audio track, which the player response describes in
// playerCaptionsTracklistRenderer.audioTracks. On real videos defaultCaptionTrackIndex is an
// index into captionTracks (not into captionTrackIndices), and the default audio track can be an
// auto-dub that follows the viewer's locale, so the original one is found by its id (YouTube's
// own audio track ends in ".4", e.g. "en.4").
//
// Pure functions, unit tested in test/tracks.test.js.
'use strict';

const sameLang = (a, b) => !!a && !!b && String(a).toLowerCase().split('-')[0] === String(b).toLowerCase().split('-')[0];

// Merge the player's own tracklist with the player response's captionTracks (which also carry
// vssId and their index inside captionTracks). Entries from the response come first, in their
// original order, because audioTracks.captionTrackIndices points into that list.
function normTracks(info) {
  const pr = (info && info.pr) || [];
  const list = (info && info.list) || [];
  const out = [];
  const seen = new Set();
  pr.forEach((t, i) => {
    if (!t || !t.languageCode) return;
    const kind = t.kind || '';
    seen.add(t.languageCode + '|' + kind);
    out.push({
      languageCode: t.languageCode,
      kind,
      vss_id: t.vss_id || t.vssId || '',
      baseUrl: t.baseUrl || '',
      is_default: !!t.is_default,
      is_translatable: t.is_translatable,
      displayName: t.displayName || t.languageName || t.languageCode,
      prIndex: i,
    });
  });
  for (const t of list) {
    if (!t || !t.languageCode) continue;
    const kind = t.kind || '';
    if (seen.has(t.languageCode + '|' + kind)) continue;
    seen.add(t.languageCode + '|' + kind);
    out.push({
      languageCode: t.languageCode,
      kind,
      vss_id: t.vss_id || t.vssId || '',
      baseUrl: t.baseUrl || '',
      is_default: !!t.is_default,
      is_translatable: t.is_translatable,
      displayName: t.displayName || t.languageName || t.languageCode,
      prIndex: -1,
    });
  }
  return out;
}

// The video's own audio track: its id ends in ".4" (en.4); auto-dubs look like en.1 / hi.2.
// Falls back to defaultAudioTrackIndex, which may be a dub for the viewer's locale.
function originalAudio(info) {
  const a = info && info.audio;
  if (!a || !Array.isArray(a.tracks) || !a.tracks.length) return null;
  const orig = a.tracks.find(
    (t) => t && (/\.[4]$/.test(String(t.audioTrackId || '')) || /original/i.test(String(t.displayName || '')) || t.isOriginal)
  );
  if (orig) return orig;
  let idx = Number.isInteger(a.defaultIndex) ? a.defaultIndex : 0;
  if (idx < 0 || idx >= a.tracks.length) idx = 0;
  return a.tracks[idx] || a.tracks[0] || null;
}

// Kept for callers/tests: the audio track that is used as the reference.
function defaultAudio(info) {
  return originalAudio(info);
}

// Caption index inside captionTracks that belongs to the original audio track.
// IMPORTANT: defaultCaptionTrackIndex is already an index into captionTracks on real YouTube.
function originalCaptionIndex(info) {
  const at = originalAudio(info);
  if (!at) return null;
  const v = at.defaultCaptionTrackIndex;
  return Number.isInteger(v) && v >= 0 ? v : null;
}

// Language of an audio track id like "en.4" / "en".
function audioLang(at) {
  return String((at && (at.audioTrackId || at.languageCode)) || '').split('.')[0];
}

function originalLang(info) {
  return audioLang(originalAudio(info));
}

// Returns { track, reason, warn }. reason is one of:
//   chosen | manual | original-audio | player-loaded | original-lang | english | fallback
// warn is true when the choice is a guess (only auto-dubbed tracks were available).
function pickTrack(tracks, wanted, info) {
  const list = Array.isArray(tracks) ? tracks : [];
  if (!list.length) return { track: null, reason: 'none', warn: true };

  if (wanted && wanted !== 'auto') {
    const exact = list.filter((t) => t.languageCode === wanted);
    if (exact.length) return { track: exact.find((t) => t.kind !== 'asr') || exact[0], reason: 'chosen', warn: false };
  }

  // Captions the person already switched on in the player: use exactly those.
  if (info && info.playerLang) {
    const t =
      list.find((x) => sameLang(x.languageCode, info.playerLang) && (x.kind || '') === (info.playerKind || '')) ||
      list.find((x) => sameLang(x.languageCode, info.playerLang));
    if (t) return { track: t, reason: 'player-loaded', warn: false };
  }

  // manual subtitles always beat auto-generated ones; among several, take the spoken language,
  // then English (YouTube translates it best), then the default, never just the first in the list
  const manual = list.filter((t) => t.kind !== 'asr');
  if (manual.length) {
    const ol = originalLang(info);
    const pickM =
      (ol && manual.find((t) => sameLang(t.languageCode, ol))) ||
      manual.find((t) => sameLang(t.languageCode, 'en')) ||
      manual.find((t) => t.is_default) ||
      manual[0];
    return { track: pickM, reason: 'manual', warn: false };
  }

  const oi = originalCaptionIndex(info);
  if (oi != null) {
    let t = list.find((x) => x.prIndex === oi);
    // Sanity checks (BUG A): an asr track must really be the a.<language> track, and the pick
    // must belong to the original audio language when that language is known.
    if (t && t.kind === 'asr') {
      const want = 'a.' + String(t.languageCode || '').toLowerCase();
      if (String(t.vss_id || '').toLowerCase() !== want) {
        const real = list.find((x) => (x.vss_id || '').toLowerCase() === want);
        if (real) t = real;
      }
    }
    const ol = originalLang(info);
    if (t && ol && !sameLang(t.languageCode, ol)) {
      const same = list.find((x) => x.kind === 'asr' && sameLang(x.languageCode, ol));
      if (same) t = same;
    }
    if (t) return { track: t, reason: 'original-audio', warn: false };
  }

  // The player itself loaded a caption file for this video without tlang: strong evidence.
  if (info && info.playerLang) {
    const t =
      list.find((x) => sameLang(x.languageCode, info.playerLang) && (x.kind || '') === (info.playerKind || '')) ||
      list.find((x) => sameLang(x.languageCode, info.playerLang));
    if (t) return { track: t, reason: 'player-loaded', warn: false };
  }

  const ol = originalLang(info);
  if (ol) {
    const t =
      list.find((x) => sameLang(x.languageCode, ol)) ||
      list.find((x) => (x.vss_id || '').toLowerCase() === ('a.' + String(ol).toLowerCase()));
    if (t) return { track: t, reason: 'original-lang', warn: false };
  }

  const en = list.find((x) => sameLang(x.languageCode, 'en'));
  if (en) return { track: en, reason: 'english', warn: true };
  // never take a track only because of its position: prefer a well-formed a.<lang> track
  const consistent = list.find((x) => x.kind === 'asr' && String(x.vss_id || '').toLowerCase() === 'a.' + String(x.languageCode || '').toLowerCase());
  if (consistent) return { track: consistent, reason: 'fallback', warn: true };
  return { track: list[0], reason: 'fallback', warn: true };
}

module.exports = { sameLang, normTracks, pickTrack, originalCaptionIndex, originalLang, defaultAudio, originalAudio, audioLang };
