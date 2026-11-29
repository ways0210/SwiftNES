import SwiftNESRunner
import Testing
@testable import SwiftNES

@Suite("Runner Tests")
struct RunnerTests {
    typealias Button = NES.Controller.Button
    typealias Inputs = NESRunner.Inputs

    /// Builds a minimal valid iNES Mapper 0 ROM containing an infinite `JMP $8000` loop.
    static func makeLoopingCartridge() throws -> NES.Cartridge {
        var bytes = [UInt8](repeating: 0, count: 16 + 16_384 + 8_192)
        // iNES header: "NES\x1A", 1×16KB PRG-ROM, 1×8KB CHR-ROM
        bytes[0] = 0x4E
        bytes[1] = 0x45
        bytes[2] = 0x53
        bytes[3] = 0x1A
        bytes[4] = 1
        bytes[5] = 1

        // $8000: JMP $8000
        bytes[16] = 0x4C
        bytes[17] = 0x00
        bytes[18] = 0x80

        // Reset vector at $FFFC/$FFFD (offset 16 + 0x3FFC) -> $8000
        bytes[16 + 0x3FFC] = 0x00
        bytes[16 + 0x3FFD] = 0x80

        return try NES.Cartridge(bytes: bytes)
    }

    // MARK: - Atomic Inputs

    @Test("Inputs start with nothing held")
    func testInputsStartEmpty() {
        let inputs = Inputs()

        #expect(inputs.buttons(for: .one) == [])
        #expect(inputs.buttons(for: .two) == [])
        let snap = inputs.snapshot()
        #expect(snap.playerOne == [])
        #expect(snap.playerTwo == [])
    }

    @Test("Press and release only affect the given buttons and player")
    func testInputsPressRelease() {
        let inputs = Inputs()

        inputs.press([.a, .left], for: .one)
        inputs.press(.start, for: .two)
        #expect(inputs.buttons(for: .one) == [.a, .left])
        #expect(inputs.buttons(for: .two) == .start)

        inputs.press(.b, for: .one)
        inputs.release(.a, for: .one)
        #expect(inputs.buttons(for: .one) == [.b, .left])
        #expect(inputs.buttons(for: .two) == .start)
    }

    @Test("Set replaces everything held for that player without disturbing the other")
    func testInputsSet() {
        let inputs = Inputs()
        inputs.press([.a, .b], for: .one)
        inputs.press(.select, for: .two)

        inputs.set(.up, for: .one)
        #expect(inputs.buttons(for: .one) == .up)
        #expect(inputs.buttons(for: .two) == .select)

        let snap = inputs.snapshot()
        #expect(snap.playerOne == .up)
        #expect(snap.playerTwo == .select)
    }

    @Test("Release all clears both players")
    func testInputsReleaseAll() {
        let inputs = Inputs()
        inputs.press(.all, for: .one)
        inputs.press(.all, for: .two)

        inputs.releaseAll()
        #expect(inputs.buttons(for: .one) == [])
        #expect(inputs.buttons(for: .two) == [])
    }

    /// Each task repeatedly presses and releases its own button, so every
    /// press/release is a read-modify-write racing the others on the same
    /// player. Run under `swift test --sanitize=thread --disable-xctest` to
    /// verify lock-free atomics under TSan.
    @Test("Concurrent presses and releases don't lose updates")
    func testInputsConcurrentAccess() async {
        let inputs = Inputs()
        let buttons: [Button] = [.a, .b, .select, .start, .up, .down, .left, .right]

        await withTaskGroup(of: Void.self) { group in
            for player in NES.Controller.Player.allCases {
                for button in buttons {
                    group.addTask {
                        for _ in 0..<5_000 {
                            inputs.press(button, for: player)
                            _ = inputs.snapshot()
                            inputs.release(button, for: player)
                        }
                    }
                }
            }
        }

        #expect(inputs.buttons(for: .one) == [])
        #expect(inputs.buttons(for: .two) == [])
    }

    // MARK: - NESRunner Lifecycle

    /// Deliberately synchronous: if `controllers` weren't `nonisolated`, reaching
    /// it from outside the actor would need an `await` and this wouldn't compile.
    @Test("Runner controllers are reachable without awaiting the actor")
    func testRunnerControllersAreNonisolated() {
        let runner = NESRunner()

        runner.controllers.press([.a, .right], for: .one)
        runner.controllers.release(.a, for: .one)

        #expect(runner.controllers.buttons(for: .one) == .right)
    }

    @Test("Runner streams frames and finishes cleanly when option limit is reached")
    func testRunnerStreamsAndFinishes() async throws {
        let cartridge = try Self.makeLoopingCartridge()
        let runner = NESRunner(cartridge: cartridge)

        var frameCount = 0
        var finished = false

        let stream = try await runner.start(
            options: .maxRunCount(.cycles(100_000)),
            framesPerSecond: 0
        )

        for try await output in stream {
            switch output {
            case let .frame(frame):
                #expect(frame.data.count == NES.PPU.Frame.pixelCount)
                frameCount += 1
            case .finish(.limitReached(.cycles)):
                finished = true
            case let .finish(other):
                Issue.record("Unexpected finish reason: \(other)")
            }
        }

        #expect(frameCount > 0)
        #expect(finished)

        // Session cleared before finishing the stream, so load should succeed immediately.
        try await runner.load(cartridge: cartridge)
    }

    @Test("Starting or loading while already running throws alreadyRunning")
    func testRunnerRejectsConcurrentSession() async throws {
        let cartridge = try Self.makeLoopingCartridge()
        let runner = NESRunner(cartridge: cartridge)

        let stream = try await runner.start(framesPerSecond: 60)

        await #expect(throws: NESRunnerError.alreadyRunning) {
            _ = try await runner.start(framesPerSecond: 60)
        }
        await #expect(throws: NESRunnerError.alreadyRunning) {
            try await runner.load(cartridge: cartridge)
        }

        await runner.stop()

        // Drain the cancelled stream and verify reload now succeeds.
        for try await _ in stream {}
        try await runner.load(cartridge: cartridge)
    }

    // MARK: - Audio Pipeline

    /// Builds a Mapper 0 ROM that enables Pulse 1 (~440 Hz square wave) and loops forever.
    static func makePulseToneCartridge() throws -> NES.Cartridge {
        var bytes = [UInt8](repeating: 0, count: 16 + 16_384 + 8_192)
        bytes[0] = 0x4E
        bytes[1] = 0x45
        bytes[2] = 0x53
        bytes[3] = 0x1A
        bytes[4] = 1
        bytes[5] = 1

        var code: [UInt8] = []
        func store(_ value: UInt8, to address: UInt16) {
            code.append(0xA9) // LDA #imm
            code.append(value)
            code.append(0x8D) // STA abs
            code.append(UInt8(address & 0x00FF))
            code.append(UInt8((address >> 8) & 0x00FF))
        }

        store(0x40, to: 0x4017) // Inhibit frame IRQ
        store(0x01, to: 0x4015) // Enable Pulse 1
        store(0xBF, to: 0x4000) // 50% duty, halt, constant vol 15
        store(0x00, to: 0x4001) // Sweep off
        store(0xFD, to: 0x4002) // ~440 Hz period low
        store(0x08, to: 0x4003) // Load length counter, period high = 0

        let loopAddress: UInt16 = 0x8000 &+ UInt16(code.count)
        code.append(0x4C) // JMP loop
        code.append(UInt8(loopAddress & 0x00FF))
        code.append(UInt8((loopAddress >> 8) & 0x00FF))

        for (index, byte) in code.enumerated() {
            bytes[16 + index] = byte
        }

        // Reset vector at $FFFC/$FFFD -> $8000
        bytes[16 + 0x3FFC] = 0x00
        bytes[16 + 0x3FFD] = 0x80

        return try NES.Cartridge(bytes: bytes)
    }

    @Test("Runner drains audio samples across frames, reconfigures to 48 kHz, and clears stale audio on load/stop")
    func testRunnerAudioDrainReconfigureAndClear() async throws {
        let cartridge = try Self.makePulseToneCartridge()
        let runner = NESRunner(cartridge: cartridge)

        func drainRingBuffer() -> [Float] {
            let count = runner.audio.availableSamples
            guard count > 0 else { return [] }
            var output = [Float](repeating: 0, count: count)
            let readCount = output.withUnsafeMutableBufferPointer { buffer in
                runner.audio.read(into: buffer)
            }
            return Array(output.prefix(readCount))
        }

        func rms(of samples: [Float]) -> Float {
            guard !samples.isEmpty else { return 0 }
            let sumSquares = samples.reduce(Float(0)) { $0 + $1 * $1 }
            return (sumSquares / Float(samples.count)).squareRoot()
        }

        // 1. Default 44.1 kHz: run ~3 frames (3 * 29,780.5 ≈ 89,342 CPU cycles -> ~2,205 samples)
        let stream44k = try await runner.start(
            options: .maxRunCount(.cycles(89_342)),
            framesPerSecond: 0
        )
        for try await _ in stream44k {}

        let samples44k = drainRingBuffer()
        #expect((2_150...2_260).contains(samples44k.count))
        #expect(samples44k.allSatisfy { $0.isFinite && $0 >= -1.0 && $0 <= 1.0 })
        #expect(rms(of: samples44k) > 0.01)

        // 2. Reconfigure to 48 kHz: run ~4 frames (4 * 29,780.5 == 119,122 CPU cycles -> ~3,200 samples ≈ 800/frame)
        await runner.configureAudio(sampleRate: 48_000)
        #expect(runner.audio.availableSamples == 0)

        let stream48k = try await runner.start(
            options: .maxRunCount(.cycles(119_122)),
            framesPerSecond: 0
        )
        for try await _ in stream48k {}

        let samples48k = drainRingBuffer()
        #expect((3_140...3_260).contains(samples48k.count))
        #expect(samples48k.allSatisfy { $0.isFinite && $0 >= -1.0 && $0 <= 1.0 })
        #expect(rms(of: samples48k) > 0.01)

        // 3. `load(cartridge:)` clears stale buffered audio cleanly
        let streamBeforeLoad = try await runner.start(
            options: .maxRunCount(.cycles(60_000)),
            framesPerSecond: 0
        )
        for try await _ in streamBeforeLoad {}
        #expect(runner.audio.availableSamples > 0)

        try await runner.load(cartridge: cartridge)
        #expect(runner.audio.availableSamples == 0)
        #expect(drainRingBuffer().isEmpty)

        // 4. `stop()` clears stale buffered audio cleanly
        let unboundedStream = try await runner.start(framesPerSecond: 0)
        var framesObserved = 0
        for try await output in unboundedStream {
            if case .frame = output {
                framesObserved += 1
                if framesObserved >= 2 {
                    #expect(runner.audio.availableSamples > 0)
                    await runner.stop()
                    break
                }
            }
        }
        // Drain any remaining stream termination
        for try await _ in unboundedStream {}

        #expect(runner.audio.availableSamples == 0)
        #expect(drainRingBuffer().isEmpty)
    }
}
