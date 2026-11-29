extension NES.Cartridge {
    typealias UxROM = Mapper2
}

extension NES.Cartridge {
    /// iNES Mapper 2 (UxROM: UNROM, UOROM, and oversized homebrew variants).
    ///
    /// Hardware memory map:
    /// - CPU `$6000-$7FFF`: Unmapped (UxROM boards have no PRG-RAM). Reads return `0`; writes are ignored.
    /// - CPU `$8000-$BFFF`: 16 KB switchable PRG-ROM bank (defaults to bank `0` on power-up).
    /// - CPU `$C000-$FFFF`: 16 KB PRG-ROM bank fixed to the last 16 KB bank.
    /// - PPU `$0000-$1FFF`: 8 KB writable CHR-RAM (when `characterMemory` is empty), or read-only CHR-ROM.
    /// - Nametable mirroring: Fixed by solder pads (set from the cartridge header).
    ///
    /// Bank select register (`$8000-$FFFF`, write-only):
    /// - Any CPU write in `$8000-$FFFF` latches the new 16 KB PRG-ROM bank for `$8000-$BFFF`,
    ///   wrapped safely modulo the number of 16 KB PRG banks. This supports UNROM (128 KB / 8 banks / 3-bit),
    ///   UOROM (256 KB / 16 banks / 4-bit), and oversized homebrew UxROM ROMs up to 4 MB (256 banks / 8-bit).
    /// - Bus conflicts are intentionally not emulated for standard iNES Mapper 2: licensed games
    ///   match bank-switch writes against ROM tables so they behave identically, while homebrew,
    ///   flash cartridges, and UNROM-512 derivatives rely on clean latch writes without bus conflicts.
    class Mapper2: Mapper {
        private enum Size {
            static let prgBank = 0x4000 // 16 KB
            static let chrRAM = 0x2000  // 8 KB
        }

        let prgROM: [UInt8]
        let chrROM: [UInt8]

        private var chrRAM: [UInt8]
        let hasCHRRAM: Bool

        let prgStart: UInt16 = 0x8000
        let prgEnd: UInt16 = 0xFFFF

        let mirroringMode: NametableMirroring

        /// Number of 16 KB PRG-ROM banks (clamped to at least 1 to prevent division by zero
        /// on empty or undersized PRG-ROM buffers).
        private let prgBankCount: Int

        /// Index of the fixed last 16 KB PRG-ROM bank mapped at `$C000-$FFFF`.
        private let lastPRGBank: Int

        /// Currently latched 16 KB PRG-ROM bank mapped at `$8000-$BFFF` (power-up: bank `0`).
        private(set) var selectedPRGBank: Int = 0

        init(
            programMemory: [UInt8],
            characterMemory: [UInt8],
            mirroringMode: NametableMirroring = .horizontal
        ) {
            self.prgROM = programMemory
            self.chrROM = characterMemory
            self.mirroringMode = mirroringMode
            self.hasCHRRAM = characterMemory.isEmpty
            self.chrRAM = characterMemory.isEmpty
                ? [UInt8](repeating: 0, count: Size.chrRAM)
                : []
            self.prgBankCount = max(1, programMemory.count / Size.prgBank)
            self.lastPRGBank = self.prgBankCount - 1
        }

        func read(from address: UInt16) -> UInt8 {
            switch address {
            case 0x0000...0x1FFF:
                if hasCHRRAM {
                    return chrRAM[Int(address)]
                }
                return chrROM[Int(address) % chrROM.count]

            case 0x8000...0xBFFF:
                guard !prgROM.isEmpty else { return 0 }
                let offset = Int(address - 0x8000)
                let prgIndex = selectedPRGBank * Size.prgBank + offset
                return prgROM[prgIndex % prgROM.count]

            case 0xC000...0xFFFF:
                guard !prgROM.isEmpty else { return 0 }
                let offset = Int(address - 0xC000)
                let prgIndex = lastPRGBank * Size.prgBank + offset
                return prgROM[prgIndex % prgROM.count]

            default:
                // $2000-$5FFF (unmapped) and $6000-$7FFF (UxROM has no PRG-RAM)
                return 0
            }
        }

        func write(_ value: UInt8, to address: UInt16) {
            switch address {
            case 0x0000...0x1FFF:
                guard hasCHRRAM else { return }
                chrRAM[Int(address)] = value

            case 0x8000...0xFFFF:
                selectedPRGBank = Int(value) % prgBankCount

            default:
                // $2000-$5FFF (unmapped) and $6000-$7FFF (UxROM has no PRG-RAM)
                break
            }
        }
    }
}
