extension NES {
    public class Cartridge: @unchecked Sendable {
        var mapper: Mapper
        public private(set) var romIdentity: NESROMIdentity?
        
        init(mapper: Mapper) {
            self.mapper = mapper
            self.romIdentity = nil
        }
    }
}

// MARK: - Convenience Initializers

extension NES.Cartridge {
    public convenience init(bytes: [UInt8]) throws {
        guard bytes.count >= 16 else {
            throw NESError.cartridge(.invalidHeader(bytes))
        }

        let header = Array(bytes[0..<16])

        guard header[0] == 0x4E, header[1] == 0x45,
              header[2] == 0x53, header[3] == 0x1A // Expected iNES header identifier ("NES\x1A")
        else {
            throw NESError.cartridge(.invalidHeader(header))
        }

        let flags6 = header[6]
        let flags7 = header[7]
        let hasTrainer = (flags6 & 0x04) != 0
        let prgStartIndex = 16 + (hasTrainer ? 512 : 0)

        // Per NESdev wiki: treat header as NES 2.0 only when (flags7 & 0x0C) == 0x08
        // AND the ROM size decoded with byte 9 fits within `bytes.count`. Dirty iNES 1.0
        // headers with ASCII garbage in bytes 7..15 whose byte 7 happens to have bits 2..3
        // equal to 0b10 (e.g. "HongKong!", 'H' == 0x48) fail this size check and fall back
        // to archaic iNES 1.0 decoding.
        let isNES2: Bool
        let prgEndIndex: Int
        let chrEndIndex: Int

        if (flags7 & 0x0C) == 0x08,
           let decodedPRG = Self.decodeNES2ROMSize(lsb: header[4], msbNibble: header[9] & 0x0F, unitSize: 16 * 1024),
           let decodedCHR = Self.decodeNES2ROMSize(lsb: header[5], msbNibble: (header[9] >> 4) & 0x0F, unitSize: 8 * 1024),
           decodedPRG > 0,
           let (pEnd, cEnd) = Self.checkedROMBounds(start: prgStartIndex, prgSize: decodedPRG, chrSize: decodedCHR),
           bytes.count >= cEnd {
            isNES2 = true
            prgEndIndex = pEnd
            chrEndIndex = cEnd
        } else {
            isNES2 = false
            let prgSize = Int(header[4]) * 16 * 1024 // Number of 16KB PRG-ROM banks
            let chrSize = Int(header[5]) * 8 * 1024  // Number of 8KB CHR-ROM banks
            guard prgSize > 0,
                  let (pEnd, cEnd) = Self.checkedROMBounds(start: prgStartIndex, prgSize: prgSize, chrSize: chrSize),
                  bytes.count >= cEnd
            else {
                throw NESError.cartridge(.invalidHeader(header))
            }
            prgEndIndex = pEnd
            chrEndIndex = cEnd
        }

        let mapperNumber: UInt16
        if isNES2 {
            // NES 2.0: 12-bit mapper ID across flags6[7:4], flags7[7:4], and byte8[3:0]
            mapperNumber = (UInt16(header[8] & 0x0F) << 8)
                | UInt16(flags7 & 0xF0)
                | UInt16(flags6 >> 4)
        } else if (flags7 & 0x0C) == 0x00,
                  header[12] == 0, header[13] == 0, header[14] == 0, header[15] == 0 {
            // Clean iNES 1.0: 8-bit mapper ID across flags6[7:4] and flags7[7:4]
            mapperNumber = UInt16(flags7 & 0xF0) | UInt16(flags6 >> 4)
        } else {
            // Archaic / dirty iNES 1.0 header (e.g. "DiskDude!" or "HongKong!" in bytes 7..15):
            // ignore the upper nibble in byte 7 and decode only the lower nibble from byte 6.
            mapperNumber = UInt16(flags6 >> 4)
        }

        let chrStartIndex = prgEndIndex

        // Extract mirroring information from header
        let hasFourScreenVRAM = (flags6 & 0x08) != 0
        let verticalMirroring = (flags6 & 0x01) != 0

        let mirroringMode: NametableMirroring
        if hasFourScreenVRAM {
            mirroringMode = .fourScreen
        } else if verticalMirroring {
            mirroringMode = .vertical
        } else {
            mirroringMode = .horizontal
        }

        let programMemory = Array(bytes[prgStartIndex..<prgEndIndex])
        let characterMemory = Array(bytes[chrStartIndex..<chrEndIndex])

        let mapper: Mapper
        switch mapperNumber {
        case 0:
            mapper = Mapper0(
                programMemory: programMemory,
                characterMemory: characterMemory,
                mirroringMode: mirroringMode
            )
        case 1:
            mapper = Mapper1(
                programMemory: programMemory,
                characterMemory: characterMemory,
                mirroringMode: mirroringMode
            )
        case 2:
            mapper = Mapper2(
                programMemory: programMemory,
                characterMemory: characterMemory,
                mirroringMode: mirroringMode
            )
        case 3:
            mapper = Mapper3(
                programMemory: programMemory,
                characterMemory: characterMemory,
                mirroringMode: mirroringMode
            )
        case 4:
            mapper = Mapper4(
                programMemory: programMemory,
                characterMemory: characterMemory,
                mirroringMode: mirroringMode
            )
        case 7:
            mapper = Mapper7(
                programMemory: programMemory,
                characterMemory: characterMemory,
                mirroringMode: mirroringMode
            )
        case 91:
            let submapper = isNES2 ? (header[8] >> 4) : 0
            mapper = Mapper91(
                programMemory: programMemory,
                characterMemory: characterMemory,
                submapper: submapper,
                mirroringMode: mirroringMode
            )
        default:
            throw NESError.cartridge(.unsupportedMapper(mapperNumber))
        }

        self.init(mapper: mapper)
        let payload = programMemory + characterMemory
        self.romIdentity = NESROMIdentity(
            crc32: ROMChecksum.crc32(payload),
            fileCRC32: ROMChecksum.crc32(bytes),
            payloadSize: payload.count,
            fileSize: bytes.count,
            mapperNumber: mapperNumber
        )
    }

    private static func checkedROMBounds(start: Int, prgSize: Int, chrSize: Int) -> (prgEnd: Int, chrEnd: Int)? {
        let (prgEnd, prgOverflow) = start.addingReportingOverflow(prgSize)
        let (chrEnd, chrOverflow) = prgEnd.addingReportingOverflow(chrSize)
        guard !prgOverflow, !chrOverflow else { return nil }
        return (prgEnd, chrEnd)
    }

    private static func decodeNES2ROMSize(lsb: UInt8, msbNibble: UInt8, unitSize: Int) -> Int? {
        if msbNibble == 0x0F {
            // Exponent-multiplier notation: 2^E * (MM * 2 + 1)
            let exponent = Int(lsb >> 2)
            let multiplier = Int(lsb & 0x03) * 2 + 1
            guard exponent < Int.bitWidth - 1 else { return nil }
            let power = 1 << exponent
            let (total, overflow) = power.multipliedReportingOverflow(by: multiplier)
            return overflow ? nil : total
        }

        let bankCount = (Int(msbNibble) << 8) | Int(lsb)
        let (total, overflow) = bankCount.multipliedReportingOverflow(by: unitSize)
        return overflow ? nil : total
    }
}

// MARK: - Convenience Functions

extension NES.Cartridge: Memory {
    public func read(from address: UInt16) -> UInt8 {
        mapper.read(from: address)
    }
    
    public func access(at address: UInt16, modify: (inout UInt8) -> Void) {
        guard address < mapper.prgSize else {
            fatalError("Memory access out of bounds")
        }
        
        modify(&mapper[UInt16(address)])
    }
    
    public func write(_ value: UInt8, to address: UInt16) {
        mapper.write(value, to: address)
    }
}
