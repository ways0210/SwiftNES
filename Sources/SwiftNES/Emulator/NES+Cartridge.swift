extension NES {
    public class Cartridge: @unchecked Sendable {
        var mapper: Mapper
        
        init(mapper: Mapper) {
            self.mapper = mapper
        }
    }
}

// MARK: - Convenience Initializers

extension NES.Cartridge {
    public convenience init(bytes: [UInt8]) throws {
        guard bytes.count > 16 // Header size
        else { throw NESError.cartridge(.invalidHeader(bytes)) }
        
        guard bytes[0] == 0x4E, bytes[1] == 0x45,
              bytes[2] == 0x53, bytes[3] == 0x1A // Expected iNES header identifier
        else { throw NESError.cartridge(.invalidHeader(Array(bytes[0..<16]))) }
        
        let prgSize = Int(bytes[4]) * 16 * 1024 // Number of 16KB PRG-ROM banks
        
        let prgStartIndex = 16 // Starts after header
        let prgEndIndex = prgStartIndex + prgSize
        
        let chrSize = Int(bytes[5]) * 8 * 1024  // Number of 8KB CHR-ROM banks
        
        let chrStartIndex = prgEndIndex
        let chrEndIndex = chrStartIndex + chrSize
        
        // Extract mirroring information from header
        let flags6 = bytes[6]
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
        
        self.init(mapper: Mapper0(
            programMemory: Array(bytes[prgStartIndex..<prgEndIndex]),
            characterMemory: Array(bytes[chrStartIndex..<chrEndIndex]),
            mirroringMode: mirroringMode
        ))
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
