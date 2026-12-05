// Tests du moteur de lecture web (web/xf-player-core.js).
//
// Lancement : node --test "test/web/*_test.mjs"
//
// Le moteur est un script navigateur (IIFE sur `window`) : on l'exécute dans
// un contexte vm avec un DOM minimal et un faux mpegts.js qui capture la
// configuration reçue.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const source = readFileSync(
  new URL('../../web/xf-player-core.js', import.meta.url),
  'utf8',
);

function fakeEventTarget() {
  return { addEventListener() {}, removeEventListener() {} };
}

/** Charge le moteur et renvoie la config passée à mpegts.createPlayer. */
function liveMpegtsConfig({ profile } = {}) {
  const created = [];
  const video = {
    ...fakeEventTarget(),
    canPlayType: () => '',
    play: () => Promise.resolve(),
    buffered: { length: 0 },
    seekable: { length: 0 },
  };
  const window = {
    ...fakeEventTarget(),
    console: { log() {} },
    location: { origin: 'https://xf.test', href: 'https://xf.test/', search: '' },
    parent: { postMessage() {} },
    mpegts: {
      isSupported: () => true,
      Events: { MEDIA_INFO: 'media_info', ERROR: 'error' },
      createPlayer(mediaDataSource, config) {
        created.push({ mediaDataSource, config });
        return { on() {}, attachMediaElement() {}, load() {} };
      },
    },
  };
  const context = vm.createContext({
    window,
    location: window.location,
    document: fakeEventTarget(),
    URLSearchParams,
    setInterval: () => 0,
    clearInterval() {},
    setTimeout,
  });
  vm.runInContext(source, context);

  const XFPlayer = window.XFPlayer;
  const player = new XFPlayer({
    video,
    url: '/api/live/1/turbo.ts',
    type: 'live',
  });
  if (profile) player.profile = window.XFPlayerProfiles[profile];
  player._createMpegts(true);
  assert.equal(created.length, 1);
  return created[0].config;
}

// Les panneaux Xtream relaient souvent une source HLS : le flux arrive par
// rafales d'environ 6 s séparées de silences complets (mesuré en prod).
const UPSTREAM_BURST_GAP_S = 7;

for (const profile of ['fast', 'balanced', 'safe']) {
  test(`live (${profile}) : la marge gardée après rattrapage couvre un silence amont`, () => {
    const c = liveMpegtsConfig({ profile });
    if (!c.liveBufferLatencyChasing) return; // pas de saut = rien à vérifier
    assert.ok(
      c.liveBufferLatencyMinRemain >= UPSTREAM_BURST_GAP_S,
      `MinRemain ${c.liveBufferLatencyMinRemain}s < silence amont ${UPSTREAM_BURST_GAP_S}s : ` +
        'chaque rafale déclenche un saut puis une coupure',
    );
  });

  test(`live (${profile}) : une rafale normale ne déclenche pas de saut`, () => {
    const c = liveMpegtsConfig({ profile });
    if (!c.liveBufferLatencyChasing) return;
    // Après une rafale, le buffer vaut la marge + une rafale entière.
    assert.ok(
      c.liveBufferLatencyMaxLatency >=
        c.liveBufferLatencyMinRemain + 2 * UPSTREAM_BURST_GAP_S,
      'seuil de rattrapage trop proche de la marge : sauts à chaque rafale',
    );
  });
}

/** Réglages du régulateur de vitesse (exposés par le moteur). */
function liveTuning() {
  const window = {
    addEventListener() {}, removeEventListener() {},
    console: { log() {} },
    location: { origin: 'https://xf.test', href: 'https://xf.test/', search: '' },
    parent: { postMessage() {} },
  };
  vm.runInContext(source, vm.createContext({
    window, location: window.location,
    document: { addEventListener() {}, removeEventListener() {} },
    URLSearchParams, setInterval: () => 0, clearInterval() {}, setTimeout,
  }));
  return window.XFPlayerLiveTuning;
}

test('live : un seul régulateur de vitesse (liveSync de mpegts.js désactivé)', () => {
  // liveSync ne sait qu'accélérer et remet la vitesse à 1 sous sa cible :
  // il annulerait le ralenti qui reconstitue la réserve.
  const c = liveMpegtsConfig();
  assert.notEqual(c.liveSync, true);
  const t = liveTuning();
  assert.ok(t.slowRate < 1 && t.slowRate >= 0.95, 'ralenti audible au-delà');
  assert.ok(t.fastRate > 1 && t.fastRate <= 1.15);
  assert.ok(t.lowAhead < t.targetAhead && t.targetAhead < t.highAhead);
  assert.ok(t.highAhead < c.liveBufferLatencyMaxLatency);
});

test('télémétrie : une coupure (waiting → playing) est remontée avec sa durée', async () => {
  const sent = [];
  const listeners = {};
  const video = {
    addEventListener(type, fn) { (listeners[type] ||= []).push(fn); },
    removeEventListener() {},
    canPlayType: () => '',
    play: () => Promise.resolve(),
    buffered: { length: 0 },
    seekable: { length: 0 },
    currentTime: 12,
    playbackRate: 1,
  };
  const fire = (type) => (listeners[type] || []).forEach((fn) => fn());
  const window = {
    addEventListener() {}, removeEventListener() {},
    console: { log() {} },
    location: { origin: 'https://xf.test', href: 'https://xf.test/', search: '' },
    parent: { postMessage() {} },
    localStorage: { getItem: () => 'tok' },
  };
  let now = 1000;
  const context = vm.createContext({
    window,
    location: window.location,
    document: { addEventListener() {}, removeEventListener() {} },
    URLSearchParams,
    setInterval: () => 0,
    clearInterval() {},
    setTimeout,
    Date: { now: () => now },
    fetch: (url, opts) => { sent.push({ url, body: JSON.parse(opts.body) }); return Promise.resolve(); },
  });
  vm.runInContext(source, context);
  const player = new window.XFPlayer({ video, url: '/api/live/554034/turbo.ts', type: 'live' });
  player._wireVideoEvents();

  fire('playing');            // premier affichage
  now += 1000; fire('waiting');
  now += 4200; fire('playing'); // reprise 4,2 s plus tard

  const stall = sent.map((s) => s.body).find((b) => b.event === 'stall');
  assert.ok(stall, 'aucun événement stall envoyé');
  assert.equal(stall.ms, 4200);
  assert.equal(stall.ch, '554034');
  assert.equal(sent[0].url, '/api/player-log');
});

// Freeze mesuré en prod (télémétrie) : le panneau s'est tu ~15-20 s sur une
// connexion restée ouverte, alors que le lecteur n'avait gardé que 11-16 s.
const PROVIDER_OUTAGE_S = 18;

test('live : la réserve visée couvre un silence du panneau de ~18 s', () => {
  const c = liveMpegtsConfig();
  const t = liveTuning();
  // Le régulateur ramène l'avance vers la cible : c'est la réserve en
  // régime établi. Elle doit dépasser le silence mesuré — et le ralenti
  // doit se déclencher AVANT d'être passé sous ce seuil de sécurité.
  assert.ok(t.targetAhead > PROVIDER_OUTAGE_S,
    `cible ${t.targetAhead}s < silence mesuré ${PROVIDER_OUTAGE_S}s`);
  assert.ok(t.lowAhead > PROVIDER_OUTAGE_S);
  assert.ok(c.liveBufferLatencyMinRemain > PROVIDER_OUTAGE_S);
});

test('régulateur : ralentit sous la réserve, accélère au-dessus, sans osciller', () => {
  const listeners = {};
  let ahead = 0;
  const video = {
    addEventListener(type, fn) { (listeners[type] ||= []).push(fn); },
    removeEventListener() {},
    canPlayType: () => '',
    play: () => Promise.resolve(),
    pause() {},
    get buffered() { return { length: 1, start: () => 0, end: () => 100 + ahead }; },
    seekable: { length: 0 },
    currentTime: 100,
    playbackRate: 1,
    paused: false,
    seeking: false,
  };
  const window = {
    addEventListener() {}, removeEventListener() {},
    console: { log() {} },
    location: { origin: 'https://xf.test', href: 'https://xf.test/', search: '' },
    parent: { postMessage() {} },
  };
  vm.runInContext(source, vm.createContext({
    window, location: window.location,
    document: { addEventListener() {}, removeEventListener() {} },
    URLSearchParams, setInterval: () => 0, clearInterval() {}, setTimeout, Date,
  }));
  const t = window.XFPlayerLiveTuning;
  const p = new window.XFPlayer({ video, url: '/api/live/1/turbo.ts', type: 'live' });
  p.mpegts = {};
  p._started = true;

  ahead = 13; p._tuneRate();                       // session réelle : 13 s
  assert.equal(video.playbackRate, t.slowRate);
  ahead = t.lowAhead + 2; p._tuneRate();           // remonte, pas encore la cible
  assert.equal(video.playbackRate, t.slowRate, 'repasse à 1 trop tôt : oscille');
  ahead = t.targetAhead; p._tuneRate();
  assert.equal(video.playbackRate, 1);
  ahead = t.highAhead + 5; p._tuneRate();          // rafale de rattrapage
  assert.equal(video.playbackRate, t.fastRate);
  ahead = t.highAhead - 2; p._tuneRate();
  assert.equal(video.playbackRate, t.fastRate, 'freine trop tôt : oscille');
  ahead = t.targetAhead + 2; p._tuneRate();
  assert.equal(video.playbackRate, 1);
});

test('live : la rafale de rattrapage après un silence ne fait pas sauter le programme', () => {
  // Mesuré en prod : après un silence, le panneau renvoie d'un coup tout le
  // retard ; l'avance a dépassé 45 s et le lecteur a sauté 2 fois de 20 s
  // (programme perdu). Le retard doit se résorber en douceur (liveSync).
  const observedPeakAhead = 45;
  const c = liveMpegtsConfig();
  assert.ok(c.liveBufferLatencyMaxLatency >= 2 * observedPeakAhead - 10,
    `saut dès ${c.liveBufferLatencyMaxLatency}s d'avance : la rafale de rattrapage le déclenche`);
  assert.ok(liveTuning().highAhead < observedPeakAhead,
    'le régulateur doit déjà accélérer avant ce niveau');
});

test('live : la vidéo déjà vue est purgée plus tôt, l\'avance étant plus grande', () => {
  const c = liveMpegtsConfig();
  assert.ok(c.autoCleanupMaxBackwardDuration <= 30);
});

test('reprise après coupure : attendre une vraie réserve avant de relire', () => {
  const calls = [];
  const listeners = {};
  let ahead = 0;
  const video = {
    addEventListener(type, fn) { (listeners[type] ||= []).push(fn); },
    removeEventListener() {},
    canPlayType: () => '',
    play: () => { calls.push('play'); return Promise.resolve(); },
    pause: () => { calls.push('pause'); },
    get buffered() { return { length: 1, start: () => 0, end: () => 100 + ahead }; },
    seekable: { length: 0 },
    currentTime: 100,
    playbackRate: 1,
    seeking: false,
  };
  const fire = (type) => (listeners[type] || []).forEach((fn) => fn());
  const window = {
    addEventListener() {}, removeEventListener() {},
    console: { log() {} },
    location: { origin: 'https://xf.test', href: 'https://xf.test/', search: '' },
    parent: { postMessage() {} },
  };
  const context = vm.createContext({
    window, location: window.location,
    document: { addEventListener() {}, removeEventListener() {} },
    URLSearchParams, setInterval: () => 0, clearInterval() {}, setTimeout, Date,
  });
  vm.runInContext(source, context);
  const player = new window.XFPlayer({ video, url: '/api/live/1/turbo.ts', type: 'live' });
  player.mpegts = {}; // flux MPEG-TS en cours
  player._wireVideoEvents();

  fire('playing');
  fire('waiting');            // le panneau se tait
  assert.deepEqual(calls.slice(-1), ['pause'], 'le lecteur doit se mettre en attente');

  ahead = 1;                  // 1 s arrive : trop peu, ne pas repartir
  player._checkHold();
  assert.ok(!calls.slice(1).includes('play'), 'reparti avec 1 s : recoupera aussitôt');

  ahead = 5;                  // vraie réserve reconstituée
  player._checkHold();
  assert.equal(calls.at(-1), 'play');
});

test('live : le buffer déjà lu est purgé (sinon QuotaExceeded en séance longue)', () => {
  const c = liveMpegtsConfig();
  assert.equal(c.autoCleanupSourceBuffer, true);
  assert.ok(
    c.autoCleanupMinBackwardDuration < c.autoCleanupMaxBackwardDuration,
  );
});

// ---------------------------------------------------------------------------
// Aperçu muet de l'onglet Direct (preview=1)
// ---------------------------------------------------------------------------

/**
 * Lecteur démarré par `start()` dans un DOM minimal : mpegts.js « chargé »
 * dès l'injection du script, messages au parent, appels fetch et minuteurs
 * capturés.
 */
const plain = (v) => JSON.parse(JSON.stringify(v)); // objets d'un autre contexte vm

async function startedPlayer({ search }) {
  const posted = [];
  const fetches = [];
  const timeouts = [];
  const created = [];
  const videoListeners = {};
  const windowListeners = {};
  const bodyClasses = new Set();
  const video = {
    addEventListener(type, fn) { (videoListeners[type] ||= []).push(fn); },
    removeEventListener() {},
    canPlayType: () => '',
    play: () => Promise.resolve(),
    buffered: { length: 0 },
    seekable: { length: 0 },
    currentTime: 0,
    playbackRate: 1,
    muted: false,
  };
  const document = {
    addEventListener() {}, removeEventListener() {},
    createElement: () => ({}),
    head: { appendChild(s) { queueMicrotask(() => s.onload()); } },
    body: { classList: { add: (c) => bodyClasses.add(c) } },
  };
  const window = {
    addEventListener(type, fn) { (windowListeners[type] ||= []).push(fn); },
    removeEventListener() {},
    console: { log() {} },
    location: { origin: 'https://xf.test', href: 'https://xf.test/', search },
    parent: { postMessage: (msg) => posted.push(msg) },
    localStorage: { getItem: () => 'tok' },
    document,
    mpegts: {
      isSupported: () => true,
      Events: { MEDIA_INFO: 'media_info', ERROR: 'error' },
      createPlayer() {
        const handlers = {};
        const p = {
          handlers,
          destroyed: false,
          on(type, fn) { handlers[type] = fn; },
          attachMediaElement() {}, load() {}, unload() {},
          detachMediaElement() {}, destroy() { p.destroyed = true; },
        };
        created.push(p);
        return p;
      },
    },
  };
  const context = vm.createContext({
    window,
    location: window.location,
    document,
    URLSearchParams,
    URL,
    setInterval: () => 0,
    clearInterval() {},
    setTimeout: (fn, ms) => { timeouts.push(ms); return 0; },
    queueMicrotask,
    fetch: (url) => { fetches.push(url); return Promise.resolve(); },
  });
  vm.runInContext(source, context);
  const player = new window.XFPlayer({ video, url: '/api/live/7/turbo.ts?preview=1', type: 'live' });
  await player.start();
  await new Promise((r) => setImmediate(r));
  const fire = (type) => (videoListeners[type] || []).forEach((fn) => fn());
  /** Commande envoyée par le parent Flutter (même origine). */
  const command = (data, origin = 'https://xf.test') =>
    (windowListeners.message || []).forEach((fn) => fn({ origin, data }));
  return { player, video, posted, fetches, timeouts, created, fire, command, bodyClasses };
}

test('aperçu : muet, sans interface, profil figé, aucun journal player-log', async () => {
  const h = await startedPlayer({ search: '?preview=1' });
  assert.equal(h.player.preview, true);
  assert.equal(h.video.muted, true);
  assert.equal(h.player.profileLocked, true);
  assert.ok(h.bodyClasses.has('xf-preview'));
  assert.equal(h.created.length, 1);
  h.fire('playing');
  assert.equal(h.fetches.filter((u) => u === '/api/player-log').length, 0);
});

test('aperçu : « playing » envoyé une fois au parent, et rien d\'autre', async () => {
  const h = await startedPlayer({ search: '?preview=1' });
  h.fire('playing');
  h.fire('waiting');
  h.fire('playing');
  assert.deepEqual(plain(h.posted), [{ type: 'preview_state', state: 'playing' }]);
});

test('aperçu : à la première erreur, « error » puis destruction, sans reprise', async () => {
  const h = await startedPlayer({ search: '?preview=1' });
  h.created[0].handlers.error('NetworkError', 'HttpStatusCodeInvalid');
  assert.deepEqual(plain(h.posted), [{ type: 'preview_state', state: 'error' }]);
  assert.equal(h.player._destroyed, true);
  assert.equal(h.created[0].destroyed, true);
  // Ni recréation programmée (setTimeout 1200 ms), ni bascule HLS.
  assert.ok(!h.timeouts.includes(1200));
  assert.equal(h.created.length, 1);
  assert.equal(h.player.hls, null);
  assert.equal(h.player.url, '/api/live/7/turbo.ts?preview=1');
});

test('aperçu : une piste audio illisible ne fait pas basculer en HLS', async () => {
  const h = await startedPlayer({ search: '?preview=1' });
  h.created[0].handlers.media_info({ hasAudio: false });
  assert.notEqual(h.player._audioFallbackDone, true);
  assert.equal(h.player.url, '/api/live/7/turbo.ts?preview=1');
});

test('sans preview : comportement inchangé (journal, statut, recréation)', async () => {
  const h = await startedPlayer({ search: '' });
  assert.equal(h.player.preview, false);
  assert.equal(h.video.muted, false);
  assert.equal(h.player.profileLocked, false);
  assert.ok(!h.bodyClasses.has('xf-preview'));
  assert.ok(h.fetches.includes('/api/player-log'));
  h.fire('playing');
  assert.deepEqual(plain(h.posted), [
    { type: 'player_ready' },
    { type: 'playback_status', status: 'playing' },
  ]);
  h.created[0].handlers.error('NetworkError', 'HttpStatusCodeInvalid');
  assert.equal(h.player._destroyed, false);
  assert.ok(h.timeouts.includes(1200), 'recréation de mpegts.js programmée');
  assert.ok(!h.posted.some((m) => m.type === 'preview_state'));
});

test('prêt : le parent est prévenu dès que les commandes sont écoutées', async () => {
  const h = await startedPlayer({ search: '' });
  assert.deepEqual(plain(h.posted), [{ type: 'player_ready' }]);
  // Volume et vitesse envoyés en réponse sont appliqués.
  h.command({ type: 'set_volume', value: 0 });
  h.command({ type: 'set_rate', value: 1.5 });
  assert.equal(h.video.muted, true);
  assert.equal(h.video.playbackRate, 1.5);
});

test('génération : chaque message porte le numéro d\'iframe donné par le parent', async () => {
  const h = await startedPlayer({ search: '?gen=7' });
  h.fire('playing');
  h.player.reportFatal('Flux indisponible');
  assert.deepEqual(plain(h.posted), [
    { type: 'player_ready', gen: '7' },
    { type: 'playback_status', status: 'playing', gen: '7' },
    { type: 'playback_error', message: 'Flux indisponible', gen: '7' },
  ]);
});

test('erreur définitive : remontée au parent, jamais depuis un aperçu', async () => {
  const h = await startedPlayer({ search: '' });
  h.player.reportFatal('Format non supporté');
  assert.deepEqual(plain(h.posted).at(-1), {
    type: 'playback_error', message: 'Format non supporté',
  });
  const preview = await startedPlayer({ search: '?preview=1' });
  preview.player.reportFatal('x');
  assert.deepEqual(plain(preview.posted), []);
});

test('plein écran de secours : demandé sur la vidéo', async () => {
  const h = await startedPlayer({ search: '' });
  let asked = 0;
  h.video.requestFullscreen = () => { asked++; };
  h.command({ type: 'request_fullscreen' });
  assert.equal(asked, 1);
  // Commande d'une autre origine : ignorée.
  h.command({ type: 'request_fullscreen' }, 'https://ailleurs.test');
  assert.equal(asked, 1);
});

/**
 * Lecteur live sur un faux mpegts.js dont on déclenche les événements, avec
 * un navigateur qui ne décode que ce que `supported` accepte.
 */
function codecPlayer({ supported }) {
  const handlers = {};
  const timers = [];
  let created = 0;
  const video = {
    addEventListener() {}, removeEventListener() {},
    canPlayType: () => '',
    play: () => Promise.resolve(),
    buffered: { length: 0 },
    seekable: { length: 0 },
  };
  const fakeMpegts = {
    mediaInfo: null,
    on(type, fn) { handlers[type] = fn; },
    attachMediaElement() {}, load() {}, unload() {}, detachMediaElement() {}, destroy() {},
  };
  const window = {
    addEventListener() {}, removeEventListener() {},
    console: { log() {} },
    location: { origin: 'https://xf.test', href: 'https://xf.test/', search: '' },
    parent: { postMessage() {} },
    MediaSource: { isTypeSupported: (mime) => supported(mime) },
    mpegts: {
      isSupported: () => true,
      Events: { MEDIA_INFO: 'media_info', ERROR: 'error' },
      createPlayer: () => { created++; return fakeMpegts; },
    },
  };
  vm.runInContext(source, vm.createContext({
    window, location: window.location,
    document: { addEventListener() {}, removeEventListener() {} },
    URLSearchParams, setInterval: () => 0, clearInterval() {},
    setTimeout: (fn) => { timers.push(fn); return timers.length; }, Date,
  }));
  const p = new window.XFPlayer({
    video, url: '/api/live/1687225/turbo.ts?playlist=abc', type: 'live',
  });
  const hls = [];
  p._startHls = () => { hls.push(p.url); };
  p._report = () => {};
  p._createMpegts(true);
  return {
    p, hls, fire: (t, ...a) => handlers[t](...a), fakeMpegts,
    runTimers: () => timers.splice(0).forEach((fn) => fn()),
    created: () => created,
  };
}

const HEVC = 'hvc1.1.6.L120.90';
const noHevc = (mime) => !/hvc1|hev1/.test(mime);

test('vidéo HEVC illisible par le navigateur : bascule tout de suite sur un flux converti en H.264', () => {
  const { hls, fire } = codecPlayer({ supported: noHevc });
  fire('media_info', { hasAudio: true, hasVideo: true, videoCodec: HEVC });
  assert.deepEqual(hls, ['/api/live/1687225/high/playlist.m3u8?playlist=abc']);
});

test('vidéo H.264 : reste sur le flux direct', () => {
  const { hls, fire } = codecPlayer({ supported: noHevc });
  fire('media_info', { hasAudio: true, hasVideo: true, videoCodec: 'avc1.640028' });
  assert.deepEqual(hls, []);
});

test('erreur MSE sur une vidéo HEVC : pas de 4 essais, conversion H.264 directe', () => {
  const { hls, fire, fakeMpegts } = codecPlayer({ supported: noHevc });
  fakeMpegts.mediaInfo = { hasVideo: true, videoCodec: HEVC };
  fire('error', 'MediaError', 'MediaMSEError');
  assert.deepEqual(hls, ['/api/live/1687225/high/playlist.m3u8?playlist=abc']);
});

test('erreurs MSE répétées, codec inconnu : le secours convertit la vidéo (pas de copie)', () => {
  const { hls, fire } = codecPlayer({ supported: () => true });
  for (let i = 0; i < 4; i++) fire('error', 'MediaError', 'MediaMSEError');
  assert.deepEqual(hls, ['/api/live/1687225/high/playlist.m3u8?playlist=abc']);
});

test('erreurs réseau répétées : le secours garde la vidéo d\'origine', () => {
  const { hls, fire } = codecPlayer({ supported: () => true });
  for (let i = 0; i < 4; i++) fire('error', 'NetworkError', 'HttpStatusCodeInvalid');
  assert.deepEqual(hls, ['/api/live/1687225/source/playlist.m3u8?playlist=abc']);
});

test('HEVC : erreur MSE avant MEDIA_INFO, la relance programmée ne casse pas le flux converti', () => {
  // Journal de prod (FR: TF1 HEVC) : erreur MSE → relance programmée à
  // +1,2 s ; MEDIA_INFO → bascule sur le flux converti (image OK) ; puis la
  // relance recréait mpegts.js sur la playlist HLS → « Format non supporté »
  // en boucle.
  const { p, hls, fire, runTimers, created } = codecPlayer({ supported: noHevc });
  fire('error', 'MediaError', 'MediaMSEError');
  fire('media_info', { hasAudio: true, hasVideo: true, videoCodec: HEVC });
  assert.deepEqual(hls, ['/api/live/1687225/high/playlist.m3u8?playlist=abc']);
  const before = created();
  runTimers();
  assert.equal(created(), before, 'mpegts.js recréé après la bascule');
  assert.equal(p.mpegts, null);
  // Une erreur tardive de l'ancien lecteur ne relance rien non plus.
  fire('error', 'MediaError', 'FormatUnsupported');
  runTimers();
  assert.equal(created(), before);
  assert.equal(hls.length, 1);
});
