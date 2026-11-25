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
}
