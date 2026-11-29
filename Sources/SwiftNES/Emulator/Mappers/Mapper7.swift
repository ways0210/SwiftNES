extension NES.Cartridge {
    typealias AxROM = Mapper7
}

extension NES.Cartridge {
    /// iNES Mapper 7 (AxROM: AMROM, ANROM, AN1ROM, AOROM).
    ///
    /// - PRG-ROM: 32KB switchable bank at `$8000-$FFFF` (up to 256KB standard, 512KB oversized).
    /// - CHR: 8KB writable CHR-RAM at `$0000-$1FFF` (or read-only CHR-ROM if supplied).
    /// - PRG-RAM: None (`$6000-$7FFF` unmapped).
    /// - Mirroring: Mapper-controlled 1-screen mirroring via register bit 4 (`0x10`).
    ///   Ignores iNES header mirroring flags and powers up on the lower nametable page.
    class Mapper7: Mapper {
        private static let prgBankSize = 0x8000 // 32KB
        private static let chrRAMSize = 0x2000  // 8KB

        let prgROM: [UInt8]
        let chrROM: [UInt8]

        private var chrRAM: [UInt8]
        let hasCHRRAM: Bool

        let prgStart: UInt16 = 0x8000
        let prgEnd: UInt16 = 0xFFFF

        private(set) var mirroringMode: NametableMirroring

        private var prgBank: Int = 0
        private let prgBankCount: Int
        private let prgBankMask: UInt8

        init(
            programMemory: [UInt8],
            characterMemory: [UInt8],
            mirroringMode: NametableMirroring = .singleScreenLower
        ) {
            self.prgROM = programMemory
            self.chrROM = characterMemory
            self.hasCHRRAM = characterMemory.isEmpty
            self.chrRAM = characterMemory.isEmpty
                ? [UInt8](repeating: 0, count: Self.chrRAMSize)
                : []

            // AxROM hardware always drives CIRAM A10 from bit 4 of its latch,
            // ignoring the iNES header mirroring bit and powering up on page 0.
            _ = mirroringMode
            self.mirroringMode = .singleScreenLower

            let fullBankCount = programMemory.count / Self.prgBankSize
            self.prgBankCount = max(1, fullBankCount)
            // Standard AxROM (<= 256KB / 8 banks) decodes bits 0-2; oversized
            // homebrew AxROM (> 256KB, up to 512KB / 16 banks) decodes bits 0-3.
            self.prgBankMask = fullBankCount > 8 ? 0x0F : 0x07
        }

        func read(from address: UInt16) -> UInt8 {
            switch address {
            case 0x0000...0x1FFF:
                if hasCHRRAM {
                    return chrRAM[Int(address)]
                }
                return chrROM[Int(address) % chrROM.count]
            case prgStart...prgEnd:
                guard !prgROM.isEmpty else { return 0 }
                let bankOffset = prgBank * Self.prgBankSize + Int(address - prgStart)
                return prgROM[bankOffset % prgROM.count]
            default:
                // AxROM has no PRG-RAM ($6000-$7FFF) or expansion memory ($4020-$5FFF).
                return 0
            }
        }

        func write(_ value: UInt8, to address: UInt16) {
            switch address {
            case 0x0000...0x1FFF:
                guard hasCHRRAM else { return }
                chrRAM[Int(address)] = value
            case prgStart...prgEnd:
                // Bank select register ($8000-$FFFF):
                //   7  bit  0
                //   ---- ----
                //   xxxM xPPP  (standard AxROM <= 256KB)
                //   xxxM PPPP  (oversized AxROM > 256KB, up to 512KB)
                //      | ||||
                //      | ++++-- 32KB PRG-ROM bank at $8000-$FFFF
                //      +------- 1-screen nametable page (0 = lower, 1 = upper)
                // Bus conflicts are intentionally not emulated because AOROM boards
                // prevent them and iNES 1.0 cannot distinguish AOROM from ANROM/AMROM.
                prgBank = Int(value & prgBankMask) % prgBankCount
                mirroringMode = (value & 0x10) != 0 ? .singleScreenUpper : .singleScreenLower
            default:
                // Writes outside CHR-RAM and $8000-$FFFF (including $6000-$7FFF) are ignored.
                break
            }
        }
    }
}
