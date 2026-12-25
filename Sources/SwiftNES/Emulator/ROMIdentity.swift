/// CRC-32/ISO-HDLC checksum used to identify a cartridge's actual game data.
/// The iNES header and optional 512-byte trainer are excluded; PRG and CHR ROM
/// bytes are included in their original order.
public enum ROMChecksum {
    public static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var checksum: UInt32 = 0xFFFF_FFFF

        for byte in bytes {
            checksum ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = (checksum & 1) == 1 ? UInt32.max : 0
                checksum = (checksum >> 1) ^ (0xEDB8_8320 & mask)
            }
        }

        return checksum ^ 0xFFFF_FFFF
    }
}

/// Stable identity for a parsed NES ROM payload.
/// CRC-32 is paired with the payload length and mapper number so catalog
/// entries can reject mismatched dumps instead of guessing from a game title.
public struct NESROMIdentity: Sendable, Equatable, Hashable {
    /// CRC-32 of PRG-ROM + CHR-ROM, excluding the iNES header and trainer.
    public let crc32: UInt32
    /// CRC-32 of the complete input file, including its header and trainer.
    public let fileCRC32: UInt32
    public let payloadSize: Int
    public let fileSize: Int
    public let mapperNumber: UInt16

    public init(crc32: UInt32, fileCRC32: UInt32, payloadSize: Int, fileSize: Int, mapperNumber: UInt16) {
        self.crc32 = crc32
        self.fileCRC32 = fileCRC32
        self.payloadSize = payloadSize
        self.fileSize = fileSize
        self.mapperNumber = mapperNumber
    }
}
