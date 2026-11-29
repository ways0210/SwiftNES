// SwiftNES in the browser: loads the WebAssembly core built by `Wasm/build.sh`
// and wraps its C ABI (Wasm/Sources/SwiftNESWasm/Exports.swift) in a small
// class. It has no dependencies and no DOM code, so any page (or Node, for
// tests) can drive it.

export const FRAME_WIDTH = 256;
export const FRAME_HEIGHT = 240;

/** Bits of a controller byte, matching `NES.Controller.Button`. */
export const Button = Object.freeze({
  A: 1 << 0,
  B: 1 << 1,
  SELECT: 1 << 2,
  START: 1 << 3,
  UP: 1 << 4,
  DOWN: 1 << 5,
  LEFT: 1 << 6,
  RIGHT: 1 << 7,
});

/** Status codes returned by the core. Keep in sync with `Status` in Exports.swift. */
const Status = Object.freeze({ OK: 0, NO_CARTRIDGE: 1, INVALID_HEADER: 2, INVALID_ROM: 3, UNSUPPORTED_MAPPER: 4 });

const EMPTY_AUDIO = new Float32Array(0);

/** iNES mappers the core implements (NROM, MMC1, UxROM, CNROM, MMC3, AxROM). */
export const SUPPORTED_MAPPERS = new Set([0, 1, 2, 3, 4, 7]);

export class ROMError extends Error {}

/** The core hit a `fatalError` (or another trap). The instance can't be used again. */
export class CrashError extends Error {
  constructor(message, cause) {
    super(message, { cause });
    this.name = 'CrashError';
  }
}

/**
 * Reads the iNES header. Returns null if `bytes` isn't an iNES file.
 * @param {Uint8Array} bytes
 */
export function parseHeader(bytes) {
  if (bytes.length < 16 || bytes[0] !== 0x4e || bytes[1] !== 0x45 || bytes[2] !== 0x53 || bytes[3] !== 0x1a) {
    return null;
  }
  const isNES2 = (bytes[7] & 0x0c) === 0x08;
  return {
    mapper: (bytes[6] >> 4) | (bytes[7] & 0xf0) | (isNES2 ? (bytes[8] & 0x0f) << 8 : 0),
    prgBanks: bytes[4],
    chrBanks: bytes[5],
    mirroring: bytes[6] & 0x08 ? 'four-screen' : bytes[6] & 0x01 ? 'vertical' : 'horizontal',
    battery: (bytes[6] & 0x02) !== 0,
    trainer: (bytes[6] & 0x04) !== 0,
    format: isNES2 ? 'NES 2.0' : 'iNES',
  };
}

/**
 * The handful of WASI calls the Swift runtime makes. There's no file system:
 * stdout and stderr go to `onOutput`, and everything else reports "bad file".
 */
function makeWASI(getMemory, onOutput) {
  const EBADF = 8;
  const ESPIPE = 70;
  const decoder = new TextDecoder();
  const pending = { 1: '', 2: '' };

  const view = () => new DataView(getMemory().buffer);
  const bytes = () => new Uint8Array(getMemory().buffer);

  const flush = (fd, text) => {
    pending[fd] += text;
    const lines = pending[fd].split('\n');
    pending[fd] = lines.pop();
    for (const line of lines) onOutput(fd, line);
  };

  return {
    imports: {
      args_get: () => 0,
      args_sizes_get: (argc, argvBufSize) => {
        view().setUint32(argc, 0, true);
        view().setUint32(argvBufSize, 0, true);
        return 0;
      },
      environ_get: () => 0,
      environ_sizes_get: (count, bufSize) => {
        view().setUint32(count, 0, true);
        view().setUint32(bufSize, 0, true);
        return 0;
      },
      fd_write: (fd, iovs, iovsLen, nwritten) => {
        const dv = view();
        const mem = bytes();
        let written = 0;
        let text = '';
        for (let i = 0; i < iovsLen; i++) {
          const ptr = dv.getUint32(iovs + i * 8, true);
          const len = dv.getUint32(iovs + i * 8 + 4, true);
          text += decoder.decode(mem.subarray(ptr, ptr + len));
          written += len;
        }
        if (fd === 1 || fd === 2) flush(fd, text);
        dv.setUint32(nwritten, written, true);
        return fd === 1 || fd === 2 ? 0 : EBADF;
      },
      fd_read: (fd, iovs, iovsLen, nread) => {
        view().setUint32(nread, 0, true);
        return fd === 0 ? 0 : EBADF;
      },
      fd_fdstat_get: (fd, stat) => {
        if (fd > 2) return EBADF;
        const dv = view();
        dv.setUint8(stat, 2); // character device
        dv.setUint16(stat + 2, 0, true);
        dv.setBigUint64(stat + 8, 0xffffffffn, true);
        dv.setBigUint64(stat + 16, 0n, true);
        return 0;
      },
      fd_close: () => 0,
      fd_seek: () => ESPIPE,
      fd_prestat_get: () => EBADF, // no preopened directories
      fd_prestat_dir_name: () => EBADF,
      path_open: () => EBADF,
      random_get: (ptr, len) => {
        crypto.getRandomValues(bytes().subarray(ptr, ptr + len));
        return 0;
      },
      proc_exit: (code) => {
        throw new CrashError(`The emulator exited with code ${code}.`);
      },
    },
    /** Whatever was written to stderr since the last newline. */
    pendingError: () => pending[2],
  };
}

let modulePromise = null;

/** Compiles the core once per page; every `SwiftNES` shares the module. */
function compileModule(url) {
  modulePromise ??= (async () => {
    const response = await fetch(url);
    if (!response.ok) throw new Error(`Couldn't load ${url} (HTTP ${response.status}).`);
    if (WebAssembly.compileStreaming && response.headers.get('Content-Type')?.startsWith('application/wasm')) {
      return WebAssembly.compileStreaming(response);
    }
    return WebAssembly.compile(await response.arrayBuffer());
  })().catch((error) => {
    modulePromise = null; // let a later call retry
    throw error;
  });
  return modulePromise;
}

export class SwiftNES {
  #exports;
  #memory;
  #frame = null;
  #frameBuffer = null;
  #stderr = [];
  #wasi;
  crashed = null;

  /**
   * Instantiates a fresh console.
   * @param {object} [options]
   * @param {string | URL} [options.wasmURL] where `swiftnes.wasm` is served from.
   * @param {(level: 'log' | 'error', line: string) => void} [options.onLog]
   */
  static async create({ wasmURL = new URL('./swiftnes.wasm', import.meta.url), onLog } = {}) {
    const module = await compileModule(wasmURL);
    const nes = new SwiftNES();
    nes.#wasi = makeWASI(
      () => nes.#memory,
      (fd, line) => {
        if (fd === 2) {
          nes.#stderr.push(line);
          if (nes.#stderr.length > 20) nes.#stderr.shift();
        }
        (onLog ?? defaultLog)(fd === 2 ? 'error' : 'log', line);
      },
    );
    const instance = await WebAssembly.instantiate(module, { wasi_snapshot_preview1: nes.#wasi.imports });
    nes.#exports = instance.exports;
    nes.#memory = instance.exports.memory;
    nes.#exports._initialize();
    return nes;
  }

  /**
   * Inserts a cartridge and powers on. Throws `ROMError` if the core rejects it.
   * @param {Uint8Array | ArrayBuffer} rom an iNES (.nes) image
   */
  loadROM(rom) {
    const bytes = rom instanceof Uint8Array ? rom : new Uint8Array(rom);
    const header = parseHeader(bytes);
    if (!header) throw new ROMError("That isn't an iNES (.nes) file.");

    const status = this.#call(() => {
      const ptr = this.#exports.nes_alloc(bytes.length);
      try {
        new Uint8Array(this.#memory.buffer, ptr, bytes.length).set(bytes);
        return this.#exports.nes_load_rom(ptr, bytes.length);
      } finally {
        this.#exports.nes_free(ptr);
      }
    });
    if (status === Status.INVALID_ROM) throw new ROMError('The file is shorter than its header says. It may be truncated.');
    if (status === Status.UNSUPPORTED_MAPPER) throw new ROMError(`This ROM uses mapper ${header.mapper}, which isn't supported.`);
    if (status !== Status.OK) throw new ROMError("The emulator couldn't read this ROM's header.");
    return header;
  }

  /** Removes the cartridge. */
  unload() {
    this.#call(() => this.#exports.nes_unload());
  }

  /** Presses the console's reset button. */
  reset() {
    this.#call(() => this.#exports.nes_reset());
  }

  /**
   * Sets the buttons held on each controller (see `Button`).
   * @param {number} playerOne
   * @param {number} [playerTwo]
   */
  setButtons(playerOne, playerTwo = 0) {
    this.#call(() => this.#exports.nes_set_buttons(playerOne & 0xff, playerTwo & 0xff));
  }

  /**
   * Configures the APU output sample rate in Hz (e.g. 44100 or 48000).
   * No-ops cleanly if the loaded Wasm binary predates audio exports.
   * @param {number} sampleRate
   */
  setSampleRate(sampleRate) {
    if (typeof this.#exports.nes_set_sample_rate !== 'function') return;
    if (!Number.isFinite(sampleRate) || sampleRate <= 0) return;
    this.#call(() => this.#exports.nes_set_sample_rate(sampleRate | 0));
  }

  /**
   * Runs one frame. Returns an `ImageData` that views the core's frame buffer
   * directly: draw it before the next `stepFrame()`, which overwrites it.
   */
  stepFrame() {
    const status = this.#call(() => this.#exports.nes_step_frame());
    if (status === Status.NO_CARTRIDGE) throw new ROMError('No cartridge is loaded.');
    return this.frame;
  }

  /** The most recent frame (see `stepFrame()`). */
  get frame() {
    // Growing memory replaces the buffer, so rebuild the view when that happens.
    if (this.#frameBuffer !== this.#memory.buffer) {
      const ptr = this.#exports.nes_frame_buffer();
      const pixels = new Uint8ClampedArray(this.#memory.buffer, ptr, FRAME_WIDTH * FRAME_HEIGHT * 4);
      this.#frame = typeof ImageData === 'undefined' ? { data: pixels, width: FRAME_WIDTH, height: FRAME_HEIGHT } : new ImageData(pixels, FRAME_WIDTH, FRAME_HEIGHT);
      this.#frameBuffer = this.#memory.buffer;
    }
    return this.#frame;
  }

  /**
   * Mono Float32 PCM samples from the most recent `stepFrame()`. Views the
   * core's transfer buffer directly: copy or transfer it before the next
   * `stepFrame()`, which overwrites it.
   */
  get audio() {
    if (
      this.crashed ||
      typeof this.#exports.nes_audio_buffer !== 'function' ||
      typeof this.#exports.nes_audio_sample_count !== 'function'
    ) {
      return EMPTY_AUDIO;
    }
    const count = this.#exports.nes_audio_sample_count();
    if (count <= 0) return EMPTY_AUDIO;
    const ptr = this.#exports.nes_audio_buffer();
    return new Float32Array(this.#memory.buffer, ptr, count);
  }

  #call(body) {
    if (this.crashed) throw this.crashed;
    try {
      return body();
    } catch (error) {
      if (error instanceof WebAssembly.RuntimeError || error instanceof CrashError) {
        const lines = [...this.#stderr, this.#wasi.pendingError()].filter(Boolean);
        // Swift prints "Fatal error: <message>" (with a file and line) just before trapping.
        const fatal = lines.findLast((line) => /fatal error/i.test(line)) ?? lines.at(-1);
        this.crashed = new CrashError(fatal ? fatal.trim() : `The emulator crashed (${error.message}).`, error);
        throw this.crashed;
      }
      throw error;
    }
  }
}

function defaultLog(level, line) {
  if (level === 'error') console.error(`[SwiftNES] ${line}`);
  else console.log(`[SwiftNES] ${line}`);
}
