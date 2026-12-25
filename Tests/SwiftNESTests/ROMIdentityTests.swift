import Foundation
import Testing
@testable import SwiftNES

@Suite("NES ROM Identity Tests")
struct ROMIdentityTests {
    @Test("CRC-32 matches the standard ISO-HDLC check value")
    func crc32KnownVector() {
        #expect(ROMChecksum.crc32(Array("123456789".utf8)) == 0xCBF4_3926)
    }

    @Test("Cartridge identity hashes PRG and CHR payload, not the iNES header")
    func cartridgeIdentityUsesPayload() throws {
        let payload = [UInt8](repeating: 0x5A, count: 16_384 + 8_192)

        var first = [UInt8](repeating: 0, count: 16) + payload
        first[0] = 0x4E
        first[1] = 0x45
        first[2] = 0x53
        first[3] = 0x1A
        first[4] = 1
        first[5] = 1

        var second = first
        second[6] = 0x01 // Different mirroring metadata; same game payload.

        let firstCartridge = try NES.Cartridge(bytes: first)
        let secondCartridge = try NES.Cartridge(bytes: second)

        #expect(firstCartridge.romIdentity?.crc32 == ROMChecksum.crc32(payload))
        #expect(firstCartridge.romIdentity?.payloadSize == payload.count)
        #expect(firstCartridge.romIdentity?.mapperNumber == 0)
        #expect(firstCartridge.romIdentity?.crc32 == secondCartridge.romIdentity?.crc32)
        #expect(firstCartridge.romIdentity?.fileCRC32 != secondCartridge.romIdentity?.fileCRC32)
    }

    @Test("Trainer bytes are excluded from the game payload checksum")
    func trainerIsExcludedFromIdentity() throws {
        let payload = [UInt8](repeating: 0xA5, count: 16_384 + 8_192)

        func makeROM(trainerByte: UInt8) throws -> NES.Cartridge {
            var bytes = [UInt8](repeating: 0, count: 16 + 512) + payload
            bytes[0] = 0x4E
            bytes[1] = 0x45
            bytes[2] = 0x53
            bytes[3] = 0x1A
            bytes[4] = 1
            bytes[5] = 1
            bytes[6] = 0x04 // Trainer present.
            bytes[16] = trainerByte
            return try NES.Cartridge(bytes: bytes)
        }

        let first = try makeROM(trainerByte: 0x00)
        let second = try makeROM(trainerByte: 0xFF)

        #expect(first.romIdentity?.crc32 == second.romIdentity?.crc32)
        #expect(first.romIdentity?.fileCRC32 != second.romIdentity?.fileCRC32)
        #expect(first.romIdentity?.crc32 == ROMChecksum.crc32(payload))
    }
}


@Suite("NES Cartridge Error Messages")
struct CartridgeErrorMessageTests {
    @Test("Unsupported mapper reports its number and does not imply ROM corruption")
    func unsupportedMapperMessageIsActionable() {
        let error = NESError.cartridge(.unsupportedMapper(99))
        let message = error.localizedDescription

        #expect(message.contains("99"))
        #expect(message.contains("不一定损坏"))
    }

    @Test("Invalid header has a readable diagnostic")
    func invalidHeaderMessageIsReadable() {
        let error = NESError.cartridge(.invalidHeader([0x00, 0x01]))
        #expect(error.localizedDescription.contains("文件头"))
    }
}
