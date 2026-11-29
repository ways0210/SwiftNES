import SwiftNES

// The JavaScript side of the C ABI below lives in `Web/swiftnes.js`.
//
// The module is a WASI reactor: the host calls `_initialize` once, then these
// exports for as long as the page is open. Nothing here blocks or keeps time;
// the page calls `nes_step_frame` from `requestAnimationFrame`.
//
// WebAssembly is single threaded, so the globals are only ever touched from
// the one thread that calls into the module.

/// Status codes returned to JavaScript. Keep them in sync with `Status` in
/// `Web/swiftnes.js`.
enum Status: Int32 {
    case ok = 0
    case noCartridge = 1
    case invalidHeader = 2
    case invalidROM = 3
    case unsupportedMapper = 4
}

private nonisolated(unsafe) var nes = NES()

/// The finished frame as RGBA bytes (one `0xAABBGGRR` word per pixel on a
/// little-endian host), which JavaScript wraps in an `ImageData` without
/// copying.
private nonisolated(unsafe) let frameBuffer: UnsafeMutablePointer<UInt32> = {
    let buffer = UnsafeMutablePointer<UInt32>.allocate(capacity: NES.PPU.Frame.pixelCount)
    buffer.initialize(repeating: 0xFF00_0000, count: NES.PPU.Frame.pixelCount)
    return buffer
}()

/// Capacity of the reusable mono Float32 PCM transfer buffer (several frames
/// at up to 96 kHz).
private let audioBufferCapacity = 4096

/// Mono Float32 PCM audio samples produced by the most recent `nes_step_frame`.
private nonisolated(unsafe) let audioBuffer: UnsafeMutablePointer<Float> = {
    let buffer = UnsafeMutablePointer<Float>.allocate(capacity: audioBufferCapacity)
    buffer.initialize(repeating: 0, count: audioBufferCapacity)
    return buffer
}()

private nonisolated(unsafe) var audioSampleCount: Int32 = 0
private nonisolated(unsafe) var configuredSampleRate: Double = NES.APU.defaultSampleRate

private nonisolated(unsafe) var scratchAudioSamples: [Float] = {
    var samples: [Float] = []
    samples.reserveCapacity(audioBufferCapacity)
    return samples
}()

private func clearFrame() {
    frameBuffer.initialize(repeating: 0xFF00_0000, count: NES.PPU.Frame.pixelCount)
}

// MARK: - Memory

/// Allocates `count` bytes for the host to copy a ROM into.
@_expose(wasm, "nes_alloc")
@_cdecl("nes_alloc")
public func nesAlloc(_ count: Int32) -> UnsafeMutableRawPointer? {
    guard count > 0 else { return nil }
    return UnsafeMutableRawPointer.allocate(byteCount: Int(count), alignment: 16)
}

@_expose(wasm, "nes_free")
@_cdecl("nes_free")
public func nesFree(_ pointer: UnsafeMutableRawPointer?) {
    pointer?.deallocate()
}

// MARK: - Cartridge

/// Loads an iNES image from `count` bytes at `bytes` and resets the console.
/// The host still owns `bytes` and can free it as soon as this returns.
@_expose(wasm, "nes_load_rom")
@_cdecl("nes_load_rom")
public func nesLoadROM(_ bytes: UnsafePointer<UInt8>?, _ count: Int32) -> Int32 {
    guard let bytes, count > 0 else { return Status.invalidHeader.rawValue }
    let rom = Array(UnsafeBufferPointer(start: bytes, count: Int(count)))

    // The core slices PRG and CHR by the header's sizes without checking them
    // against the file, so a truncated file would trap. Catch it here instead.
    if rom.count >= 16 {
        let expected = 16 + Int(rom[4]) * 16 * 1024 + Int(rom[5]) * 8 * 1024
            + ((rom[6] & 0x04) != 0 ? 512 : 0)
        guard rom.count >= expected else { return Status.invalidROM.rawValue }
    }

    do {
        let cartridge = try NES.Cartridge(bytes: trainerless(rom))
        // A fresh console rather than `load(cartridge:)`, so RAM, the PPU and
        // the held buttons from the previous game don't carry over.
        nes = NES(cartridge: cartridge)
        nes.apu.configureAudio(sampleRate: configuredSampleRate)
        clearFrame()
        audioSampleCount = 0
        return Status.ok.rawValue
    } catch NESError.cartridge(.unsupportedMapper) {
        return Status.unsupportedMapper.rawValue
    } catch {
        return Status.invalidHeader.rawValue
    }
}

/// The core doesn't skip the optional 512-byte trainer, so drop it here.
private func trainerless(_ rom: [UInt8]) -> [UInt8] {
    guard rom.count > 16, (rom[6] & 0x04) != 0 else { return rom }
    var header = Array(rom[0..<16])
    header[6] &= ~0x04
    return header + rom[(16 + 512)...]
}

@_expose(wasm, "nes_unload")
@_cdecl("nes_unload")
public func nesUnload() {
    nes = NES()
    nes.apu.configureAudio(sampleRate: configuredSampleRate)
    clearFrame()
    audioSampleCount = 0
}

@_expose(wasm, "nes_reset")
@_cdecl("nes_reset")
public func nesReset() {
    nes.reset()
    audioSampleCount = 0
}

// MARK: - Running

/// Sets the buttons held on both controllers. Each byte is a
/// `NES.Controller.Button` raw value: A, B, Select, Start, Up, Down, Left,
/// Right from bit 0 to bit 7.
@_expose(wasm, "nes_set_buttons")
@_cdecl("nes_set_buttons")
public func nesSetButtons(_ playerOne: Int32, _ playerTwo: Int32) {
    nes.setInputs(
        playerOne: .init(rawValue: UInt8(truncatingIfNeeded: playerOne)),
        playerTwo: .init(rawValue: UInt8(truncatingIfNeeded: playerTwo))
    )
}

/// Runs the console until the PPU finishes a frame, then copies the video frame
/// and drained APU audio samples into their transfer buffers.
@_expose(wasm, "nes_step_frame")
@_cdecl("nes_step_frame")
public func nesStepFrame() -> Int32 {
    let frame: NES.PPU.Frame
    do {
        frame = try nes.stepFrame()
    } catch {
        audioSampleCount = 0
        return Status.noCartridge.rawValue
    }

    frame.data.withUnsafeBufferPointer { rgb in
        for index in 0..<min(rgb.count, NES.PPU.Frame.pixelCount) {
            let pixel = rgb[index]
            // 0x00RRGGBB → 0xFFBBGGRR, which is R, G, B, A in memory.
            frameBuffer[index] = 0xFF00_0000
                | ((pixel & 0xFF) << 16)
                | (pixel & 0xFF00)
                | ((pixel >> 16) & 0xFF)
        }
    }

    nes.apu.drainAudioSamples(into: &scratchAudioSamples)
    let copiedCount = min(scratchAudioSamples.count, audioBufferCapacity)
    if copiedCount > 0 {
        scratchAudioSamples.withUnsafeBufferPointer { source in
            guard let baseAddress = source.baseAddress else { return }
            audioBuffer.update(from: baseAddress, count: copiedCount)
        }
    }
    audioSampleCount = Int32(copiedCount)
    return Status.ok.rawValue
}

/// The address of the RGBA frame buffer (256 × 240 × 4 bytes).
@_expose(wasm, "nes_frame_buffer")
@_cdecl("nes_frame_buffer")
public func nesFrameBuffer() -> UnsafeMutableRawPointer {
    UnsafeMutableRawPointer(frameBuffer)
}

@_expose(wasm, "nes_frame_width")
@_cdecl("nes_frame_width")
public func nesFrameWidth() -> Int32 { Int32(NES.PPU.Frame.width) }

@_expose(wasm, "nes_frame_height")
@_cdecl("nes_frame_height")
public func nesFrameHeight() -> Int32 { Int32(NES.PPU.Frame.height) }

// MARK: - Audio

/// Configures the APU output sample rate in Hz (e.g. 44100 or 48000).
@_expose(wasm, "nes_set_sample_rate")
@_cdecl("nes_set_sample_rate")
public func nesSetSampleRate(_ sampleRate: Int32) {
    guard sampleRate > 0 else { return }
    configuredSampleRate = Double(sampleRate)
    nes.apu.configureAudio(sampleRate: configuredSampleRate)
}

/// The address of the mono Float32 PCM audio buffer for the most recent frame.
@_expose(wasm, "nes_audio_buffer")
@_cdecl("nes_audio_buffer")
public func nesAudioBuffer() -> UnsafeMutableRawPointer {
    UnsafeMutableRawPointer(audioBuffer)
}

/// The number of valid Float32 samples in `nes_audio_buffer()` from the last frame.
@_expose(wasm, "nes_audio_sample_count")
@_cdecl("nes_audio_sample_count")
public func nesAudioSampleCount() -> Int32 {
    audioSampleCount
}
