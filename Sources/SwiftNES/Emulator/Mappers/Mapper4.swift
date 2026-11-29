extension NES.Cartridge {
    typealias MMC3 = Mapper4

    /// Mapper 4 (Nintendo MMC3 / TxROM).
    ///
    /// Hardware features:
    /// - 8KB switchable PRG-ROM banks (`R6`, `R7`) with two fixed 8KB banks (second-to-last and last),
    ///   and switchable PRG bank layout via `$8000` bit 6.
    /// - Two 2KB (`R0`, `R1`) and four 1KB (`R2`–`R5`) CHR banks with A12 inversion via `$8000` bit 7,
    ///   supporting both CHR-ROM and 8KB CHR-RAM.
    /// - 8KB PRG-RAM at `$6000-$7FFF` with enable and write-protection control via `$A001`.
    /// - Software-selectable vertical/horizontal nametable mirroring via `$A000` (preserving hardwired
    ///   four-screen mirroring when specified by the cartridge header).
    /// - PPU A12 rising-edge scanline IRQ counter (Sharp / Rev B MMC3 behavior) with M2 low-pass
    ///   filtering and level-triggered IRQ output.
    class Mapper4: Mapper {
        private static let prgBankSize = 0x2000 // 8KB
        private static let chrBankSize = 0x0400 // 1KB
        private static let prgRAMSize = 0x2000  // 8KB
        private static let chrRAMSize = 0x2000  // 8KB

        /// Minimum PPU dot duration A12 must remain low before a rising edge clocks the IRQ counter.
        ///
        /// Real MMC3 hardware requires A12 to stay low across ~3 falling edges of M2 (9–12 PPU dots).
        /// A threshold of 10 PPU dots filters out 4-dot intra-tile/intra-sprite gaps and the 8–9 dot
        /// end-of-scanline HBlank gap (when BG uses `$1000` and sprites use `$0000`), while accepting
        /// full-scanline gaps (~68 or ~280 dots) and manual `$2006`/`$2007` toggles (>= 12 dots).
        static let a12FilterCycles: UInt64 = 10

        let prgROM: [UInt8]
        let chrROM: [UInt8]
        let hasCHRRAM: Bool

        let prgStart: UInt16 = 0x8000
        let prgEnd: UInt16 = 0xFFFF

        private(set) var mirroringMode: NametableMirroring
        private let isFourScreen: Bool

        private var chrRAM: [UInt8]
        private var prgRAM: [UInt8]

        // PRG-RAM protection ($A001): power-on enabled & writable for compatibility.
        private var prgRAMEnabled: Bool = true
        private var prgRAMWriteProtected: Bool = false

        // Bank geometry
        private let prgBankCount: Int
        private let chrBankCount: Int
        private let lastPRGBank: Int
        private let secondToLastPRGBank: Int

        // Banking registers ($8000/$8001)
        private var bankSelect: UInt8 = 0
        private var bankRegisters: [UInt8] = [0, 2, 4, 5, 6, 7, 0, 1]

        // Precomputed byte offsets for the 4 PRG 8KB slots ($8000-$FFFF) and 8 CHR 1KB slots ($0000-$1FFF).
        private var prgBankOffsets: [Int] = [0, 0, 0, 0]
        private var chrBankOffsets: [Int] = [0, 0, 0, 0, 0, 0, 0, 0]

        // IRQ state (Sharp / Rev B MMC3)
        private var irqLatch: UInt8 = 0
        private var irqCounter: UInt8 = 0
        private var irqReload: Bool = false
        private var irqEnabled: Bool = false
        private(set) var irqPending: Bool = false

        // PPU A12 edge detector & low-pass filter state
        private var a12High: Bool = false
        private var a12LowStartCycle: UInt64?
        private var lastObservedPPUCycle: UInt64 = 0

        init(
            programMemory: [UInt8],
            characterMemory: [UInt8],
            mirroringMode: NametableMirroring = .horizontal
        ) {
            self.prgROM = programMemory
            self.chrROM = characterMemory
            self.mirroringMode = mirroringMode
            self.isFourScreen = (mirroringMode == .fourScreen)

            self.hasCHRRAM = characterMemory.isEmpty
            self.chrRAM = characterMemory.isEmpty
                ? [UInt8](repeating: 0, count: Self.chrRAMSize)
                : []
            self.prgRAM = [UInt8](repeating: 0, count: Self.prgRAMSize)

            self.prgBankCount = max(1, programMemory.count / Self.prgBankSize)
            let totalCHRSize = characterMemory.isEmpty ? Self.chrRAMSize : characterMemory.count
            self.chrBankCount = max(1, totalCHRSize / Self.chrBankSize)

            self.lastPRGBank = self.prgBankCount - 1
            self.secondToLastPRGBank = self.prgBankCount >= 2 ? self.prgBankCount - 2 : 0

            updatePRGBankMappings()
            updateCHRBankMappings()
        }

        // MARK: - Memory

        func read(from address: UInt16) -> UInt8 {
            switch address {
            case 0x0000...0x1FFF:
                return readCHR(from: address)
            case 0x6000...0x7FFF:
                guard prgRAMEnabled else { return 0 }
                return prgRAM[Int(address - 0x6000)]
            case 0x8000...0xFFFF:
                return readPRG(from: address)
            default:
                return 0
            }
        }

        func write(_ value: UInt8, to address: UInt16) {
            switch address {
            case 0x0000...0x1FFF:
                writeCHR(value, to: address)
            case 0x6000...0x7FFF:
                guard prgRAMEnabled && !prgRAMWriteProtected else { return }
                prgRAM[Int(address - 0x6000)] = value
            case 0x8000...0xFFFF:
                writeRegister(value, to: address)
            default:
                break
            }
        }

        // MARK: - PPU A12 / IRQ Clocking

        func ppuAddressChanged(_ address: UInt16, ppuCycle: UInt64) {
            // If a cartridge is moved to a fresh PPU whose cycle counter restarted,
            // reset the edge-filter timeline so comparisons remain valid.
            if ppuCycle < lastObservedPPUCycle {
                a12High = false
                a12LowStartCycle = nil
            }
            lastObservedPPUCycle = ppuCycle

            let newA12 = (address & 0x1000) != 0
            if newA12 {
                if !a12High {
                    let qualified: Bool
                    if let lowStart = a12LowStartCycle {
                        qualified = ppuCycle >= lowStart && (ppuCycle - lowStart) >= Self.a12FilterCycles
                    } else {
                        // A12 has been low since power-on / timeline start.
                        qualified = true
                    }

                    if qualified {
                        clockIRQCounter()
                    }
                }
                a12High = true
            } else {
                if a12High {
                    a12LowStartCycle = ppuCycle
                }
                a12High = false
            }
        }

        private func clockIRQCounter() {
            if irqCounter == 0 || irqReload {
                irqCounter = irqLatch
                irqReload = false
            } else {
                irqCounter &-= 1
            }

            if irqCounter == 0 && irqEnabled {
                irqPending = true
            }
        }

        // MARK: - Register Decoding

        private func writeRegister(_ value: UInt8, to address: UInt16) {
            switch address & 0xE001 {
            case 0x8000: // Bank Select ($8000-$9FFE, even)
                bankSelect = value
                updatePRGBankMappings()
                updateCHRBankMappings()

            case 0x8001: // Bank Data ($8001-$9FFF, odd)
                let target = Int(bankSelect & 0x07)
                switch target {
                case 0, 1:
                    // R0 and R1 select 2KB-aligned pairs of 1KB CHR banks (bit 0 ignored).
                    bankRegisters[target] = value & 0xFE
                    updateCHRBankMappings()
                case 2...5:
                    bankRegisters[target] = value
                    updateCHRBankMappings()
                case 6, 7:
                    // R6 and R7 are 6-bit 8KB PRG bank indices (bits 6–7 ignored).
                    bankRegisters[target] = value & 0x3F
                    updatePRGBankMappings()
                default:
                    break
                }

            case 0xA000: // Mirroring ($A000-$BFFE, even)
                guard !isFourScreen else { return }
                mirroringMode = (value & 0x01) == 0 ? .vertical : .horizontal

            case 0xA001: // PRG-RAM Protect ($A001-$BFFF, odd)
                prgRAMEnabled = (value & 0x80) != 0
                prgRAMWriteProtected = (value & 0x40) != 0

            case 0xC000: // IRQ Latch ($C000-$DFFE, even)
                irqLatch = value

            case 0xC001: // IRQ Reload ($C001-$DFFF, odd)
                irqCounter = 0
                irqReload = true

            case 0xE000: // IRQ Disable ($E000-$FFFE, even)
                irqEnabled = false
                irqPending = false

            case 0xE001: // IRQ Enable ($E001-$FFFF, odd)
                irqEnabled = true

            default:
                break
            }
        }

        // MARK: - Bank Resolution

        private func updatePRGBankMappings() {
            let r6 = (Int(bankRegisters[6]) % prgBankCount) * Self.prgBankSize
            let r7 = (Int(bankRegisters[7]) % prgBankCount) * Self.prgBankSize
            let secondLast = secondToLastPRGBank * Self.prgBankSize
            let last = lastPRGBank * Self.prgBankSize

            if (bankSelect & 0x40) == 0 {
                // PRG mode 0: $8000 = R6, $A000 = R7, $C000 = (-2), $E000 = (-1)
                prgBankOffsets[0] = r6
                prgBankOffsets[1] = r7
                prgBankOffsets[2] = secondLast
                prgBankOffsets[3] = last
            } else {
                // PRG mode 1: $8000 = (-2), $A000 = R7, $C000 = R6, $E000 = (-1)
                prgBankOffsets[0] = secondLast
                prgBankOffsets[1] = r7
                prgBankOffsets[2] = r6
                prgBankOffsets[3] = last
            }
        }

        private func updateCHRBankMappings() {
            let r0Lo = (Int(bankRegisters[0] & 0xFE) % chrBankCount) * Self.chrBankSize
            let r0Hi = (Int((bankRegisters[0] & 0xFE) | 0x01) % chrBankCount) * Self.chrBankSize
            let r1Lo = (Int(bankRegisters[1] & 0xFE) % chrBankCount) * Self.chrBankSize
            let r1Hi = (Int((bankRegisters[1] & 0xFE) | 0x01) % chrBankCount) * Self.chrBankSize
            let r2 = (Int(bankRegisters[2]) % chrBankCount) * Self.chrBankSize
            let r3 = (Int(bankRegisters[3]) % chrBankCount) * Self.chrBankSize
            let r4 = (Int(bankRegisters[4]) % chrBankCount) * Self.chrBankSize
            let r5 = (Int(bankRegisters[5]) % chrBankCount) * Self.chrBankSize

            if (bankSelect & 0x80) == 0 {
                // CHR A12 inversion = 0: two 2KB banks at $0000-$0FFF, four 1KB banks at $1000-$1FFF
                chrBankOffsets[0] = r0Lo
                chrBankOffsets[1] = r0Hi
                chrBankOffsets[2] = r1Lo
                chrBankOffsets[3] = r1Hi
                chrBankOffsets[4] = r2
                chrBankOffsets[5] = r3
                chrBankOffsets[6] = r4
                chrBankOffsets[7] = r5
            } else {
                // CHR A12 inversion = 1: four 1KB banks at $0000-$0FFF, two 2KB banks at $1000-$1FFF
                chrBankOffsets[0] = r2
                chrBankOffsets[1] = r3
                chrBankOffsets[2] = r4
                chrBankOffsets[3] = r5
                chrBankOffsets[4] = r0Lo
                chrBankOffsets[5] = r0Hi
                chrBankOffsets[6] = r1Lo
                chrBankOffsets[7] = r1Hi
            }
        }

        private func readPRG(from address: UInt16) -> UInt8 {
            guard !prgROM.isEmpty else { return 0 }
            let slot = Int((address &- 0x8000) >> 13)
            let offset = prgBankOffsets[slot] + Int(address & 0x1FFF)
            return prgROM[offset % prgROM.count]
        }

        private func readCHR(from address: UInt16) -> UInt8 {
            let slot = Int(address >> 10)
            let offset = chrBankOffsets[slot] + Int(address & 0x03FF)
            if hasCHRRAM {
                return chrRAM[offset % chrRAM.count]
            }
            guard !chrROM.isEmpty else { return 0 }
            return chrROM[offset % chrROM.count]
        }

        private func writeCHR(_ value: UInt8, to address: UInt16) {
            guard hasCHRRAM else { return }
            let slot = Int(address >> 10)
            let offset = chrBankOffsets[slot] + Int(address & 0x03FF)
            chrRAM[offset % chrRAM.count] = value
        }
    }
}
