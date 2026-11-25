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
- Standard controller input for both players
- Initial cartridge support with Mapper 0

### Under Development

The emulator is still in development, and several key components are not yet implemented:

- [ ] Audio Processing Unit (APU)
  - [ ] Waveform generation
  - [ ] Audio mixing
  - [ ] Channel emulation

- [ ] Extended cartridge support
  - [ ] Multiple mapper implementations
  - [ ] Battery-backed save support

- [ ] Debug tooling
  - [ ] Assembler
  - [ ] Dissasembler
  - [ ] Memory visualizer & manipulator

- Highly unstable instructions as described by [masswerk](https://www.masswerk.at/nowgobang/2021/6502-illegal-opcodes) (which I currently do not plan to implement)
  
## Technical Implementation Details

### CPU/PPU Synchronization

This emulator uses instruction-level synchronization rather than cycle-accurate emulation. While the original NES hardware runs all components (CPU, PPU, APU) off a single master clock, this emulator completes an entire CPU instruction before updating other components. After each CPU instruction, the PPU and APU (once implemented) will be advanced by the corresponding number of cycles.

This will simplify the implementation and make debugging easier while maintaining sufficient accuracy. Timing-critical operations (like VBlank) occur at scanline/frame boundaries rather than individual cycles, so this approach will preserve the necessary timing relationships for video output. Sprite zero hits 

### Frame Rate

The original NES runs at 60.1 FPS, but this emulator will target 60 FPS to match modern displays. This will result in the emulator running ~0.17% slower than original hardware. This difference should be imperceptible during gameplay, and will avoid potential frame skips from trying to maintain 60.1 FPS on 60 Hz displays.

### Other Timing Considerations

- Audio timing: The APU will be updated in chunks rather than continuously
- Input polling: Controller input is sampled when the CPU reads $4016/$4017, at instruction granularity rather than on the exact cycle
- DMA transfers: These will appear to happen instantly from the CPU's perspective rather than taking the correct number of cycles, though the cycle count will still be appropriately added to the timing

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

For Apple, Linux, or Windows hosts, `SwiftNESRunner` drives `NES.stepFrame()` in a `Task` paced by `ContinuousClock` and bridges cross-thread inputs through a lock-free `Atomic<UInt16>`:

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

## Project Structure

- Sources/SwiftNES/ — Pure synchronous emulator core
  - Emulator/
    - CPU/ — 6502 CPU implementation
    - PPU/ — Graphics processing
  - Helpers/
  - Managers/
- Sources/SwiftNESRunner/ — Async `Task` + `ContinuousClock` runner and `Atomic` input bridge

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
