import Testing
@testable import SwiftNES

@Suite("Blargg $6000 Harness & Mapper 0 PRG-RAM Tests")
struct BlarggHarnessTests {
    // MARK: - Synthetic 6502 ROM Helpers

    private static let prgBaseAddress: UInt16 = 0x8000

    /// Builds a valid Mapper 0 (NROM) iNES ROM with `program` placed at `$8000`
    /// and the CPU reset vector (`$FFFC-$FFFD`) pointing to `$8000`.
    private static func makeNROMCartridge(
        program: [UInt8],
        chrROMBanks: UInt8 = 1
    ) throws -> NES.Cartridge {
        let prgSize = 16_384
        let chrSize = Int(chrROMBanks) * 8_192
        var bytes = [UInt8](repeating: 0, count: 16 + prgSize + chrSize)

        // iNES header: "NES\x1A", 1×16KB PRG-ROM, N×8KB CHR-ROM, Mapper 0
        bytes[0] = 0x4E
        bytes[1] = 0x45
        bytes[2] = 0x53
        bytes[3] = 0x1A
        bytes[4] = 1
        bytes[5] = chrROMBanks

        precondition(program.count <= prgSize - 6, "Synthetic program overlaps interrupt vectors")
        for (index, byte) in program.enumerated() {
            bytes[16 + index] = byte
        }

        // Reset vector at $FFFC/$FFFD (offset 16 + 0x3FFC) -> $8000
        bytes[16 + 0x3FFC] = UInt8(prgBaseAddress & 0xFF)
        bytes[16 + 0x3FFD] = UInt8(prgBaseAddress >> 8)

        return try NES.Cartridge(bytes: bytes)
    }

    private static func emitWriteByte(_ value: UInt8, to address: UInt16, into code: inout [UInt8]) {
        code.append(0xA9) // LDA #value
        code.append(value)
        code.append(0x8D) // STA abs
        code.append(UInt8(address & 0xFF))
        code.append(UInt8(address >> 8))
    }

    private static func emitWriteSignature(into code: inout [UInt8]) {
        emitWriteByte(0xDE, to: 0x6001, into: &code)
        emitWriteByte(0xB0, to: 0x6002, into: &code)
        emitWriteByte(0x61, to: 0x6003, into: &code)
    }

    private static func emitWriteString(_ text: String, to baseAddress: UInt16, into code: inout [UInt8]) {
        var address = baseAddress
        for byte in text.utf8 {
            emitWriteByte(byte, to: address, into: &code)
            address &+= 1
        }
        emitWriteByte(0x00, to: address, into: &code)
    }

    private static func emitInfiniteLoop(into code: inout [UInt8]) {
        let loopAddress = prgBaseAddress &+ UInt16(code.count)
        code.append(0x4C) // JMP abs
        code.append(UInt8(loopAddress & 0xFF))
        code.append(UInt8(loopAddress >> 8))
    }

    // MARK: - Tests

    @Test("Mapper 0 maps writable 8KB PRG-RAM at $6000-$7FFF without disturbing PRG-ROM or CHR-RAM")
    func mapper0PRGRAMReadWriteIsolation() throws {
        // Minimal program: JMP $8000 (0x4C, 0x00, 0x80) with CHR-RAM (0 CHR-ROM banks)
        let cartridge = try Self.makeNROMCartridge(
            program: [0x4C, 0x00, 0x80],
            chrROMBanks: 0
        )

        // PRG-RAM is zero-initialized across $6000-$7FFF.
        #expect(cartridge.read(from: 0x6000) == 0x00)
        #expect(cartridge.read(from: 0x6001) == 0x00)
        #expect(cartridge.read(from: 0x7000) == 0x00)
        #expect(cartridge.read(from: 0x7FFF) == 0x00)

        // Writes across $6000-$7FFF round-trip cleanly.
        cartridge.write(0xAA, to: 0x6000)
        cartridge.write(0xDE, to: 0x6001)
        cartridge.write(0x55, to: 0x7000)
        cartridge.write(0xCC, to: 0x7FFF)

        #expect(cartridge.read(from: 0x6000) == 0xAA)
        #expect(cartridge.read(from: 0x6001) == 0xDE)
        #expect(cartridge.read(from: 0x7000) == 0x55)
        #expect(cartridge.read(from: 0x7FFF) == 0xCC)

        // CHR-RAM ($0000-$1FFF) remains independently writable and isolated from PRG-RAM.
        cartridge.write(0x11, to: 0x0000)
        cartridge.write(0x22, to: 0x1FFF)
        #expect(cartridge.read(from: 0x0000) == 0x11)
        #expect(cartridge.read(from: 0x1FFF) == 0x22)
        #expect(cartridge.read(from: 0x6000) == 0xAA)
        #expect(cartridge.read(from: 0x7FFF) == 0xCC)

        // PRG-ROM ($8000-$FFFF, 16KB mirrored at $C000) stays read-only and undisturbed.
        #expect(cartridge.read(from: 0x8000) == 0x4C)
        #expect(cartridge.read(from: 0xC000) == 0x4C)
        cartridge.write(0xFF, to: 0x8000)
        cartridge.write(0xEE, to: 0xC000)
        #expect(cartridge.read(from: 0x8000) == 0x4C)
        #expect(cartridge.read(from: 0xC000) == 0x4C)
        #expect(cartridge.read(from: 0x6000) == 0xAA)

        // PRG-RAM is accessible via CPU MMU and persists across soft resets.
        let nes = NES(cartridge: cartridge)
        nes.cpu.memoryManager.write(0x42, to: 0x6004)
        #expect(nes.cpu.memoryManager.read(from: 0x6004) == 0x42)
        nes.reset()
        #expect(nes.cpu.memoryManager.read(from: 0x6004) == 0x42)
    }

    @Test("Synthetic passing blargg ROM reports passed status and message")
    func syntheticPassingBlarggROM() throws {
        var code: [UInt8] = []
        Self.emitWriteByte(0x80, to: 0x6000, into: &code) // running
        Self.emitWriteSignature(into: &code)

        // Delay loop (~3,000 instructions) so the runner observes status 0x80 across polls
        // before transitioning to 0x00.
        code.append(contentsOf: [
            0xA0, 0x06, // LDY #$06
            0xA2, 0x00, // LDX #$00
            0xCA,       // inner: DEX
            0xD0, 0xFD, // BNE inner (-3)
            0x88,       // DEY
            0xD0, 0xFA  // BNE inner (-6)
        ])

        Self.emitWriteString("Passed\n", to: 0x6004, into: &code)
        Self.emitWriteByte(0x00, to: 0x6000, into: &code) // passed
        Self.emitInfiniteLoop(into: &code)

        let cartridge = try Self.makeNROMCartridge(program: code)
        let result = try BlarggTestRunner.run(cartridge: cartridge)

        #expect(result.passed)
        #expect(result.status == 0x00)
        #expect(result.message == "Passed\n")
        #expect(result.resetCount == 0)
        #expect(result.cyclesExecuted > 0)
    }

    @Test("Synthetic failing blargg ROM reports error code and failure message")
    func syntheticFailingBlarggROM() throws {
        var code: [UInt8] = []
        Self.emitWriteByte(0x80, to: 0x6000, into: &code) // running
        Self.emitWriteSignature(into: &code)
        Self.emitWriteString("Failed #2", to: 0x6004, into: &code)
        Self.emitWriteByte(0x02, to: 0x6000, into: &code) // error code 2
        Self.emitInfiniteLoop(into: &code)

        let cartridge = try Self.makeNROMCartridge(program: code)
        let result = try BlarggTestRunner.run(cartridge: cartridge)

        #expect(!result.passed)
        #expect(result.status == 0x02)
        #expect(result.message == "Failed #2")
        #expect(result.resetCount == 0)
    }

    @Test("Synthetic reset-requesting blargg ROM receives soft reset and passes on warm boot")
    func syntheticResetRequestingBlarggROM() throws {
        var code: [UInt8] = []

        // Check internal RAM marker at $0010 (zero on cold boot, 0x5A after first boot).
        code.append(contentsOf: [
            0xAD, 0x10, 0x00, // LDA $0010
            0xC9, 0x5A        // CMP #$5A
        ])
        let beqOperandIndex = code.count + 1
        code.append(contentsOf: [0xF0, 0x00]) // BEQ warm_boot (patched below)

        // Cold boot: store warm-boot marker, write $81 + signature, wait for reset.
        Self.emitWriteByte(0x5A, to: 0x0010, into: &code)
        Self.emitWriteByte(0x81, to: 0x6000, into: &code) // request soft reset
        Self.emitWriteSignature(into: &code)
        Self.emitInfiniteLoop(into: &code)

        // Patch BEQ offset to target warm_boot.
        let warmBootIndex = code.count
        let relativeOffset = warmBootIndex - (beqOperandIndex + 1)
        code[beqOperandIndex] = UInt8(bitPattern: Int8(relativeOffset))

        // Warm boot: mark running, write message, report pass.
        Self.emitWriteByte(0x80, to: 0x6000, into: &code)
        Self.emitWriteString("Reset OK", to: 0x6004, into: &code)
        Self.emitWriteByte(0x00, to: 0x6000, into: &code)
        Self.emitInfiniteLoop(into: &code)

        let cartridge = try Self.makeNROMCartridge(program: code)
        let result = try BlarggTestRunner.run(cartridge: cartridge)

        #expect(result.passed)
        #expect(result.status == 0x00)
        #expect(result.message == "Reset OK")
        #expect(result.resetCount == 1)
        #expect(result.cyclesExecuted >= 180_000)
    }

    @Test("Runner throws signatureNeverAppeared when ROM never writes blargg signature")
    func signatureNeverAppearedThrows() throws {
        let cartridge = try Self.makeNROMCartridge(program: [0x4C, 0x00, 0x80])

        #expect(throws: BlarggTestError.signatureNeverAppeared) {
            _ = try BlarggTestRunner.run(cartridge: cartridge, maxCycles: 20_000)
        }
    }

    @Test("Runner throws timedOut when ROM stays in running state past cycle limit")
    func timedOutThrowsWhenRunningForever() throws {
        var code: [UInt8] = []
        Self.emitWriteByte(0x80, to: 0x6000, into: &code)
        Self.emitWriteSignature(into: &code)
        Self.emitInfiniteLoop(into: &code)

        let cartridge = try Self.makeNROMCartridge(program: code)

        #expect(throws: BlarggTestError.timedOut) {
            _ = try BlarggTestRunner.run(cartridge: cartridge, maxCycles: 20_000)
        }
    }
}
