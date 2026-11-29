extension NES.Cartridge {
    typealias MMC1 = Mapper1
}

extension NES.Cartridge {
    /// Nintendo MMC1 (SxROM / iNES Mapper 1).
    ///
    /// Supports serial 5-bit register loading across `$8000-$FFFF`, all PRG and
    /// CHR banking modes, dynamic nametable mirroring, 8KB PRG-RAM at
    /// `$6000-$7FFF` with MMC1B/C chip-enable control, 8KB CHR-RAM when no
    /// CHR-ROM is present, and SUROM 512KB PRG-ROM outer-bank switching via
    /// bit 4 of CHR bank 0.
    ///
    /// - Note: Real MMC1 silicon ignores writes occurring on consecutive CPU
    ///   cycles (notably the second write of 6502 read-modify-write instructions
    ///   such as `INC $FFFF`). Because `NES.CPU` currently executes at
    ///   instruction granularity without issuing RMW dummy writes and `Memory`
    ///   does not carry a per-access CPU cycle timestamp, consecutive-cycle
    ///   write filtering is not applied here.
    class Mapper1: Mapper {
        private enum Size {
            static let chrBank4KB = 0x1000
            static let chrRAM = 0x2000
            static let prgRAM = 0x2000
            static let prgBank16KB = 0x4000
            static let standardPRGMax = 256 * 1024
        }

        let prgROM: [UInt8]
        let chrROM: [UInt8]
        private var chrRAM: [UInt8]
        let hasCHRRAM: Bool

        let prgStart: UInt16 = 0x8000
        let prgEnd: UInt16 = 0xFFFF

        private(set) var mirroringMode: NametableMirroring

        // Internal MMC1 registers
        private var shiftRegister: UInt8 = 0x10
        private var controlRegister: UInt8
        private var chrBank0: UInt8 = 0
        private var chrBank1: UInt8 = 0
        private var prgBank: UInt8 = 0

        // 8KB PRG-RAM ($6000-$7FFF), enabled at power-up (PRG bank bit 4 == 0)
        private var prgRAM: [UInt8]
        private var prgRAMEnabled: Bool = true

        // Decoded control register fields:
        // Bit 4: CHR bank mode (0: 8KB single bank; 1: two 4KB banks)
        // Bits 3-2: PRG bank mode (0/1: 32KB; 2: fix first at $8000; 3: fix last at $C000)
        // Bits 1-0: Nametable mirroring
        private var prgBankMode: UInt8 { (controlRegister >> 2) & 0x03 }
        private var chrBankMode: UInt8 { (controlRegister >> 4) & 0x01 }

        // Cached geometry constants for hot-path PRG reads
        private let prgBankCount: Int
        // SUROM boards (> 256KB PRG-ROM, e.g. 512KB) wire CHR bank 0 bit 4 to PRG A18
        private let isSUROM: Bool

        init(programMemory: [UInt8], characterMemory: [UInt8], mirroringMode: NametableMirroring = .horizontal) {
            self.prgROM = programMemory
            self.chrROM = characterMemory
            self.prgBankCount = programMemory.count / Size.prgBank16KB
            self.isSUROM = programMemory.count > Size.standardPRGMax
            self.mirroringMode = mirroringMode
            self.hasCHRRAM = characterMemory.isEmpty
            self.chrRAM = characterMemory.isEmpty
                ? [UInt8](repeating: 0, count: Size.chrRAM)
                : []
            self.prgRAM = [UInt8](repeating: 0, count: Size.prgRAM)

            // Power-up state:
            // - shiftRegister = 0x10 (empty, bit 4 sentinel set)
            // - controlRegister bits 2-3 = 0x0C (PRG mode 3: switchable $8000, fixed last bank at $C000)
            // - controlRegister bit 4 = 0 (8KB CHR bank mode)
            // - controlRegister bits 0-1 synced with initial header mirroring
            let initialMirroringBits: UInt8
            switch mirroringMode {
            case .singleScreenLower: initialMirroringBits = 0x00
            case .singleScreenUpper: initialMirroringBits = 0x01
            case .vertical: initialMirroringBits = 0x02
            case .horizontal, .fourScreen: initialMirroringBits = 0x03
            }
            self.shiftRegister = 0x10
            self.controlRegister = 0x0C | initialMirroringBits
        }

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
                guard prgRAMEnabled else { return }
                prgRAM[Int(address - 0x6000)] = value
            case 0x8000...0xFFFF:
                writeLoadRegister(value, to: address)
            default:
                break
            }
        }

        // MARK: - CHR Banking ($0000-$1FFF)

        private func resolveCHRAddress(for address: UInt16, storageCount: Int) -> Int {
            let chrAddress: Int
            if chrBankMode == 0 {
                // 8KB CHR mode: chrBank0 selects an 8KB bank (low bit ignored)
                let bankOffset = Int(chrBank0 & 0x1E) * Size.chrBank4KB
                chrAddress = bankOffset + Int(address)
            } else {
                // 4KB CHR mode: two independent 4KB banks
                if address < 0x1000 {
                    let bankOffset = Int(chrBank0 & 0x1F) * Size.chrBank4KB
                    chrAddress = bankOffset + Int(address)
                } else {
                    let bankOffset = Int(chrBank1 & 0x1F) * Size.chrBank4KB
                    chrAddress = bankOffset + Int(address - 0x1000)
                }
            }
            return chrAddress % storageCount
        }

        private func readCHR(from address: UInt16) -> UInt8 {
            if hasCHRRAM {
                guard !chrRAM.isEmpty else { return 0 }
                return chrRAM[resolveCHRAddress(for: address, storageCount: chrRAM.count)]
            }
            guard !chrROM.isEmpty else { return 0 }
            return chrROM[resolveCHRAddress(for: address, storageCount: chrROM.count)]
        }

        private func writeCHR(_ value: UInt8, to address: UInt16) {
            guard hasCHRRAM, !chrRAM.isEmpty else { return }
            chrRAM[resolveCHRAddress(for: address, storageCount: chrRAM.count)] = value
        }

        // MARK: - PRG Banking ($8000-$FFFF)

        private func readPRG(from address: UInt16) -> UInt8 {
            guard !prgROM.isEmpty else { return 0 }

            guard prgBankCount > 0 else {
                return prgROM[Int(address - 0x8000) % prgROM.count]
            }

            // On SUROM (512KB PRG-ROM), bit 4 of CHR bank 0 selects the 256KB outer
            // bank (banks 0..15 vs 16..31) for all PRG reads, including fixed banks.
            let outerBankOffset = isSUROM && (chrBank0 & 0x10) != 0 ? 16 : 0

            let selectedBank: Int
            let offsetInBank: Int

            switch prgBankMode {
            case 0, 1:
                // 32KB bank mode: switch 32KB at $8000-$FFFF, ignoring bit 0 of prgBank
                let baseBank = outerBankOffset + Int(prgBank & 0x0E)
                if address < 0xC000 {
                    selectedBank = baseBank
                    offsetInBank = Int(address - 0x8000)
                } else {
                    selectedBank = baseBank + 1
                    offsetInBank = Int(address - 0xC000)
                }

            case 2:
                // Fix first 16KB bank at $8000; switch 16KB bank at $C000
                if address < 0xC000 {
                    selectedBank = outerBankOffset
                    offsetInBank = Int(address - 0x8000)
                } else {
                    selectedBank = outerBankOffset + Int(prgBank & 0x0F)
                    offsetInBank = Int(address - 0xC000)
                }

            case 3:
                // Switch 16KB bank at $8000; fix last 16KB bank at $C000
                if address < 0xC000 {
                    selectedBank = outerBankOffset + Int(prgBank & 0x0F)
                    offsetInBank = Int(address - 0x8000)
                } else {
                    let lastLocalBank = isSUROM ? 15 : (prgBankCount - 1)
                    selectedBank = outerBankOffset + lastLocalBank
                    offsetInBank = Int(address - 0xC000)
                }

            default:
                selectedBank = 0
                offsetInBank = Int(address - 0x8000) % Size.prgBank16KB
            }

            let wrappedBank = selectedBank % prgBankCount
            return prgROM[wrappedBank * Size.prgBank16KB + offsetInBank]
        }

        // MARK: - Serial Load Register ($8000-$FFFF)

        private func writeLoadRegister(_ value: UInt8, to address: UInt16) {
            if (value & 0x80) != 0 {
                // Bit 7 set: reset shift register and lock $C000-$FFFF to last bank (PRG mode 3)
                // without modifying mirroring or CHR bank mode.
                shiftRegister = 0x10
                controlRegister |= 0x0C
                return
            }

            let isFifthWrite = (shiftRegister & 0x01) != 0
            shiftRegister = (shiftRegister >> 1) | ((value & 0x01) << 4)

            if isFifthWrite {
                let registerValue = shiftRegister
                shiftRegister = 0x10
                updateRegister(value: registerValue, address: address)
            }
        }

        private func updateRegister(value: UInt8, address: UInt16) {
            let region = (address >> 13) & 0x03

            switch region {
            case 0: // Control ($8000-$9FFF)
                controlRegister = value & 0x1F
                switch controlRegister & 0x03 {
                case 0: mirroringMode = .singleScreenLower
                case 1: mirroringMode = .singleScreenUpper
                case 2: mirroringMode = .vertical
                case 3: mirroringMode = .horizontal
                default: break
                }

            case 1: // CHR Bank 0 ($A000-$BFFF)
                chrBank0 = value & 0x1F

            case 2: // CHR Bank 1 ($C000-$DFFF)
                chrBank1 = value & 0x1F

            case 3: // PRG Bank ($E000-$FFFF)
                prgBank = value & 0x0F
                prgRAMEnabled = (value & 0x10) == 0

            default:
                break
            }
        }
    }
}
