// The page's stored settings (docs/web_build.md section 13), kept in localStorage: the volume (0
// to 1, set in the game's bar; game.mjs applies its gain to the sound worklet, the CD music and
// the movies) and the scaling of the game's picture (SCALINGS, in the game's bar). A storage that
// is missing, throws or holds something else gives the default.
export const VOLUME_KEY = 'es2.volume';
export const DEFAULT_VOLUME = 1;
export const SCALING_KEY = 'es2.scaling';
// int: whole multiples of device pixels; fit: as large as fits, square pixels; stretch: the whole
// window. The -smooth variants filter the pixels instead of repeating them.
export const SCALINGS = ['int', 'fit', 'fit-smooth', 'stretch', 'stretch-smooth'];
export const DEFAULT_SCALING = 'int';

// The gain of a volume: its square, so that equal steps of the slider sound about equally loud.
export const gainOf = (volume) => volume * volume;

const read = (storage, key) => {
  try {
    return storage?.getItem(key) ?? null;
  } catch {
    return null;
  }
};

const write = (storage, key, value) => {
  try {
    storage?.setItem(key, value);
  } catch {
    // the value holds for this page only
  }
};

export function loadVolume(storage) {
  const raw = read(storage, VOLUME_KEY);
  if (raw === null || raw === '') return DEFAULT_VOLUME;
  const v = Number(raw);
  return Number.isFinite(v) && v >= 0 && v <= 1 ? v : DEFAULT_VOLUME;
}

export function saveVolume(storage, volume) {
  write(storage, VOLUME_KEY, String(volume));
}

export function loadScaling(storage) {
  const raw = read(storage, SCALING_KEY);
  return SCALINGS.includes(raw) ? raw : DEFAULT_SCALING;
}

export function saveScaling(storage, scaling) {
  write(storage, SCALING_KEY, scaling);
}

// The canvas's CSS size for a picture of width x height in a box of boxWidth x boxHeight CSS
// pixels at devicePixelRatio dpr. 'int' keeps a whole number of device pixels per picture pixel
// (at least 1); below 1 it fits like 'fit'.
export function scaledSize(scaling, width, height, boxWidth, boxHeight, dpr = 1) {
  if (scaling.startsWith('stretch')) return { width: boxWidth, height: boxHeight };
  let s = Math.min(boxWidth * dpr / width, boxHeight * dpr / height);
  if (scaling === 'int' && s >= 1) s = Math.floor(s);
  return { width: width * s / dpr, height: height * s / dpr };
}

export const isSmooth = (scaling) => scaling.endsWith('-smooth');
