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
        clearFrame()
        return Status.ok.rawValue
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
    clearFrame()
}

@_expose(wasm, "nes_reset")
@_cdecl("nes_reset")
public func nesReset() {
    nes.reset()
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

/// Runs the console until the PPU finishes a frame, then copies it into the
/// frame buffer.
@_expose(wasm, "nes_step_frame")
@_cdecl("nes_step_frame")
public func nesStepFrame() -> Int32 {
    let frame: NES.PPU.Frame
    do {
        frame = try nes.stepFrame()
    } catch {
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
