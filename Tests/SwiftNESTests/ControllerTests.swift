import Testing
@testable import SwiftNES

@Suite("Controller Tests")
struct ControllerTests {
    typealias Button = NES.Controller.Button
    
    // MARK: - Button Model
    
    @Test("Buttons occupy their shift register positions", arguments: [
        (Button.a, 0),
        (Button.b, 1),
        (Button.select, 2),
        (Button.start, 3),
        (Button.up, 4),
        (Button.down, 5),
        (Button.left, 6),
        (Button.right, 7)
    ])
    func testButtonShiftOrder(button: Button, bit: Int) {
        #expect(button.rawValue == 1 << bit, "\(button) should be bit \(bit)")
    }
    
    @Test("Button combinations form the latched byte")
    func testButtonCombination() {
        let pressed: Button = [.a, .start, .left]
        #expect(pressed.rawValue == 0b0100_1001)
    }
    
    @Test("Convenience sets cover the expected buttons")
    func testConvenienceSets() {
        #expect(Button.dPad.rawValue == 0b1111_0000)
        #expect(Button.all == [.a, .b, .select, .start, .up, .down, .left, .right])
    }
    
    // MARK: - Port
    
    typealias Port = NES.Controller.Port
    
    /// A port that has been strobed high then low while `held` was pressed.
    func latchedPort(holding held: Button) -> Port {
        var port = Port()
        port.write(strobe: true, live: held)
        port.write(strobe: false, live: held)
        return port
    }
    
    func readBits(_ port: inout Port, count: Int, live: Button = []) -> [UInt8] {
        (0..<count).map { _ in port.read(live: live) }
    }
    
    @Test("Reads shift out buttons in A, B, Select, Start, Up, Down, Left, Right order")
    func testPortShiftOrder() {
        var port = latchedPort(holding: [.a, .start, .left])
        
        #expect(readBits(&port, count: 8) == [1, 0, 0, 1, 0, 0, 1, 0])
    }
    
    @Test("Reads after the eighth return 1")
    func testPortReadsPastEighthReturnOne() {
        var port = latchedPort(holding: [])
        
        #expect(readBits(&port, count: 8) == Array(repeating: 0, count: 8))
        #expect(readBits(&port, count: 8) == Array(repeating: 1, count: 8))
    }
    
    @Test("Reads while strobe is high keep returning A")
    func testPortStrobeHighReturnsA() {
        var port = Port()
        port.write(strobe: true, live: [.a])
        #expect(readBits(&port, count: 10, live: [.a]) == Array(repeating: 1, count: 10))
        
        // B is held but A isn't — still only A is ever reported
        port.write(strobe: true, live: [.b])
        #expect(readBits(&port, count: 10, live: [.b]) == Array(repeating: 0, count: 10))
    }
    
    @Test("Reads while strobe is high follow the live buttons")
    func testPortStrobeHighTracksLive() {
        var port = Port()
        port.write(strobe: true, live: [])
        
        #expect(port.read(live: []) == 0)
        #expect(port.read(live: [.a]) == 1)
        #expect(port.read(live: []) == 0)
    }
    
    @Test("Buttons pressed after the latch don't affect reads")
    func testPortIgnoresLiveAfterLatch() {
        var port = latchedPort(holding: [.b])
        
        #expect(readBits(&port, count: 8, live: .all) == [0, 1, 0, 0, 0, 0, 0, 0])
    }
    
    @Test("The latch captures the buttons held when strobe falls")
    func testPortLatchesOnFallingEdge() {
        var port = Port()
        port.write(strobe: true, live: [])
        port.write(strobe: false, live: [.a, .right])
        
        #expect(readBits(&port, count: 8) == [1, 0, 0, 0, 0, 0, 0, 1])
    }
    
    @Test("Writing strobe low while already low doesn't reload")
    func testPortRepeatedLowWriteKeepsPosition() {
        var port = latchedPort(holding: [.a, .b])
        #expect(port.read(live: []) == 1) // A
        
        port.write(strobe: false, live: [])
        #expect(port.read(live: []) == 1) // B, not a fresh A
        #expect(port.read(live: []) == 0) // Select
    }
    
    @Test("Strobing mid-read starts over from A")
    func testPortRestrobeRestarts() {
        var port = latchedPort(holding: [.a, .up])
        _ = readBits(&port, count: 3)
        
        port.write(strobe: true, live: [.a, .up])
        port.write(strobe: false, live: [.a, .up])
        
        #expect(readBits(&port, count: 8) == [1, 0, 0, 0, 1, 0, 0, 0])
    }
    
    @Test("Reset clears the strobe and register")
    func testPortReset() {
        var port = Port()
        port.write(strobe: true, live: .all)
        port.reset()
        
        #expect(!port.strobe)
        #expect(port.shiftRegister == 0)
        #expect(port.read(live: .all) == 0, "Reset port shouldn't still be reloading")
    }
    
    // MARK: - Inputs
    
    typealias Inputs = NES.Controller.Inputs
    
    @Test("Inputs start with nothing held")
    func testInputsStartEmpty() {
        let inputs = Inputs()
        
        #expect(inputs.buttons(for: .one) == [])
        #expect(inputs.buttons(for: .two) == [])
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
    
    @Test("Set replaces everything held")
    func testInputsSet() {
        let inputs = Inputs()
        inputs.press([.a, .b], for: .one)
        
        inputs.set(.up, for: .one)
        #expect(inputs.buttons(for: .one) == .up)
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
    /// player. Without the lock, lost updates leave stray buttons held.
    /// Run under `swift test --sanitize=thread --disable-xctest` to also catch
    /// the race itself. `--disable-xctest` is required on macOS 26: SwiftPM's
    /// XCTest discovery helper refuses the injected TSan runtime.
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
                            _ = inputs.buttons(for: player)
                            inputs.release(button, for: player)
                        }
                    }
                }
            }
        }
        
        #expect(inputs.buttons(for: .one) == [])
        #expect(inputs.buttons(for: .two) == [])
    }

    // MARK: - Input Handler

    typealias InputHandler = NES.InputHandler

    /// An input handler whose ports have been strobed high then low.
    func latchedHandler(one: Button = [], two: Button = []) -> InputHandler {
        let handler = InputHandler()
        handler.controllers.set(one, for: .one)
        handler.controllers.set(two, for: .two)
        handler.write(1)
        handler.write(0)
        return handler
    }

    @Test("Reads carry open bus in the upper bits")
    func testHandlerOpenBus() {
        let handler = latchedHandler(one: .a, two: .a)

        #expect(handler.read(from: .one) == 0x41, "A held")
        #expect(handler.read(from: .one) == 0x40, "B not held")
        #expect(handler.read(from: .two) == 0x41, "A held")
        #expect(handler.read(from: .two) == 0x40, "B not held")
    }

    @Test("One strobe latches both ports")
    func testHandlerStrobeLatchesBothPorts() {
        let handler = latchedHandler(one: [.a, .select], two: [.b, .right])

        let playerOne = (0..<8).map { _ in handler.read(from: .one) & 1 }
        let playerTwo = (0..<8).map { _ in handler.read(from: .two) & 1 }

        #expect(playerOne == [1, 0, 1, 0, 0, 0, 0, 0])
        #expect(playerTwo == [0, 1, 0, 0, 0, 0, 0, 1])
    }

    @Test("Reading one port doesn't advance the other")
    func testHandlerPortsAreIndependent() {
        let handler = latchedHandler(one: [], two: .a)

        for _ in 0..<8 {
            _ = handler.read(from: .one)
        }

        #expect(handler.read(from: .two) & 1 == 1, "Player two should still be on A")
    }

    @Test("Only bit 0 of a write drives the strobe")
    func testHandlerWriteUsesBitZero() {
        let handler = InputHandler()
        handler.controllers.set(.a, for: .one)

        handler.write(0xFF)
        handler.write(0xFE)
        handler.controllers.set([], for: .one)

        #expect(handler.read(from: .one) & 1 == 1, "0xFE should have dropped strobe and latched A")
        #expect(handler.read(from: .one) & 1 == 0, "Register should be shifting, not reloading")
    }

    @Test("Reset clears the latch but keeps held buttons")
    func testHandlerReset() {
        let handler = latchedHandler(one: .all)
        handler.write(1) // Leave strobe high

        handler.reset()

        #expect(handler.read(from: .one) == 0x40, "Reset register shouldn't report anything held")
        #expect(handler.controllers.buttons(for: .one) == .all)
    }

    // MARK: - Console Reset

    @Test("Console reset clears the latch but keeps held buttons")
    func testConsoleResetKeepsHeldButtons() {
        let nes = NES(cartridge: .init(mapper: NES.Cartridge.MapperTest()))
        let mmu = nes.cpu.memoryManager
        nes.input.controllers.set([.a, .start], for: .one)

        // Leave strobe high mid-poll, as if reset hit while a game was reading
        mmu.write(0x01, to: 0x4016)

        nes.reset()

        // With strobe still high this would read A (0x41)
        #expect(mmu.read(from: 0x4016) == 0x40, "Reset should have dropped strobe and cleared the register")

        mmu.write(0x01, to: 0x4016)
        mmu.write(0x00, to: 0x4016)

        let bits = (0..<8).map { _ in mmu.read(from: 0x4016) & 1 }
        #expect(bits == [1, 0, 0, 1, 0, 0, 0, 0], "A and Start should still be held after reset")
    }

    // MARK: - CPU Integration

    /// Loads `program` at $8000, holds the given buttons, and runs until the
    /// program reaches its closing `JMP` (the only one in each program here).
    func runPolling(_ program: [UInt8], one: Button = [], two: Button = []) throws -> NES {
        let nes = NES(cartridge: .init(mapper: NES.Cartridge.MapperTest()))
        let mmu = nes.cpu.memoryManager

        for (offset, byte) in program.enumerated() {
            mmu.write(byte, to: 0x8000 + UInt16(offset))
        }

        nes.cpu.registers.programCounter = 0x8000
        nes.input.controllers.set(one, for: .one)
        nes.input.controllers.set(two, for: .two)

        let result = try nes.run(options: .specificInstruction([0x4C]))
        guard case .instructionOccurred(0x4C) = result else {
            Issue.record("Program stopped for an unexpected reason: \(result)")
            return nes
        }

        return nes
    }

    /// Strobes, then reads each port eight times, storing bit 0 of player
    /// one's reads to $00-$07 and player two's to $08-$0F.
    static let pollIntoRAM: [UInt8] = [
        0xA9, 0x01,       // $8000  LDA #$01
        0x8D, 0x16, 0x40, // $8002  STA $4016   ; strobe high
        0xA9, 0x00,       // $8005  LDA #$00
        0x8D, 0x16, 0x40, // $8007  STA $4016   ; strobe low, latch
        0xA2, 0x00,       // $800A  LDX #$00
        0xAD, 0x16, 0x40, // $800C  LDA $4016   ; loop
        0x29, 0x01,       // $800F  AND #$01
        0x95, 0x00,       // $8011  STA $00,X
        0xAD, 0x17, 0x40, // $8013  LDA $4017
        0x29, 0x01,       // $8016  AND #$01
        0x95, 0x08,       // $8018  STA $08,X
        0xE8,             // $801A  INX
        0xE0, 0x08,       // $801B  CPX #$08
        0xD0, 0xED,       // $801D  BNE $800C
        0x4C, 0x1F, 0x80  // $801F  JMP $801F
    ]

    @Test("A program polling $4016 and $4017 reads each player's buttons")
    func testCPUPollsBothPorts() throws {
        let nes = try runPolling(Self.pollIntoRAM, one: [.a, .start, .left], two: [.b, .up, .right])
        let ram = nes.cpu.memoryManager

        let playerOne = (0x00..<0x08).map { ram.read(from: $0) }
        let playerTwo = (0x08..<0x10).map { ram.read(from: $0) }

        #expect(playerOne == [1, 0, 0, 1, 0, 0, 1, 0])
        #expect(playerTwo == [0, 1, 0, 0, 1, 0, 0, 1])
    }

    /// The read loop from the nesdev wiki's controller reading example, which
    /// many games use. A 1 is seeded into the result byte first, and when it
    /// has been rotated out into carry all eight buttons have been read. It
    /// leaves A in bit 7 and Right in bit 0 — the reverse of `Button`.
    static let ringCounterPoll: [UInt8] = [
        0xA9, 0x01,       // $8000  LDA #$01
        0x8D, 0x16, 0x40, // $8002  STA $4016   ; strobe high
        0x85, 0x00,       // $8005  STA $00     ; seed the ring counter
        0x4A,             // $8007  LSR A       ; A = 0
        0x8D, 0x16, 0x40, // $8008  STA $4016   ; strobe low, latch
        0xAD, 0x16, 0x40, // $800B  LDA $4016   ; loop
        0x4A,             // $800E  LSR A       ; button into carry
        0x26, 0x00,       // $800F  ROL $00     ; carry into result
        0x90, 0xF8,       // $8011  BCC $800B   ; until the seed falls out
        0x4C, 0x13, 0x80  // $8013  JMP $8013
    ]

    @Test("The standard ring counter read loop builds the expected byte")
    func testCPURingCounterPoll() throws {
        let nes = try runPolling(Self.ringCounterPoll, one: [.a, .start, .left])

        #expect(nes.cpu.memoryManager.read(from: 0x00) == 0b1001_0010)
    }

    // MARK: - Frontend Access

    @Test("An injected Inputs drives the emulator's controller ports")
    func testNESUsesInjectedInputs() {
        let inputs = Inputs()
        let nes = NES(cartridge: .init(mapper: NES.Cartridge.MapperTest()), controllers: inputs)
        let mmu = nes.cpu.memoryManager

        #expect(nes.input.controllers === inputs)

        inputs.press(.a, for: .one)
        mmu.write(0x01, to: 0x4016)
        mmu.write(0x00, to: 0x4016)

        #expect(mmu.read(from: 0x4016) == 0x41)
    }

    /// Deliberately synchronous: if `controllers` weren't `nonisolated`, reaching
    /// it from outside the actor would need an `await` and this wouldn't compile.
    @Test("Runner controllers are reachable without awaiting the actor")
    func testRunnerControllersAreNonisolated() {
        let runner = NESRunner()

        runner.controllers.press([.a, .right], for: .one)
        runner.controllers.release(.a, for: .one)

        #expect(runner.controllers.buttons(for: .one) == .right)
    }
}
