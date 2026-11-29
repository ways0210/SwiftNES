// AudioWorkletProcessor for SwiftNES mono PCM playback.
// Receives Float32 sample chunks from the main thread via MessagePort and
// streams them to the audio output with bounded latency and click-free
// underrun/gain smoothing.

const RING_CAPACITY = 16384; // power of two
const RING_MASK = RING_CAPACITY - 1;
const MAX_LATENCY_SECONDS = 0.12; // ~120 ms cap
const UNDERRUN_DECAY = 0.85; // smooth ramp toward 0 on underrun (~0.6 ms)
const GAIN_SMOOTHING = 0.05; // smooth gain changes to avoid mute/volume clicks
const SILENCE_EPSILON = 1e-5;

class SwiftNESAudioProcessor extends AudioWorkletProcessor {
  constructor() {
    super();
    const sr = typeof sampleRate === 'number' && sampleRate > 0 ? sampleRate : 44100;
    this.maxBuffered = Math.min(RING_CAPACITY, Math.max(1024, Math.round(sr * MAX_LATENCY_SECONDS)));
    this.ring = new Float32Array(RING_CAPACITY);
    this.readIndex = 0;
    this.writeIndex = 0;
    this.buffered = 0;
    this.targetGain = 1.0;
    this.currentGain = 1.0;
    this.lastOutputSample = 0.0;

    this.port.onmessage = (event) => {
      const msg = event.data;
      if (!msg || typeof msg !== 'object') return;
      switch (msg.type) {
        case 'samples':
          this.enqueue(msg.samples);
          break;
        case 'clear':
          this.readIndex = 0;
          this.writeIndex = 0;
          this.buffered = 0;
          break;
        case 'gain':
          if (typeof msg.gain === 'number' && Number.isFinite(msg.gain)) {
            this.targetGain = Math.max(0, Math.min(1, msg.gain));
          }
          break;
      }
    };
  }

  enqueue(samples) {
    if (!samples || samples.length === 0) return;

    let src = samples;
    if (src.length >= this.maxBuffered) {
      // Chunk alone exceeds latency cap: keep only the newest samples.
      this.readIndex = 0;
      this.writeIndex = 0;
      this.buffered = 0;
      const start = src.length - this.maxBuffered;
      src = src instanceof Float32Array ? src.subarray(start) : src.slice(start);
    } else {
      const overflow = this.buffered + src.length - this.maxBuffered;
      if (overflow > 0) {
        // Drop oldest buffered samples so latency never grows unbounded.
        this.readIndex = (this.readIndex + overflow) & RING_MASK;
        this.buffered -= overflow;
      }
    }

    const len = src.length;
    if (src instanceof Float32Array) {
      const firstPart = Math.min(len, RING_CAPACITY - this.writeIndex);
      this.ring.set(src.subarray(0, firstPart), this.writeIndex);
      if (firstPart < len) {
        this.ring.set(src.subarray(firstPart), 0);
      }
      this.writeIndex = (this.writeIndex + len) & RING_MASK;
    } else {
      for (let i = 0; i < len; i++) {
        this.ring[this.writeIndex] = src[i];
        this.writeIndex = (this.writeIndex + 1) & RING_MASK;
      }
    }
    this.buffered += len;
  }

  process(_inputs, outputs) {
    const output = outputs[0];
    if (!output || output.length === 0) return true;

    const primary = output[0];
    const frameCount = primary.length;

    for (let i = 0; i < frameCount; i++) {
      const gainDelta = this.targetGain - this.currentGain;
      if (gainDelta > SILENCE_EPSILON || gainDelta < -SILENCE_EPSILON) {
        this.currentGain += gainDelta * GAIN_SMOOTHING;
      } else {
        this.currentGain = this.targetGain;
      }

      if (this.buffered > 0) {
        const sample = this.ring[this.readIndex] * this.currentGain;
        this.readIndex = (this.readIndex + 1) & RING_MASK;
        this.buffered--;
        primary[i] = sample;
        this.lastOutputSample = sample;
      } else {
        // Underrun: ramp last output sample smoothly toward 0 to avoid clicks.
        if (this.lastOutputSample > SILENCE_EPSILON || this.lastOutputSample < -SILENCE_EPSILON) {
          this.lastOutputSample *= UNDERRUN_DECAY;
          if (this.lastOutputSample <= SILENCE_EPSILON && this.lastOutputSample >= -SILENCE_EPSILON) {
            this.lastOutputSample = 0.0;
          }
        } else {
          this.lastOutputSample = 0.0;
        }
        primary[i] = this.lastOutputSample;
      }
    }

    for (let ch = 1; ch < output.length; ch++) {
      output[ch].set(primary);
    }

    return true;
  }
}

registerProcessor('swiftnes-audio', SwiftNESAudioProcessor);
