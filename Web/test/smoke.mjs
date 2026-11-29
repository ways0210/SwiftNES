// Headless check of the Wasm core: node Web/test/smoke.mjs <rom.nes> [frames]
// Runs the ROM, presses Start partway through, and reports speed and whether
// the picture changed. Writes the last frame as a PPM next to the ROM's name
// in $OUT_DIR (default: the current directory) so it can be looked at.
import { readFile, writeFile } from 'node:fs/promises';
import { basename } from 'node:path';
import { SwiftNES, Button, parseHeader } from '../swiftnes.js';

const [romPath, framesArg] = process.argv.slice(2);
if (!romPath) {
  console.error('usage: node Web/test/smoke.mjs <rom.nes> [frames]');
  process.exit(2);
}
const frames = Number(framesArg ?? 600);
const rom = await readFile(romPath);
const wasm = await readFile(new URL('../swiftnes.wasm', import.meta.url));

// Node's fetch can't read file: URLs, so hand it the bytes.
globalThis.fetch = async () => new Response(wasm, { headers: { 'Content-Type': 'application/wasm' } });

const nes = await SwiftNES.create();
console.log('header', parseHeader(rom));
if (typeof nes.setSampleRate === 'function') {
  nes.setSampleRate(44100);
}
nes.loadROM(rom);

const hash = (data) => {
  let h = 2166136261;
  for (let i = 0; i < data.length; i += 4) h = Math.imul(h ^ data[i] ^ (data[i + 1] << 8) ^ (data[i + 2] << 16), 16777619);
  return h >>> 0;
};

const distinct = new Set();
let totalAudioSamples = 0;
const start = performance.now();
for (let i = 0; i < frames; i++) {
  // Tap Start a few times so title screens move on.
  const pressing = i % 120 >= 100 && i % 120 < 108;
  nes.setButtons(pressing ? Button.START : 0);
  const frame = nes.stepFrame();
  if (i % 30 === 0) distinct.add(hash(frame.data));

  const audio = nes.audio;
  totalAudioSamples += audio.length;
  for (let s = 0; s < audio.length; s++) {
    const sample = audio[s];
    if (!Number.isFinite(sample) || sample < -1.05 || sample > 1.05) {
      throw new Error(`Invalid audio sample ${sample} at frame ${i}, index ${s}`);
    }
  }
}
const ms = performance.now() - start;
const avgSamplesPerFrame = frames > 0 ? totalAudioSamples / frames : 0;
console.log(`${frames} frames in ${ms.toFixed(0)} ms: ${(frames / (ms / 1000)).toFixed(1)} fps (${(ms / frames).toFixed(2)} ms/frame)`);
console.log(`distinct sampled frames: ${distinct.size}`);
console.log(`audio samples: ${totalAudioSamples} total (${avgSamplesPerFrame.toFixed(2)} samples/frame)`);

const { data, width, height } = nes.frame;
const ppm = Buffer.alloc(15 + width * height * 3);
const head = `P6\n${width} ${height}\n255\n`;
ppm.write(head);
let o = head.length;
for (let i = 0; i < data.length; i += 4) {
  ppm[o++] = data[i];
  ppm[o++] = data[i + 1];
  ppm[o++] = data[i + 2];
}
const out = `${process.env.OUT_DIR ?? '.'}/${basename(romPath, '.nes')}.ppm`;
await writeFile(out, ppm.subarray(0, o));
console.log('wrote', out);
