// web/embed.mjs and web/game.mjs's two callers under fakes of the browser: the languages and
// their letters, the installed language from the overlay; a game in a host's container (its
// canvas and dialog, the worker's start message with the decoded content moved and the
// language's letter, the volume's square, setHidden's minimize and mute, the keys of the
// container only, the end with its exit code and the stop with an error); the saves' list,
// check, write (one transaction, refused while a game runs) and reset; the landing page's game
// over the same core (the bar's volume, a hidden page, the landing page after the end); the
// embed build's module set closed under its static imports.
//
// Arguments: tools.js, then the files of //web:embed_files
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { INPUT, INPUT_WORDS, takeInput, views } from '../shared.mjs';
import { DATA_FILES, LANGUAGES, MEDIA_TYPES, embedding } from '../embed.mjs';
import { startGame as startPageGame } from '../game.mjs';
import { Keyboard } from '../keys.mjs';
import { LANGUAGE_FILE, keyOf } from '../vfs.mjs';
import { text } from '../texts.mjs';

let checks = 0;
const failures = [];
const check = (ok, label) => {
  checks++;
  if (!ok) { failures.push(label); console.log('FAIL', label); }
};
const tick = () => new Promise((resolve) => setTimeout(resolve, 0));
const settle = async () => { for (let i = 0; i < 20; i++) await tick(); };

const [toolsJs, ...embedFiles] = process.argv.slice(2);
const loadTools = async () => (await import(pathToFileURL(path.resolve(toolsJs)).href)).default;

// ---- fakes ---------------------------------------------------------------------------------
class Events {
  constructor() { this.listeners = {}; }
  addEventListener(name, fn) { (this.listeners[name] ??= []).push(fn); }
  removeEventListener(name, fn) { this.listeners[name] = (this.listeners[name] ?? []).filter((f) => f !== fn); }
  fire(name, event = {}) {
    const e = { target: this, preventDefault() { this.defaultPrevented = true; }, ...event };
    for (const fn of [...(this.listeners[name] ?? [])]) fn(e);
    return e;
  }
  count(name) { return (this.listeners[name] ?? []).length; }
}

class Element extends Events {
  constructor(tag) {
    super();
    this.tag = tag;
    this.children = [];
    this.parent = null;
    this.style = {};
    this.hidden = false;
    this.classes = new Set();
    this.classList = { toggle: (c, on) => (on ? this.classes.add(c) : this.classes.delete(c)) };
    this.focused = 0;
  }
  append(...c) { for (const e of c) { e.parent = this; this.children.push(e); } }
  replaceChildren(...c) { this.children = []; this.append(...c); }
  remove() { if (this.parent) this.parent.children = this.parent.children.filter((e) => e !== this); this.parent = null; }
  contains(e) { for (let p = e; p; p = p.parent) if (p === this) return true; return false; }
  focus() { this.focused++; }
  blur() {}
  setAttribute() {}
  getBoundingClientRect() { return { left: 0, top: 0, width: 640, height: 480 }; }
  getContext() { return { clearRect() {}, createImageData: (w, h) => ({ data: new Uint8ClampedArray(w * h * 4) }), putImageData() {} }; }
  showModal() { this.open = true; }
  close() { this.open = false; }
}

class FakeDocument extends Events {
  constructor(ids = []) {
    super();
    this.body = new Element('body');
    this.documentElement = new Element('html');
    this.fullscreenElement = null;
    this.visibilityState = 'visible';
    this.ids = Object.fromEntries(ids.map((id) => [id, new Element(id)]));
  }
  createElement(tag) { return new Element(tag); }
  getElementById(id) { return this.ids[id] ?? null; }
  hasFocus() { return true; }
}

class FakeAudioContext {
  constructor(options = {}) {
    this.options = options;
    this.state = 'running';
    this.gains = [];
    this.closed = false;
    this.audioWorklet = { modules: [], addModule: async (url) => { this.audioWorklet.modules.push(url); } };
    FakeAudioContext.made.push(this);
  }
  createGain() {
    const g = { gain: { value: 1 }, connect() {} };
    this.gains.push(g);
    return g;
  }
  async decodeAudioData(buffer) { return { duration: buffer.byteLength }; }
  async close() { this.closed = true; }
}
FakeAudioContext.made = [];

class FakeWorker extends Events {
  constructor(url, options) {
    super();
    this.url = String(url);
    this.options = options;
    this.posted = [];
    this.terminated = false;
    FakeWorker.made.push(this);
  }
  postMessage(message, transfer = []) { this.posted.push({ message, transfer }); }
  terminate() { this.terminated = true; }
  send(data) { this.fire('message', { data }); }
}
FakeWorker.made = [];

// IndexedDB as store.mjs uses it: each transaction completes in a later task, in order.
class FakeIndexedDB {
  constructor() { this.data = null; this.tail = Promise.resolve(); this.transactions = 0; }
  open() {
    const r = {};
    setTimeout(() => {
      const upgrade = !this.data;
      this.data ??= new Map();
      const idb = this;
      r.result = {
        objectStoreNames: { contains: () => !upgrade },
        createObjectStore() {},
        transaction(name, mode) { return idb.transaction(mode); },
        close() { this.closed = true; },
      };
      if (upgrade) r.onupgradeneeded?.();
      r.onsuccess?.();
    });
    return r;
  }
  transaction(mode) {
    const data = this.data, requests = [], tx = {};
    if (mode === 'readwrite') this.transactions++;
    const op = (fn) => (...args) => { const r = {}; requests.push([r, fn, args]); return r; };
    const sorted = () => [...data.keys()].sort();
    tx.objectStore = () => ({
      put: op((value, key) => { data.set(key, structuredClone(value)); }),
      delete: op((key) => { data.delete(key); }),
      clear: op(() => { data.clear(); }),
      getAllKeys: op(() => sorted()),
      getAll: op(() => sorted().map((k) => structuredClone(data.get(k)))),
    });
    this.tail = this.tail.then(() => new Promise((resolve) => setTimeout(() => {
      for (const [r, fn, args] of requests) { r.result = fn(...args); r.onsuccess?.(); }
      tx.oncomplete?.();
      resolve();
    })));
    return tx;
  }
}

function fakeEnv(doc) {
  const env = new Events();
  Object.assign(env, {
    document: doc,
    indexedDB: new FakeIndexedDB(),
    navigator: { language: 'de-DE' },
    AudioContext: FakeAudioContext,
    AudioWorkletNode: class { connect() {} },
    Worker: FakeWorker,
    MediaSource: class {},
    URL: { createObjectURL: () => 'blob:', revokeObjectURL() {} },
    performance,
    setTimeout,
    clearTimeout,
    requestAnimationFrame: () => 0,
    innerWidth: 1280,
    innerHeight: 960,
    devicePixelRatio: 1,
    console: { log() {} },
    localStorage: { items: new Map(), getItem(k) { return this.items.get(k) ?? null; }, setItem(k, v) { this.items.set(k, String(v)); } },
  });
  return env;
}

// The host's data store over the files of the embed build's data/ folder.
const content = Uint8Array.from({ length: 4096 }, (_, i) => (i * 31 + 7) & 0xff);
const json = (o) => new TextEncoder().encode(JSON.stringify(o));
function dataStore(files = {}) {
  const all = {
    [DATA_FILES.manifest]: json({ format: 3, gamefiles: { path: 'gamefiles.bin', length: content.length, content_sha256: 'x' }, files: [] }),
    [DATA_FILES.content]: content,
    'media/manifest.json': json({}),
    'cd/toc.json': json({ tracks: [] }),
    ...files,
  };
  const reads = [];
  return {
    reads,
    async read(p) {
      reads.push(p);
      if (!all[p]) throw new Error(`${p} is not in the game data`);
      return all[p].slice();
    },
  };
}

function inputs(sab) {
  const v = views(sab);
  const out = new Int32Array(64 * INPUT_WORDS);
  const n = takeInput(v, out, 64);
  return [...Array(n)].map((_, i) => [...out.subarray(i * INPUT_WORDS, i * INPUT_WORDS + 3)]);
}

// player<n>.mec as formats/tests/test_player_mec.c builds it: valid for tools.wasm's check.
function validMec() {
  const b = new Uint8Array(235);
  const w = (at, x) => { b[at] = x & 0xff; b[at + 1] = (x >> 8) & 0xff; };
  for (let i = 0; i < b.length; i++) b[i] = (i * 37 + 11) & 0xff;
  w(0, 123); w(2, 2); w(8, 7); w(10, 3); w(96, 7); w(98, 8); w(200, 33);
  return b;
}

// ---- languages and media -------------------------------------------------------------------
check(LANGUAGES.map((l) => `${l.code}:${l.letter}`).join() === 'en:E,de:G,fr:F', 'languages: en, de, fr with E, G, F; en first');
check(LANGUAGES.every((l) => l.name === text(`lang.${l.letter}`)), 'languages: the names of texts.mjs');
check(MEDIA_TYPES.join('|') === 'video/webm; codecs="av01.0.08M.08"|audio/webm; codecs="opus"', 'the movies\' MediaSource types');

// ---- a game in a host's container ----------------------------------------------------------
{
  const doc = new FakeDocument();
  const env = fakeEnv(doc);
  const es2 = embedding({ env, loadTools });
  check(await es2.installedLanguage() === null, 'installed language: none before the first start');

  const container = new Element('div');
  doc.body.append(container);
  const outside = new Element('button');
  doc.body.append(outside);
  const data = dataStore();
  const exits = [], errors = [];
  FakeAudioContext.made = [];
  FakeWorker.made = [];
  const game = await es2.startGame(container, {
    data, language: 'de', volume: 0.5, scaling: 'fit',
    onExit: (r) => exits.push(r), onError: (r) => errors.push(r),
  });
  const [canvas, dialog] = container.children;
  check(container.children.length === 2 && canvas.tag === 'canvas' && dialog.tag === 'dialog' && canvas.tabIndex === 0,
    'start: a focusable canvas and the message boxes\' dialog in the container');
  check(canvas.focused > 0, 'start: the canvas has the focus');
  check(data.reads.includes(DATA_FILES.manifest) && data.reads.includes(DATA_FILES.content)
    && data.reads.includes('media/manifest.json') && data.reads.includes('cd/toc.json'), 'start: the files come from the host\'s store');
  const worker = FakeWorker.made[0];
  const start = worker?.posted[0];
  check(FakeWorker.made.length === 1 && worker.url.endsWith('/worker.js') && worker.options.type === 'module', 'start: the module worker beside game.mjs');
  check(start?.message.kind === 'start' && start.message.language === 'G' && start.message.gamefiles === null
    && start.message.layout === 'de', 'start: the worker gets the letter G, the de layout and no gamefiles.br');
  check(start?.message.content?.length === content.length && start.transfer.length === 1 && start.transfer[0] === start.message.content.buffer,
    'start: the decoded content moves to the worker');
  const [sound, music] = FakeAudioContext.made;
  check(sound.options.sampleRate === 22050 && sound.audioWorklet.modules[0]?.endsWith('/audio.js'), 'start: the worklet beside game.mjs at 22050 Hz');
  const gains = () => [sound.gains[0].gain.value, music.gains[0].gain.value];
  check(gains().every((g) => g === 0.25), 'volume 0.5: the gain is its square');
  game.setVolume(1);
  check(gains().every((g) => g === 1), 'setVolume: at once');
  game.setHidden(true);
  check(gains().every((g) => g === 0), 'setHidden: muted');
  game.setHidden(false);
  check(gains().every((g) => g === 1), 'setHidden(false): the volume again');
  check(JSON.stringify(inputs(start.message.sab).filter(([t]) => t === INPUT.SIZE)) === `[[${INPUT.SIZE},1,0],[${INPUT.SIZE},0,0]]`,
    'setHidden: minimized and restored');
  game.setScaling('stretch-smooth');
  check(canvas.classes.has('smooth') && canvas.style.imageRendering === 'auto', 'setScaling: a smooth picture');

  const keys = views(start.message.sab).keys;
  const down = doc.fire('keydown', { code: 'KeyA', keyCode: 65, target: canvas, timeStamp: 1 });
  check(down.defaultPrevented && (keys[0x41] & 0x80), 'keys: a key on the canvas is the game\'s');
  const away = doc.fire('keydown', { code: 'KeyB', keyCode: 66, target: outside, timeStamp: 2 });
  check(!away.defaultPrevented && !(keys[0x42] & 0x80), 'keys: a key on another element is not');
  doc.fire('focusin', { target: outside });
  check(!(keys[0x41] & 0x80), 'keys: the focus on another element lets the held keys go');
  const body = doc.fire('keydown', { code: 'KeyC', keyCode: 67, target: doc.body, timeStamp: 3 });
  check(body.defaultPrevented, 'keys: a key with the focus on the body is the game\'s');

  await es2.saves.write([{ path: 'SAV/player0.mec', data: validMec() }]).then(
    () => check(false, 'saves: a write while the game runs'),
    (e) => check(e.message === text('saves.running'), 'saves: no write while the game runs'));
  await es2.saves.reset().then(() => check(false, 'saves: a reset while the game runs'), () => check(true, 'saves: no reset while the game runs'));

  const cfg = keyOf(LANGUAGE_FILE);
  worker.send({ kind: 'persist', changes: [[cfg, { kind: 'bytes', name: LANGUAGE_FILE, data: Uint8Array.of(0x47) }]] });
  check(game.saving() && es2.saving(), 'saving: an overlay write pending');
  await settle();
  check(!game.saving(), 'saving: done');
  check(await es2.installedLanguage() === 'de', 'installed language: de after the game wrote G');

  worker.send({ kind: 'end', state: 3, files: [] });
  await settle();
  check(exits.length === 1 && exits[0].code === 3 && errors.length === 0, 'end: onExit with the exit code');
  check(await exits[0]?.saved === null, 'end: saved resolves to null');
  check(container.children.length === 0 && worker.terminated && sound.closed && music.closed, 'end: canvas and dialog gone, worker and contexts closed');
  check(doc.count('keydown') === 0 && env.count('blur') === 0, 'end: no listener left');

  // A second game that fails.
  const second = await es2.startGame(container, { data, language: 'fr', onExit: (r) => exits.push(r), onError: (r) => errors.push(r) });
  const w2 = FakeWorker.made[1];
  check(w2.posted[0].message.language === 'F', 'second start: the letter of the given code (the worker keeps the installed one)');
  w2.send({ kind: 'failed', text: 'Error: boom' });
  await second.ended;
  await settle();
  check(errors.length === 1 && errors[0].title === text('game.error') && errors[0].details === 'Error: boom' && exits.length === 1,
    'failed: onError with the title and the details');

  // A store that cannot deliver the content.
  const broken = dataStore({ [DATA_FILES.content]: content.subarray(1) });
  await es2.startGame(container, { data: broken }).then(() => check(false, 'short content: started'),
    (e) => check(/gamefiles\.bin/.test(e.message) && container.children.length === 0, 'short content: refused, the container empty'));

  // ---- saves ---------------------------------------------------------------------------------
  check(es2.saves.describe() === text('saves.embed'), 'saves: describe');
  check((await es2.saves.list()).length === 0, 'saves: none yet');
  const good = [{ path: 'SAV/player0.mec', data: validMec() }, { path: 'SAV/readme.txt', data: Uint8Array.of(1) }];
  const bad = [{ path: 'SAV/player1.mec', data: validMec().subarray(0, 10) }, ...good];
  const checked = await es2.saves.check(good);
  check(checked.ok && checked.files.join() === 'player0.mec' && checked.messages.some((m) => m.includes('readme.txt')), 'saves: check passes, other files named');
  const refused = await es2.saves.check(bad);
  check(!refused.ok && refused.files.length === 0 && refused.messages.some((m) => m.startsWith('player1.mec')), 'saves: check refuses a broken file');
  const none = await es2.saves.check([{ path: 'a/b.txt', data: Uint8Array.of(1) }]);
  check(!none.ok, 'saves: check of no save file is not ok');
  const before = env.indexedDB.transactions;
  await es2.saves.write(bad).then(() => check(false, 'saves: a broken import written'), (e) => check(e.message.includes('player1.mec'), 'saves: a broken import is refused'));
  check(env.indexedDB.transactions === before, 'saves: nothing written for a broken import');
  const summary = await es2.saves.write(good);
  check(summary.includes(text('saves.written', { count: 1 })) && env.indexedDB.transactions === before + 1, 'saves: written in one transaction');
  const listed = await es2.saves.list();
  check(listed.length === 1 && listed[0].path === 'SAV/player0.mec' && listed[0].data.length === 235, 'saves: list after the import');
  await es2.saves.reset();
  check((await es2.saves.list()).length === 0 && await es2.installedLanguage() === null, 'saves: reset deletes the saves and the language');
}

// ---- the landing page's game over the same core --------------------------------------------
{
  const ids = ['game', 'screen', 'landing', 'bar', 'bar-scaling', 'bar-volume', 'bar-volume-value', 'bar-fullscreen', 'bar-volume-name', 'message'];
  const doc = new FakeDocument(ids);
  const env = fakeEnv(doc);
  doc.ids.game.hidden = true;
  doc.ids.game.append(doc.ids.screen, doc.ids.bar, doc.ids.message);
  FakeAudioContext.made = [];
  FakeWorker.made = [];
  const fetched = [];
  env.fetch = async (url) => {
    fetched.push(url);
    return { ok: url === 'media/manifest.json', status: 404, arrayBuffer: async () => json({}).buffer };
  };
  const store = { load: async () => [], applyAll: async () => {}, pending: new Set() };
  const game = await startPageGame(env, doc, {
    language: 'E', keyboard: new Keyboard('us'), store, files: { manifest: {}, gamefiles: Uint8Array.of(1, 2) }, volume: 0.4,
  });
  const [sound] = FakeAudioContext.made;
  const worker = FakeWorker.made[0];
  check(doc.ids.landing.hidden && !doc.ids.game.hidden, 'page: the game replaces the landing page');
  check(fetched.join() === 'media/manifest.json,cd/toc.json', 'page: media and CD lists fetched beside the page');
  check(worker.posted[0].message.gamefiles.length === 2 && worker.posted[0].message.content === null && worker.posted[0].transfer.length === 0,
    'page: gamefiles.br to the worker, nothing moved');
  check(Math.abs(sound.gains[0].gain.value - 0.16) < 1e-9, 'page: the stored volume\'s square');
  doc.ids['bar-volume'].value = '50';
  doc.ids['bar-volume'].fire('input');
  check(sound.gains[0].gain.value === 0.25 && doc.ids['bar-volume-value'].textContent === '50 %', 'page: the bar\'s slider sets the gain');
  doc.visibilityState = 'hidden';
  doc.fire('visibilitychange');
  check(JSON.stringify(inputs(worker.posted[0].message.sab).filter(([t]) => t === INPUT.SIZE)) === `[[${INPUT.SIZE},1,0]]` && sound.gains[0].gain.value === 0.25,
    'page: a hidden page minimizes, the sound stays');
  doc.fire('mouseup', { button: 0, target: doc.ids.bar, clientX: 1, clientY: 1 });
  doc.fire('mouseup', { button: 0, target: doc.ids.screen, clientX: 1, clientY: 1 });
  check(inputs(worker.posted[0].message.sab).filter(([t]) => t === INPUT.BUTTON).length === 1, 'page: a mouseup on the bar is not the game\'s');
  worker.send({ kind: 'end', state: 0, files: [] });
  const r = await game.ended;
  check(r.state === 0 && !doc.ids.landing.hidden && doc.ids.game.hidden && doc.count('visibilitychange') === 0, 'page: the landing page after the end');
}

// ---- the embed build's modules -------------------------------------------------------------
{
  const web = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
  const seen = new Set();
  const visit = (name) => {
    if (seen.has(name)) return;
    seen.add(name);
    const source = fs.readFileSync(path.join(web, name), 'utf8').replace(/^\s*\/\/.*$/gm, '');
    for (const m of source.matchAll(/(?:\bfrom\s*|\bimport\s*\(\s*)'\.\/([^']+)'/g)) {
      if (m[1].endsWith('.js') && m[1] !== 'worker.js') continue;   // the wasm glue of the build
      visit(m[1]);
    }
  };
  for (const root of ['embed.mjs', 'worker.js']) visit(root);
  const given = new Set(embedFiles.map((f) => path.basename(f)));
  check([...seen].every((f) => given.has(f)) && [...given].every((f) => seen.has(f)),
    `embed modules: //web:embed_files is what embed.mjs and worker.js import (${[...seen].sort().join(' ')})`);
  check(!seen.has('app.js') && !seen.has('checks.mjs') && !seen.has('isolation.mjs') && !seen.has('sw.js'),
    'embed modules: none of the landing page\'s');
}

console.log(`${checks} checks, ${failures.length} failed`);
process.exit(failures.length ? 1 : 0);
