# SwiftNES

A Nintendo Entertainment System (NES) emulator core written in Swift. This package provides the core emulation functionality for the SwiftNES Frontend. The goal of this project is to deepen understanding of system architecture, assembly language, and the inner workings of the NES by accurately replicating its functionality.

## Features

### Currently implemented

- Complete MOS 6502 CPU emulation with:
  - All official opcodes
  - Cycle-accurate timing
  - Memory management unit (MMU)
  - Full test suite
- Picture Processing Unit (PPU) with:
  - Core rendering pipeline
  - Background and sprite rendering
  - Palette management
- Audio Processing Unit (APU) with:
  - All 5 hardware channels (Pulse 1 & 2, Triangle, Noise, DMC)
  - 4-step / 5-step Frame Counter, Length Counters, Envelopes, and Sweep units
  - Non-linear hardware mixer, analog RC filter chain (90 Hz / 440 Hz HPF, 14 kHz LPF), and configurable PCM resampling
  - Level-triggered APU Frame & DMC IRQs and DMC DMA memory reader
- Standard controller input for both players
- Cartridge support for the core NES mapper set:
  - Mapper 0 (NROM)
  - Mapper 1 (MMC1 / SxROM)
  - Mapper 2 (UxROM)
  - Mapper 3 (CNROM)
  - Mapper 4 (MMC3 / TxROM)
  - Mapper 7 (AxROM)
  - Mapper 91 (J.Y. Company JY830623C / YY840238C; EJ-006-1)

### Under Development

The emulator is still in development, and several key components are not yet implemented:

- [ ] Battery-backed save support
- [ ] Debug tooling
  - [ ] Assembler
  - [ ] Disassembler
  - [ ] Memory visualizer & manipulator

### Not Currently Planned

- **Additional mappers**: Mappers 0, 1, 2, 3, 4, 7, and 91 are currently supported. Other niche or expansion mappers (such as MMC2, MMC5, VRC6/VRC7, Sunsoft FME-7, or Color Dreams) may be added in the future.
- **Highly unstable 6502 illegal opcodes** as described by [masswerk](https://www.masswerk.at/nowgobang/2021/6502-illegal-opcodes).
  
## Technical Implementation Details

### CPU/PPU/APU Synchronization

This emulator uses instruction-level synchronization rather than cycle-accurate emulation. While the original NES hardware runs all components (CPU, PPU, APU) off a single master clock, this emulator completes an entire CPU instruction before updating other components. After each CPU instruction, the PPU and APU are advanced by the corresponding number of cycles.

This simplifies the implementation and makes debugging easier while maintaining sufficient accuracy. Timing-critical operations (like VBlank) occur at scanline/frame boundaries rather than individual cycles, so this approach preserves the necessary timing relationships for video and audio output.

### Frame Rate

The original NES runs at 60.1 FPS, but this emulator targets 60 FPS to match modern displays. This results in the emulator running ~0.17% slower than original hardware. This difference is imperceptible during gameplay, and avoids potential frame skips from trying to maintain 60.1 FPS on 60 Hz displays.

### Other Timing Considerations

- Audio timing: The APU is stepped in instruction-sized chunks rather than interleaved mid-instruction, and its resampler is aligned to the 60 FPS target to avoid buffer drift
- Input polling: Controller input is sampled when the CPU reads $4016/$4017, at instruction granularity rather than on the exact cycle
- DMA transfers: OAM DMA and DMC DMA transfers happen atomically from the CPU's perspective rather than interleaved cycle-by-cycle, with the corresponding stall cycles billed to CPU/PPU/APU timing

## Installation

### Requirements

- iOS 18.0+
- macOS 15.0+
- watchOS 11.0+
- visionOS 2.0+
- tvOS 18.0+
- Swift 6.0+

### Swift Package Manager

#### Add to your app

1. In Xcode, open your project and navigate to File → Swift Packages → Add Package Dependency...
2. Paste the repository URL (https://github.com/mazjap/SwiftNES.git) and click Next.
3. For Rules, select Version (Up to Next Major) and click Next.
4. Select `SwiftNES` (core emulator) and optionally `SwiftNESRunner` (async runner for hosted platforms), then click Finish.

[More information](https://developer.apple.com/documentation/xcode/adding-package-dependencies-to-your-app)

#### Add to your package

Add SwiftNES as a dependency in your Package.swift file:
```swift
dependencies: [
    .package(url: "https://github.com/mazjap/SwiftNES.git", branch: "main")
]
```

Then add the products you need to your target dependencies:
```swift
targets: [
    .target(
        name: "YourTarget",
        dependencies: [
            .product(name: "SwiftNES", package: "SwiftNES"),
            // Optional: async Task + ContinuousClock runner for hosted platforms
            .product(name: "SwiftNESRunner", package: "SwiftNES")
        ]
    )
]
```

## Basic Usage

### Synchronous Core (`SwiftNES`)

`SwiftNES` has zero external dependencies (no Foundation, no OSLog, no threads, no concurrency) so it can be driven directly from `requestAnimationFrame` in WebAssembly, a microcontroller main loop, or deterministic tests:

```swift
import SwiftNES

let romBytes: [UInt8] = // ... load your ROM bytes ...
let cartridge = try NES.Cartridge(bytes: romBytes)
let nes = NES(cartridge: cartridge)

// Feed deterministic inputs and advance one frame at a time
nes.setInputs(playerOne: [.a, .right])
let frame = try nes.stepFrame()
// Draw `frame.toARGB()`
```

### Hosted Async Runner (`SwiftNESRunner`)

For Apple, Linux, or Windows hosts, `SwiftNESRunner` drives `NES.stepFrame()` in a `Task` paced by `ContinuousClock`, bridges cross-thread inputs through a lock-free `Atomic<UInt16>`, and streams mono PCM audio through a lock-free SPSC `AudioBuffer`:

```swift
import SwiftNES
import SwiftNESRunner

let romBytes: [UInt8] = // ... load your ROM bytes ...
let cartridge = try NES.Cartridge(bytes: romBytes)
let runner = NESRunner(cartridge: cartridge)

for try await output in try await runner.start() {
    switch output {
    case let .frame(frame):
        // Draw `frame.toARGB()`
    case let .finish(result):
        // Emulation stopped
    }
}
```

### Controller input

`NESRunner.controllers` holds the buttons each player is pressing. It's safe to update from any thread, including while emulation is running, and doesn't need an `await`:

```swift
runner.controllers.press(.a, for: .one)
runner.controllers.release(.a, for: .one)
runner.controllers.set([.up, .b], for: .two)
runner.controllers.releaseAll()
```

### Logging

`NESLogger` is a static, Foundation-free logger with `@autoclosure` messages. It defaults to `print` (at `.info` and above) in `DEBUG` builds and a `nil` no-op in release builds. Frontends can route logs to `OSLog`, `console.log`, etc.:

```swift
NESLogger.handler = { level, message in
    // Forward to OSLog, console.log, etc.
}
```

## WebAssembly (browser)

`Web/` runs the core in the browser: players open or drop their own `.nes` file (it never leaves their browser), or play the bundled [BrickBreaker](https://github.com/AleffCorrea/BrickBreaker) by Aleff Correa (MIT, see `Web/roms/brickbreaker.LICENSE.txt`). Keyboard, gamepads (two players), on-screen touch controls, and Web Audio (`AudioWorklet`) APU sound all work.

### Building

Xcode's Swift can't target WebAssembly, so this needs the swift.org toolchain plus the Wasm Swift SDK of the **same** version (6.4.3 here):

1. Install the toolchain for your user (no `sudo`), from https://www.swift.org/install/macos/: `installer -pkg swift-6.4.3-RELEASE-osx.pkg -target CurrentUserHomeDirectory`. It goes in `~/Library/Developer/Toolchains`, and Xcode keeps using its own unless you pick it in **Xcode → Toolchains**.
2. Install the SDK with that toolchain's `swift`, using the URL and checksum from swift.org's "Swift SDK for WebAssembly" instructions: `~/Library/Developer/Toolchains/swift-6.4.3-RELEASE.xctoolchain/usr/bin/swift sdk install <url> --checksum <sha256>`.
3. Run `Wasm/build.sh`. It writes `Web/swiftnes.wasm` (about 5.7 MB, 1.7 MB gzipped; gitignored). If `wasm-opt` from binaryen is installed, it shrinks the module further. Set `SWIFT_VERSION` to build with a different toolchain/SDK pair.

The module is a WASI *reactor*: the page calls `_initialize` once and then the `nes_*` exports, one `nes_step_frame` per `requestAnimationFrame` tick at 60 Hz. The core runs about 3× faster than real time in Chrome on Apple silicon (5 ms a frame). `Web/swiftnes.js` supplies the few WASI imports the Swift runtime needs, so there are no JavaScript dependencies.

### Running

Serve `Web/` over HTTP (browsers won't load modules or Wasm from `file://`):

```sh
python3 -m http.server 8642 --directory Web
```

Then open http://127.0.0.1:8642. `node Web/test/smoke.mjs <rom.nes> [frames]` runs a ROM headlessly, reports the frame rate, and saves the last frame as a PPM. Put ROMs for local testing in `Web/local/`, which is gitignored; never commit commercial ROMs.

### Embedding

`Web/swiftnes.js` has no DOM code, so another page can drive the core directly:

```js
import { SwiftNES, Button } from './swiftnes.js';

const nes = await SwiftNES.create();           // loads ./swiftnes.wasm next to the module
nes.loadROM(new Uint8Array(await file.arrayBuffer()));
nes.setButtons(Button.A | Button.RIGHT);       // player one; a second argument is player two
context.putImageData(nes.stepFrame(), 0, 0);   // an ImageData over the core's 256×240 buffer
```

`loadROM` throws `ROMError` for files it can't read or cartridges using an unsupported mapper. If the core hits a `fatalError`, calls throw `CrashError` with Swift's message, and a new `SwiftNES` is needed. Mappers 0 (NROM), 1 (MMC1), 2 (UxROM), 3 (CNROM), 4 (MMC3), 7 (AxROM), and 91 (J.Y. Company) are supported (`SUPPORTED_MAPPERS`); `parseHeader(bytes).mapper` lets a page inspect a cartridge's mapper before loading.

## Project Structure

- Sources/SwiftNES/ — Pure synchronous emulator core
  - Emulator/
    - CPU/ — 6502 CPU implementation
    - PPU/ — Graphics processing
    - APU/ — 2A03 audio synthesis, mixing, filtering, and resampling
    - Mappers/ — Cartridge mappers (0, 1, 2, 3, 4, 7)
  - Helpers/
  - Managers/
- Sources/SwiftNESRunner/ — Async `Task` + `ContinuousClock` runner, `Atomic` input bridge, and lock-free SPSC audio ring buffer
- Wasm/ — Separate package that builds the core as a WebAssembly module with a C ABI (`Sources/SwiftNESWasm/Exports.swift`)
- Web/ — Browser frontend for that module (plain HTML, CSS and JavaScript; no build step)

## Contributing

While this is primarily a personal educational project and not accepting direct contributions, feedback and suggestions are welcome through:
- Opening issues
- Suggesting improvements
- Reporting bugs

## License

This project is released under the MIT License. See the [LICENSE file](./LICENSE) for more information. Attribution, while not required, is appreciated.

## Acknowledgments

Thanks to these resources for their extensive documentation:

  1. [NESDev Wiki](https://www.nesdev.org/wiki/Nesdev_Wiki) - Comprehensive NES hardware documentation
  2. [Masswerk](https://www.masswerk.at/nowgobang/2021/6502-illegal-opcodes) - 6502 illegal opcodes
  3. [Emulator101](http://www.emulator101.com/6502-addressing-modes.html) - 6502 addressing modes
  4. [Cdot Wiki](https://wiki.cdot.senecapolytechnic.ca/wiki/6502_Addressing_Modes) - Additional addressing mode documentation

And many more
