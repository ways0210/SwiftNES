extension NES.Cartridge {
    /// Mapper 91: J.Y. Company JY830623C / YY840238C (submapper 0)
    /// and EJ-006-1 (submapper 1).
    ///
    /// Submapper 0 uses a PPU A12 edge counter and a hard-wired vertical
    /// nametable arrangement. Submapper 1 uses an M2-clocked IRQ counter and
    /// software-selectable horizontal/vertical mirroring.
    class Mapper91: Mapper {
        private static let prgBankSize = 0x2000
        private static let chrBankSize = 0x0800
        private static let chrRAMSize = 0x2000

        let prgROM: [UInt8]
        let chrROM: [UInt8]
        let hasCHRRAM: Bool
        let prgStart: UInt16 = 0x8000
        let prgEnd: UInt16 = 0xFFFF
        let submapper: UInt8

        private(set) var mirroringMode: NametableMirroring
        private var chrRAM: [UInt8]
        private var chrBanks: [UInt8] = [0, 1, 2, 3]
        private var prgBanks: [UInt8] = [0, 1]
        private var outerPRGBank: Int = 0
        private var outerCHRBank: Int = 0

        private var irqEnabled = false
        private(set) var irqPending = false

        // Submapper 0: unfiltered PPU A12 rising-edge counter.
        private var a12High = false
        private var a12Edges: UInt8 = 0
        private var lastPPUCycle: UInt64 = 0

        // Submapper 1: count down by five on every fourth M2 clock.
        private var irqCounter: UInt16 = 0
        private var m2Divider: UInt8 = 0

        init(
            programMemory: [UInt8],
            characterMemory: [UInt8],
            submapper: UInt8 = 0,
            mirroringMode: NametableMirroring = .vertical
        ) {
            self.prgROM = programMemory
            self.chrROM = characterMemory
            self.submapper = submapper
            self.hasCHRRAM = characterMemory.isEmpty
            self.chrRAM = characterMemory.isEmpty
                ? [UInt8](repeating: 0, count: Self.chrRAMSize)
                : []
            // JY830623C/YY840238C has hard-wired vertical mirroring.
            // EJ-006-1 starts from the header arrangement until a $6004/$6005
            // write selects horizontal or vertical mirroring.
            self.mirroringMode = submapper == 0 ? .vertical : mirroringMode
        }

        func read(from address: UInt16) -> UInt8 {
            switch address {
            case 0x0000...0x1FFF:
                return readCHR(from: address)
            case 0x8000...0x9FFF, 0xA000...0xBFFF, 0xC000...0xFFFF:
                return readPRG(from: address)
            default:
                return 0
            }
        }

        func write(_ value: UInt8, to address: UInt16) {
            switch address {
            case 0x0000...0x1FFF:
                guard hasCHRRAM else { return }
                chrRAM[Int(address)] = value
            case 0x6000...0x7FFF:
                writeLowRegister(value, address: address)
            case 0x8000...0x9FFF:
                if submapper == 0 {
                    // Outer bank register: C selects the 512KB CHR region;
                    // PP selects the 128KB PRG region.
                    outerCHRBank = Int(value & 0x01)
                    outerPRGBank = Int((value >> 1) & 0x03)
                }
            default:
                break
            }
        }

        func ppuAddressChanged(_ address: UInt16, ppuCycle: UInt64) {
            guard submapper == 0 else { return }

            if ppuCycle < lastPPUCycle {
                a12High = false
            }
            lastPPUCycle = ppuCycle

            let high = (address & 0x1000) != 0
            if high && !a12High && irqEnabled {
                a12Edges &+= 1
                if a12Edges >= 64 {
                    irqPending = true
                    irqEnabled = false
                }
            }
            a12High = high
        }

        func cpuClock() {
            guard submapper == 1, irqEnabled else { return }
            m2Divider &+= 1
            guard m2Divider >= 4 else { return }
            m2Divider = 0

            let (next, underflow) = irqCounter.subtractingReportingOverflow(5)
            if underflow {
                irqPending = true
                irqEnabled = false
            } else {
                irqCounter = next
            }
        }

        private var prgBankCount: Int {
            max(1, prgROM.count / Self.prgBankSize)
        }

        private var chrBankCount: Int {
            let size = hasCHRRAM ? chrRAM.count : chrROM.count
            return max(1, size / Self.chrBankSize)
        }

        private func readPRG(from address: UInt16) -> UInt8 {
            guard !prgROM.isEmpty else { return 0 }
            let bank: Int
            switch address {
            case 0x8000...0x9FFF:
                bank = (outerPRGBank * 16 + Int(prgBanks[0])) % prgBankCount
            case 0xA000...0xBFFF:
                bank = (outerPRGBank * 16 + Int(prgBanks[1])) % prgBankCount
            default:
                let fixedSlot = Int((address - 0xC000) / UInt16(Self.prgBankSize))
                bank = max(0, prgBankCount - 2 + fixedSlot) % prgBankCount
            }
            let offset = bank * Self.prgBankSize + Int(address & 0x1FFF)
            return prgROM[offset % prgROM.count]
        }

        private func readCHR(from address: UInt16) -> UInt8 {
            let slot = Int(address) / Self.chrBankSize
            let bank = (outerCHRBank * 256 + Int(chrBanks[slot])) % chrBankCount
            let offset = bank * Self.chrBankSize + (Int(address) % Self.chrBankSize)
            return hasCHRRAM ? chrRAM[offset % chrRAM.count] : chrROM[offset % chrROM.count]
        }

        private func writeLowRegister(_ value: UInt8, address: UInt16) {
            let mask: UInt16 = submapper == 0 ? 0xF003 : 0xF007
            switch address & mask {
            case 0x6000...0x6003:
                let slot = Int((address & mask) - 0x6000)
                chrBanks[slot] = value
            case 0x6004 where submapper == 1:
                mirroringMode = .horizontal
            case 0x6005 where submapper == 1:
                mirroringMode = .vertical
            case 0x6006 where submapper == 1:
                irqCounter = (irqCounter & 0xFF00) | UInt16(value)
            case 0x6007 where submapper == 1:
                irqCounter = (irqCounter & 0x00FF) | (UInt16(value) << 8)
            case 0x7000:
                prgBanks[0] = value
            case 0x7001:
                prgBanks[1] = value
            // The address is decoded through the board-specific mask above.
            // On submapper 0, $7006/$7007 alias to $7002/$7003 under $F003;
            // on submapper 1 they remain $7006/$7007 under $F007.
            case 0x7002:
                guard submapper == 0 else { break }
                irqEnabled = false
                irqPending = false
                a12Edges = 0
                m2Divider = 0
            case 0x7003:
                guard submapper == 0 else { break }
                irqEnabled = true
                irqPending = false
                a12Edges = 0
                m2Divider = 0
            case 0x7006:
                guard submapper == 1 else { break }
                irqEnabled = false
                irqPending = false
                m2Divider = 0
            case 0x7007:
                guard submapper == 1 else { break }
                irqEnabled = true
                irqPending = false
                a12Edges = 0
                m2Divider = 0
            default:
                break
            }
        }
    }
}
