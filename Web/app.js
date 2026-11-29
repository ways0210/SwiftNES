// The page around the emulator: drawing, timing, input, and loading ROMs.
// The emulator itself is in swiftnes.js.
import { SwiftNES, Button, ROMError, CrashError, SUPPORTED_MAPPERS, parseHeader } from './swiftnes.js';

const FRAME_MS = 1000 / 60; // SwiftNES targets 60 fps (see the core's README)
const MAX_CATCH_UP = 3; // frames run in one tick at most, after a stall
const DEMO = { url: 'roms/brickbreaker.nes', name: 'BrickBreaker' };
const STORAGE_VOLUME_KEY = 'swiftnes:volume';
const STORAGE_MUTED_KEY = 'swiftnes:muted';
const DEFAULT_VOLUME = 0.8;

const $ = (id) => document.getElementById(id);
const canvas = $('canvas');
const context = canvas.getContext('2d', { alpha: false });
const overlay = $('overlay');
const fileInput = $('file');
const pauseButton = document.querySelector('[data-action="pause"]');
const resetButton = document.querySelector('[data-action="reset"]');
const muteButton = document.querySelector('[data-action="mute"]');
const volumeSlider = $('volume');

let nes = null;
let loaded = null; // { name, bytes }
let paused = false;
let running = false;
let lastTime = null;
let backlog = 0;

let audioContext = null;
let workletNode = null;
let audioInitPromise = null;
let volume = DEFAULT_VOLUME;
let muted = false;

// MARK: - Audio

function loadAudioPreferences() {
  try {
    const storedVolume = Number.parseFloat(localStorage.getItem(STORAGE_VOLUME_KEY));
    if (Number.isFinite(storedVolume) && storedVolume >= 0 && storedVolume <= 1) {
      volume = storedVolume;
    }
    const storedMuted = localStorage.getItem(STORAGE_MUTED_KEY);
    if (storedMuted === 'true' || storedMuted === 'false') {
      muted = storedMuted === 'true';
    }
  } catch {
    // Storage may be blocked in sandboxed or private contexts.
  }
  updateAudioUI();
}

function saveAudioPreferences() {
  try {
    localStorage.setItem(STORAGE_VOLUME_KEY, String(volume));
    localStorage.setItem(STORAGE_MUTED_KEY, String(muted));
  } catch {
    // Ignore storage errors.
  }
}

function effectiveGain() {
  return muted ? 0 : volume;
}

function syncAudioGain() {
  workletNode?.port.postMessage({ type: 'gain', gain: effectiveGain() });
}

function updateAudioUI() {
  const isSilent = muted || volume === 0;
  muteButton.setAttribute('aria-pressed', String(muted));
  muteButton.setAttribute('aria-label', muted ? 'Unmute' : 'Mute');
  muteButton.title = muted ? 'Unmute (M)' : 'Mute (M)';
  muteButton.textContent = isSilent ? '🔇' : '🔊';
  volumeSlider.value = String(volume);
}

function setMuted(value) {
  muted = Boolean(value);
  if (!muted && volume === 0) volume = DEFAULT_VOLUME;
  updateAudioUI();
  saveAudioPreferences();
  syncAudioGain();
}

function setVolume(value) {
  const clamped = Math.max(0, Math.min(1, value));
  if (!Number.isFinite(clamped)) return;
  volume = clamped;
  if (muted && volume > 0) muted = false;
  updateAudioUI();
  saveAudioPreferences();
  syncAudioGain();
}

function clearAudio() {
  workletNode?.port.postMessage({ type: 'clear' });
}

function suspendAudio() {
  clearAudio();
  if (audioContext && audioContext.state === 'running') {
    audioContext.suspend().catch(() => {});
  }
}

function resumeAudio() {
  if (audioContext && audioContext.state === 'suspended' && running && !paused && !document.hidden) {
    audioContext.resume().catch(() => {});
  }
}

function ensureAudio({ resume = true } = {}) {
  const AudioCtx = window.AudioContext ?? window.webkitAudioContext;
  if (!AudioCtx) return Promise.resolve(false);

  if (!audioContext) {
    try {
      audioContext = new AudioCtx();
    } catch (error) {
      console.warn('Web Audio unavailable:', error);
      return Promise.resolve(false);
    }
    nes?.setSampleRate(audioContext.sampleRate);
  }

  if (resume && audioContext.state === 'suspended' && !paused && !document.hidden) {
    audioContext.resume().catch(() => {});
  }

  if (!audioInitPromise) {
    audioInitPromise = (async () => {
      if (!audioContext.audioWorklet) return false;
      try {
        await audioContext.audioWorklet.addModule(new URL('./audio-worklet.js', import.meta.url));
        workletNode = new AudioWorkletNode(audioContext, 'swiftnes-audio', {
          numberOfInputs: 0,
          numberOfOutputs: 1,
          outputChannelCount: [2],
        });
        workletNode.connect(audioContext.destination);
        syncAudioGain();
        nes?.setSampleRate(audioContext.sampleRate);
        return true;
      } catch (error) {
        console.warn('AudioWorklet initialization failed:', error);
        audioInitPromise = null;
        return false;
      }
    })();
  }

  return audioInitPromise;
}

// MARK: - Overlay

function showOverlay(title, detail = '', { actions = false, crash = false } = {}) {
  $('overlay-title').textContent = title;
  $('overlay-detail').textContent = detail;
  $('overlay-actions').hidden = !actions;
  $('crash-actions').hidden = !crash;
  overlay.hidden = false;
}

function hideOverlay() {
  overlay.hidden = true;
}

// MARK: - Loading

async function createEmulator() {
  try {
    nes = await SwiftNES.create();
    if (audioContext) nes.setSampleRate(audioContext.sampleRate);
  } catch (error) {
    console.error(error);
    showOverlay("The emulator couldn't start.", error.message);
    return false;
  }
  return true;
}

async function loadROM(bytes, name) {
  const header = parseHeader(bytes);
  if (!header) {
    showError(`${name} isn't an iNES (.nes) file.`);
    return;
  }

  ensureAudio();

  if (!nes || nes.crashed) {
    if (!(await createEmulator())) return;
  }

  clearAudio();
  try {
    nes.loadROM(bytes);
  } catch (error) {
    if (error instanceof ROMError || error instanceof CrashError) {
      showError(`${name} couldn't be loaded.`, error.message);
      return;
    }
    throw error;
  }
  if (audioContext) nes.setSampleRate(audioContext.sampleRate);

  loaded = { name, bytes };
  clearScreen();
  const unsupported = !SUPPORTED_MAPPERS.has(header.mapper);
  $('now-playing').textContent = unsupported
    ? `${name}: mapper ${header.mapper} isn't supported yet, so it may not run correctly.`
    : name;
  $('now-playing').classList.toggle('warning', unsupported);
  document.title = `${name} · SwiftNES`;

  hideOverlay();
  setPaused(false);
  pauseButton.disabled = false;
  resetButton.disabled = false;
  canvas.focus({ preventScroll: true });
  start();
}

async function loadDemo() {
  try {
    const response = await fetch(DEMO.url);
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    await loadROM(new Uint8Array(await response.arrayBuffer()), DEMO.name);
  } catch (error) {
    showError(`${DEMO.name} couldn't be downloaded.`, error.message);
  }
}

async function loadFile(file) {
  if (!file) return;
  if (file.size > 4 * 1024 * 1024) {
    showError(`${file.name} is too big to be an NES ROM.`);
    return;
  }
  await loadROM(new Uint8Array(await file.arrayBuffer()), file.name.replace(/\.nes$/i, ''));
}

function showError(title, detail = '') {
  // Keep a running game going; the message replaces the "now playing" line.
  if (running && loaded) {
    $('now-playing').textContent = detail ? `${title} ${detail}` : title;
    $('now-playing').classList.add('warning');
  } else {
    showOverlay(title, detail, { actions: true });
  }
}

function showCrash(error) {
  stop();
  suspendAudio();
  pauseButton.disabled = true;
  resetButton.disabled = true;
  console.error(error);
  showOverlay('The emulator crashed.', error.message, { crash: true });
}

async function restart() {
  if (!loaded) {
    showOverlay('Choose a game', '', { actions: true });
    return;
  }
  await loadROM(loaded.bytes, loaded.name);
}

// MARK: - Running

function clearScreen() {
  context.fillStyle = '#000';
  context.fillRect(0, 0, canvas.width, canvas.height);
}

function start() {
  resumeAudio();
  if (running) return;
  running = true;
  lastTime = null;
  backlog = 0;
  resumeAudio();
  requestAnimationFrame(tick);
}

function stop() {
  running = false;
  clearAudio();
}

function tick(time) {
  if (!running) return;
  requestAnimationFrame(tick);
  if (paused || document.hidden) {
    lastTime = null;
    return;
  }

  // Run whole frames at 60 Hz whatever the display's refresh rate, catching
  // up a little after a hiccup but never trying to make up a long stall.
  backlog += lastTime === null ? FRAME_MS : Math.min(time - lastTime, FRAME_MS * MAX_CATCH_UP);
  lastTime = time;

  let ran = 0;
  try {
    while (backlog >= FRAME_MS - 0.5 && ran < MAX_CATCH_UP) {
      const [one, two] = readControllers();
      nes.setButtons(one, two);
      nes.stepFrame();
      if (workletNode) {
        const samples = nes.audio;
        if (samples.length > 0) {
          const copy = new Float32Array(samples);
          workletNode.port.postMessage({ type: 'samples', samples: copy }, [copy.buffer]);
        }
      }
      backlog -= FRAME_MS;
      ran++;
    }
  } catch (error) {
    if (error instanceof CrashError) return showCrash(error);
    throw error;
  }
  if (ran === MAX_CATCH_UP) backlog = 0;
  if (ran > 0) context.putImageData(nes.frame, 0, 0);
}

function setPaused(value) {
  paused = value;
  pauseButton.setAttribute('aria-pressed', String(value));
  pauseButton.textContent = value ? 'Resume' : 'Pause';
  if (value) {
    suspendAudio();
    showOverlay('Paused', 'Press P or Resume to keep playing.');
  } else {
    clearAudio();
    resumeAudio();
    if (!overlay.hidden && $('crash-actions').hidden && $('overlay-actions').hidden) hideOverlay();
  }
}

// MARK: - Input

const KEYS = {
  ArrowUp: Button.UP, KeyW: Button.UP,
  ArrowDown: Button.DOWN, KeyS: Button.DOWN,
  ArrowLeft: Button.LEFT, KeyA: Button.LEFT,
  ArrowRight: Button.RIGHT, KeyD: Button.RIGHT,
  KeyX: Button.A, KeyK: Button.A,
  KeyZ: Button.B, KeyJ: Button.B,
  Enter: Button.START, NumpadEnter: Button.START,
  ShiftLeft: Button.SELECT, ShiftRight: Button.SELECT, Backspace: Button.SELECT,
};

const TOUCH_NAMES = {
  up: Button.UP, down: Button.DOWN, left: Button.LEFT, right: Button.RIGHT,
  a: Button.A, b: Button.B, start: Button.START, select: Button.SELECT,
};

const heldKeys = new Set();
// Buttons pressed since the last frame, so a tap shorter than a frame (or a
// keydown and keyup in the same tick) still reaches the game.
let tapped = 0;
const touches = new Map(); // pointerId → buttons

function isTyping(target) {
  return target instanceof HTMLElement && (target.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(target.tagName));
}

window.addEventListener('keydown', (event) => {
  if (isTyping(event.target)) return;
  // Leave browser and system shortcuts alone (⌘R, ⌘W, Ctrl+Tab, …).
  if (event.metaKey || event.ctrlKey || event.altKey) return;

  if (event.code === 'KeyM') {
    ensureAudio({ resume: running && !paused });
    setMuted(!muted);
    event.preventDefault();
    return;
  }
  if (event.code === 'KeyP' && loaded && !nes?.crashed) {
    const nextPaused = !paused;
    if (!nextPaused) ensureAudio();
    setPaused(nextPaused);
    event.preventDefault();
    return;
  }
  if (event.code in KEYS && loaded) {
    ensureAudio({ resume: running && !paused });
    heldKeys.add(event.code);
    tapped |= KEYS[event.code];
    event.preventDefault(); // arrows would scroll, Backspace would go back in some browsers
  }
});

window.addEventListener('keyup', (event) => heldKeys.delete(event.code));
window.addEventListener('blur', () => {
  heldKeys.clear();
  touches.clear();
  tapped = 0;
});

function gamepadButtons(pad) {
  if (!pad) return 0;
  const pressed = (i) => pad.buttons[i]?.pressed;
  const [x = 0, y = 0] = pad.axes;
  let buttons = 0;
  // Standard mapping: the bottom and left face buttons are B, right and top are A,
  // matching where B and A sit on an NES pad.
  if (pressed(1) || pressed(3)) buttons |= Button.A;
  if (pressed(0) || pressed(2)) buttons |= Button.B;
  if (pressed(8)) buttons |= Button.SELECT;
  if (pressed(9)) buttons |= Button.START;
  if (pressed(12) || y < -0.5) buttons |= Button.UP;
  if (pressed(13) || y > 0.5) buttons |= Button.DOWN;
  if (pressed(14) || x < -0.5) buttons |= Button.LEFT;
  if (pressed(15) || x > 0.5) buttons |= Button.RIGHT;
  return buttons;
}

function readControllers() {
  let one = tapped;
  tapped = 0;
  for (const code of heldKeys) one |= KEYS[code];
  for (const buttons of touches.values()) one |= buttons;

  let two = 0;
  const pads = navigator.getGamepads?.() ?? [];
  const connected = [...pads].filter((pad) => pad?.connected);
  one |= gamepadButtons(connected[0]);
  two |= gamepadButtons(connected[1]);

  return [one, two];
}

// On-screen controls. Pointers are tracked by position rather than by the
// element they went down on, so a thumb can slide from ◀ to ▲ or B to A.
const touchPad = $('touch');

function buttonsAt(x, y) {
  const element = document.elementFromPoint(x, y)?.closest('[data-buttons]');
  if (!element || !touchPad.contains(element)) return 0;
  return element.dataset.buttons.split(' ').reduce((all, name) => all | (TOUCH_NAMES[name] ?? 0), 0);
}

function trackPointer(event) {
  if (!touches.has(event.pointerId) && event.type !== 'pointerdown') return;
  if (event.type === 'pointerdown') ensureAudio({ resume: running && !paused });
  const buttons = buttonsAt(event.clientX, event.clientY);
  touches.set(event.pointerId, buttons);
  tapped |= buttons;
  highlightTouches();
  event.preventDefault();
}

function releasePointer(event) {
  touches.delete(event.pointerId);
  highlightTouches();
}

function highlightTouches() {
  let held = 0;
  for (const buttons of touches.values()) held |= buttons;
  for (const element of touchPad.querySelectorAll('[data-buttons]')) {
    const mask = element.dataset.buttons.split(' ').reduce((all, name) => all | TOUCH_NAMES[name], 0);
    element.classList.toggle('held', (held & mask) === mask);
  }
}

touchPad.addEventListener('pointerdown', trackPointer);
window.addEventListener('pointermove', trackPointer, { passive: false });
window.addEventListener('pointerup', releasePointer);
window.addEventListener('pointercancel', releasePointer);
touchPad.addEventListener('contextmenu', (event) => event.preventDefault());

// MARK: - Toolbar, files, and drag and drop

document.addEventListener('click', (event) => {
  const action = event.target.closest('[data-action]')?.dataset.action;
  switch (action) {
    case 'open':
      ensureAudio({ resume: false });
      fileInput.click();
      break;
    case 'demo':
      ensureAudio();
      loadDemo();
      break;
    case 'mute':
      ensureAudio({ resume: running && !paused });
      setMuted(!muted);
      if (loaded) canvas.focus({ preventScroll: true });
      break;
    case 'pause': {
      const nextPaused = !paused;
      if (!nextPaused) ensureAudio();
      setPaused(nextPaused);
      break;
    }
    case 'reset':
      ensureAudio({ resume: running && !paused });
      clearAudio();
      try {
        nes?.reset();
      } catch (error) {
        if (error instanceof CrashError) showCrash(error);
      }
      canvas.focus({ preventScroll: true });
      break;
    case 'restart':
      ensureAudio();
      restart();
      break;
    case 'fullscreen': {
      const screen = $('screen');
      if (document.fullscreenElement) document.exitFullscreen();
      else (screen.requestFullscreen ?? screen.webkitRequestFullscreen)?.call(screen);
      break;
    }
    default:
      if (event.target === canvas && running && !paused) ensureAudio();
      break;
  }
});

volumeSlider.addEventListener('input', () => {
  ensureAudio({ resume: running && !paused });
  setVolume(Number.parseFloat(volumeSlider.value));
});
volumeSlider.addEventListener('pointerup', () => {
  if (loaded) canvas.focus({ preventScroll: true });
});

fileInput.addEventListener('change', () => {
  loadFile(fileInput.files?.[0]);
  fileInput.value = ''; // so choosing the same file again still loads it
});

const dropTarget = $('drop-target');
let dragDepth = 0;
const hasFiles = (event) => [...(event.dataTransfer?.types ?? [])].includes('Files');

window.addEventListener('dragenter', (event) => {
  if (!hasFiles(event)) return;
  dragDepth++;
  dropTarget.hidden = false;
});
window.addEventListener('dragleave', () => {
  if (--dragDepth <= 0) {
    dragDepth = 0;
    dropTarget.hidden = true;
  }
});
window.addEventListener('dragover', (event) => {
  if (hasFiles(event)) event.preventDefault();
});
window.addEventListener('drop', (event) => {
  if (!hasFiles(event)) return;
  event.preventDefault();
  dragDepth = 0;
  dropTarget.hidden = true;
  loadFile(event.dataTransfer.files[0]);
});

document.addEventListener('visibilitychange', () => {
  lastTime = null;
  backlog = 0;
  if (document.hidden) suspendAudio();
  else resumeAudio();
});

// MARK: - Start

loadAudioPreferences();
clearScreen();

if (await createEmulator()) {
  showOverlay('Choose a game', 'Play the bundled homebrew game, or open a .nes file of your own.', { actions: true });
}
