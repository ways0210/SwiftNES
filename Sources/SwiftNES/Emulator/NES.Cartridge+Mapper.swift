public enum NametableMirroring {
    case horizontal
    case vertical
    case singleScreenLower
    case singleScreenUpper
    case fourScreen
}

public protocol Mapper: Memory {
    var prgROM: [UInt8] { get }
    var chrROM: [UInt8] { get }
    var hasCHRRAM: Bool { get }
    
    var prgStart: UInt16 { get }
    var prgEnd: UInt16 { get }
    
    var mirroringMode: NametableMirroring { get }
    
    /// Whether the mapper is currently asserting the CPU's level-triggered IRQ line.
    var irqPending: Bool { get }
    
    /// Observes a 14-bit address placed on the PPU address bus.
    /// Mappers with PPU-driven counters (such as MMC3's A12 scanline counter)
    /// monitor address transitions here.
    ///
    /// - Parameters:
    ///   - address: The 14-bit PPU address (`0x0000...0x3FFF`) on the bus.
    ///   - ppuCycle: Monotonically increasing PPU dot counter.
    func ppuAddressChanged(_ address: UInt16, ppuCycle: UInt64)

    /// Advances mapper logic by one CPU/M2 clock.
    func cpuClock()
}

extension Mapper {
    var prgSize: UInt16 {
        prgEnd - prgStart + 1
    }
    
    public var irqPending: Bool { false }
    
    public func ppuAddressChanged(_ address: UInt16, ppuCycle: UInt64) {}
    public func cpuClock() {}
}

extension NES.Cartridge {
    typealias NROM = Mapper0
}

extension NES.Cartridge {
    class Mapper0: Mapper {
        let prgROM: [UInt8]
        let chrROM: [UInt8]

        /// Cartridges that ship no CHR ROM supply 8KB of CHR RAM in its place,
        /// which the PPU both reads and writes. A header with `chrSize == 0`
        /// used to leave `chrROM` empty, and the first pattern fetch then divided
        /// by zero which correctly failed blargg's test ROMs.
        private var chrRAM: [UInt8]
        let hasCHRRAM: Bool

        /// 8KB PRG-RAM mapped at `$6000-$7FFF`, used by Family BASIC and
        /// blargg `$6000` NROM test ROMs.
        private var prgRAM: [UInt8]
        
        let prgStart: UInt16 = 0x8000
        let prgEnd: UInt16 = 0xFFFF
        
        let mirroringMode: NametableMirroring
        
        init(programMemory: [UInt8], characterMemory: [UInt8], mirroringMode: NametableMirroring = .horizontal) {
            self.prgROM = programMemory
            self.chrROM = characterMemory
            self.mirroringMode = mirroringMode
            self.hasCHRRAM = characterMemory.isEmpty
            self.chrRAM = characterMemory.isEmpty
                ? [UInt8](repeating: 0, count: 0x2000)
                : []
            self.prgRAM = [UInt8](repeating: 0, count: 0x2000)
        }
        
        func read(from address: UInt16) -> UInt8 {
            switch address {
            case prgStart...prgEnd:
                // PRG ROM - used by the CPU
                // NES assumes 32KB of PRG ROM, but some cartridges only have 16KB
                // If there's less than 32KB, the data gets mirrored to fill all 32KB (0x8000-0xBFFF) == (0xC000-0xFFFF)
                guard !prgROM.isEmpty else { return 0 }

                let normalizedAddress = Int(address - 0x8000)
                let mirrorAddress = normalizedAddress % prgROM.count
                return prgROM[mirrorAddress]
            case 0x6000...0x7FFF:
                return prgRAM[Int(address - 0x6000)]
            case 0x0000...0x1FFF:
                if hasCHRRAM {
                    return chrRAM[Int(address)]
                }

                return chrROM[Int(address) % chrROM.count]
            default:
                // Addresses outside of the defined ranges are typically not used.
                // Returning 0 for simplicity, but error handling could be added.
                NESLogger.warning("Mapper0 read from unsupported address: 0x\(address.hexString())")
                return 0
            }
        }
        
        func write(_ value: UInt8, to address: UInt16) {
            switch address {
            case 0x0000...0x1FFF:
                guard hasCHRRAM else { return }
                chrRAM[Int(address)] = value
            case 0x6000...0x7FFF:
                prgRAM[Int(address - 0x6000)] = value
            default:
                // NROM has no banking registers and PRG-ROM is read-only.
                break
            }
        }
    }
}
