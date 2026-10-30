// The game for a host page (docs/web_build.md section 19). The host brings the page: its checks,
// start page, settings, dialogs, end and error pages, and the game data. This module brings the
// game in a container the host gives, and keeps nothing but the overlay in IndexedDB "es2": no
// localStorage, no Cache Storage, no Web Lock, no service worker.
//
//   import * as es2 from './embed.mjs';
//   const fixed = await es2.installedLanguage();       // 'en', 'de', 'fr' or null
//   const game = await es2.startGame(container, { data, language, volume, scaling, onExit, onError });
//   game.setVolume(0.5); game.setScaling('fit'); game.setHidden(true); game.focus(); game.saving();
//   await es2.saves.list();                            // [{path: 'SAV/GAME_0.SAV', data}]
//
// `data` is the host's store of the files of the embed build's data/ folder: data.read(path)
// resolves to a file's bytes (a Uint8Array of its own), by its path in that folder (DATA_FILES,
// media/... and cd/...). The game reads gamefiles.bin at each start; its buffer moves to the
// game worker.
//
// embedding({env, loadTools}) makes the same with another global object (web/node/embed_test.mjs).
import { playGame } from './game.mjs';
import { Keyboard, layoutForLanguage } from './keys.mjs';
import { OPUS_TYPE, av1Codec } from './movie_player.mjs';
import { checkSaves, importSaves, loadChecker } from './saves.mjs';
import { DEFAULT_SCALING, SCALINGS } from './settings.mjs';
import { FRAME_MAX_HEIGHT, FRAME_MAX_WIDTH } from './shared.mjs';
import { exportEntries, installedLanguage as overlayLanguage, openOverlayStore, saveChanges } from './store.mjs';
import { text } from './texts.mjs';

// The installation languages: the host's code, the game's letter (LANGUAGE.CFG), the name.
export const LANGUAGES = [
  { code: 'en', letter: 'E', name: text('lang.E') },
  { code: 'de', letter: 'G', name: text('lang.G') },
  { code: 'fr', letter: 'F', name: text('lang.F') },
];
export { SCALINGS };
// The MediaSource types of the movies.
export const MEDIA_TYPES = [`video/webm; codecs="${av1Codec(FRAME_MAX_WIDTH, FRAME_MAX_HEIGHT)}"`, OPUS_TYPE];
// The data folder's two files of the base trees; media/ and cd/ hold the movies and the CD music.
export const DATA_FILES = { manifest: 'manifest.json', content: 'gamefiles.bin' };

const letterOf = (code) => LANGUAGES.find((l) => l.code === code)?.letter ?? null;
const codeOf = (letter) => LANGUAGES.find((l) => l.letter === letter)?.code ?? null;

export function embedding({ env = globalThis, loadTools = async () => (await import('./tools.js')).default } = {}) {
  let opening = null, store = null, running = null, checker = null;

  // One connection to the overlay for the page; a page that deletes or upgrades the database
  // waits for it, so it closes then and the next use opens it again.
  const openStore = () => {
    if (!opening) {
      const p = openOverlayStore(env.indexedDB).then((s) => {
        s.db.onversionchange = () => {
          s.close();
          if (opening === p) { opening = null; store = null; }
        };
        store = s;
        return s;
      });
      p.catch(() => { if (opening === p) opening = null; });
      opening = p;
    }
    return opening;
  };
  const loadChecks = () => (checker ??= loadTools().then(loadChecker).catch((e) => { checker = null; throw e; }));
  const notWhileRunning = () => { if (running) throw new Error(text('saves.running')); };
  const files = (entries) => Array.from(entries ?? [], (e) => ({ name: e.path ?? e.name, bytes: e.data ?? e.bytes }));
  const texts = (messages) => messages.map((m) => text(m.key, m.params));

  // The installed language's code, or null before the first start and after a reset: the
  // language is fixed once the game has started.
  async function installedLanguage() {
    return codeOf(overlayLanguage(await (await openStore()).load()));
  }

  // The game in `container`, called from the host's start click (the user activation the
  // AudioContexts and the movies need). The options:
  //   data                  the host's file store (above)
  //   language              the code of a new installation's language (an installed one stays)
  //   volume, scaling       0 to 1 (the gain is its square) and one of SCALINGS
  //   background            the window's focus and blur and setHidden leave the game running
  //   onExit({code, saved}) the game ended: the launcher's exit code, and a promise of null or the
  //                         text of a failed overlay write
  //   onError({title, details})  the game stopped with an error
  //   log(line)             the game's log
  // A canvas (focusable) and the message boxes' <dialog> join the container until the game ends.
  // Keys whose target is the container, its content or the page's body go to the game; the focus
  // on another element lets the held keys go. The game does not take the pointer, the full
  // screen or the keyboard lock.
  async function startGame(container, {
    data, language = null, volume = 1, scaling = DEFAULT_SCALING, background = false,
    onExit = () => {}, onError = () => {}, log = () => {},
  }) {
    if (running) throw new Error('the game is running already');
    const doc = env.document;
    const canvas = doc.createElement('canvas');
    canvas.width = 640;
    canvas.height = 480;
    canvas.tabIndex = 0;
    Object.assign(canvas.style, { display: 'block', outline: 'none' });
    const dialog = doc.createElement('dialog');
    container.append(canvas, dialog);
    const ours = (t) => !t || t === doc || t === doc.body || t === doc.documentElement || !!container.contains?.(t);
    const loading = Promise.all([data.read(DATA_FILES.manifest), data.read(DATA_FILES.content)]).then(([m, content]) => {
      const manifest = JSON.parse(new TextDecoder().decode(m));
      if (content.length !== manifest.gamefiles?.length) {
        throw new Error(`${DATA_FILES.content}: ${content.length} bytes, the manifest names ${manifest.gamefiles?.length}`);
      }
      return { manifest, content };
    });
    running = {};
    let game;
    try {
      game = await playGame(env, doc, {
        container, canvas, dialog, language: letterOf(language) ?? 'E',
        keyboard: new Keyboard(layoutForLanguage(env.navigator?.language)),
        store: openStore(), files: loading, readFile: (path) => data.read(path),
        volume, scaling, background, ownsKey: (e) => ours(e.target), log,
      });
    } catch (e) {
      running = null;
      canvas.remove();
      dialog.remove();
      throw e;
    }
    running = game;
    game.focus();
    game.ended.then((r) => {
      running = null;
      canvas.remove();
      dialog.remove();
      if (r.error) onError({ title: text('game.error'), details: r.error });
      else onExit({ code: r.state, saved: Promise.resolve(game.requests.writeError) });
    });
    return {
      ended: game.ended,
      setVolume: (v) => game.setVolume(v),
      setScaling: (mode) => game.setScaling(mode),
      // A hidden tab: the window is minimized (as Windows reports it) and the sound muted.
      setHidden: (hidden) => {
        if (background) return;
        game.minimize(hidden);
        game.setMuted(hidden);
      },
      focus: () => game.focus(),
      saving: () => game.saving(),
    };
  }

  // Overlay writes that have not completed, of the game or of saves.write and saves.reset.
  const saving = () => (store?.pending.size ?? 0) > 0;

  // The saved games: the files directly in C:\ES2\SAV\ that the game or an import wrote. An
  // import takes the save files by their names (folders do not count) and checks each with
  // tools.wasm; it writes only when all pass, in one transaction, and leaves the other files.
  // While a game runs it holds its own copy, so write and reset refuse then.
  const saves = {
    describe: () => text('saves.embed'),
    async list() {
      return exportEntries(await (await openStore()).load()).map((e) => ({ path: `SAV/${e.name}`, data: e.bytes }));
    },
    // entries: [{path, data}] (a ZIP's). {ok, files: [names], messages: [texts]}; ok when every
    // save file passes and there is at least one.
    async check(entries) {
      const r = await checkSaves(files(entries), await loadChecks());
      return { ok: r.ok && r.files.length > 0, files: r.files.map((f) => f.name), messages: texts(r.messages) };
    },
    // Writes the entries' save files after the same checks; resolves to the result's texts, or
    // rejects with them when nothing was written.
    async write(entries) {
      notWhileRunning();
      const s = await openStore();
      const writes = [];
      const r = await importSaves(files(entries), await loadChecks(), (path, bytes) => { writes.push([path, bytes]); });
      if (!writes.length) throw new Error(texts(r.messages).join(' '));
      notWhileRunning();
      await s.applyAll(saveChanges(writes, await s.load()));
      return texts(r.messages).join(' ');
    },
    // Deletes the installation: the saved games, the game's settings and the language.
    async reset() {
      notWhileRunning();
      await (await openStore()).clear();
    },
  };

  return { installedLanguage, startGame, saving, saves, running: () => running !== null };
}

const embedded = embedding();
export const { installedLanguage, startGame, saving, saves } = embedded;
