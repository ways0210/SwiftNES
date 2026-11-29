extension NES.Cartridge {
    typealias CNROM = Mapper3
}

extension NES.Cartridge {
    /// iNES Mapper 3 (CNROM): fixed 16KB/32KB PRG-ROM with switchable 8KB CHR-ROM banks.
    ///
    /// - PRG-ROM (`$8000-$FFFF`): Fixed 16KB (mirrored across `$8000-$BFFF` and `$C000-$FFFF`,
    ///   matching NROM-128) or fixed 32KB (`$8000-$FFFF`, matching NROM-256).
    /// - CHR memory (`$0000-$1FFF`): Single switchable 8KB CHR-ROM bank, defaulting to bank 0
    ///   on power-up. Any CPU write to `$8000-$FFFF` selects the 8KB bank wrapped modulo the
    ///   number of available 8KB CHR banks. Standard CNROM boards decode 2 bits (up to 32KB /
    ///   4 banks), while oversized/homebrew CNROM cartridges use up to 8 bits (up to 2MB /
    ///   256 banks). If no CHR-ROM is supplied (`characterMemory.isEmpty`), 8KB of writable
    ///   CHR-RAM is allocated instead.
    /// - PRG-RAM (`$6000-$7FFF`): None; reads return `0` and writes are ignored.
    /// - Mirroring: Fixed from the cartridge header (`mirroringMode`).
    /// - Bus conflicts: Official Nintendo CNROM boards exhibit bus conflicts on `$8000-$FFFF`
    ///   writes (`value & prgROM[address]`), whereas iNES Mapper 3 emulators conventionally
    ///   omit destructive bus-conflict masking unless an NES 2.0 submapper requires it so both
    ///   commercial games (which write via matching ROM lookup tables) and homebrew/oversized
    ///   CNROM cartridges operate reliably.
    class Mapper3: Mapper {
        private static let chrBankSize = 0x2000 // 8KB

        let prgROM: [UInt8]
        let chrROM: [UInt8]
        private var chrRAM: [UInt8]
        let hasCHRRAM: Bool

        let prgStart: UInt16 = 0x8000
        let prgEnd: UInt16 = 0xFFFF

        let mirroringMode: NametableMirroring

        /// Currently selected 8KB CHR bank index (defaults to bank 0 on power-up).
        private(set) var chrBank: Int = 0
        private let chrBankCount: Int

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
                ? [UInt8](repeating: 0, count: Self.chrBankSize)
                : []
            self.chrBankCount = max(1, characterMemory.count / Self.chrBankSize)
        }

        func read(from address: UInt16) -> UInt8 {
            switch address {
            case 0x0000...0x1FFF:
                if hasCHRRAM {
                    return chrRAM[Int(address)]
                }

                let chrAddress = chrBank * Self.chrBankSize + Int(address)
                return chrROM[chrAddress % chrROM.count]

            case 0x6000...0x7FFF:
                // CNROM has no PRG-RAM.
                return 0

            case prgStart...prgEnd:
                guard !prgROM.isEmpty else { return 0 }

                let normalizedAddress = Int(address - prgStart)
                return prgROM[normalizedAddress % prgROM.count]

            default:
                // Unmapped regions (such as $4020-$5FFF expansion space).
                return 0
            }
        }

        func write(_ value: UInt8, to address: UInt16) {
            switch address {
            case 0x0000...0x1FFF:
                // Only writable when the cartridge uses CHR-RAM (no CHR-ROM present).
                guard hasCHRRAM else { return }
                chrRAM[Int(address)] = value

            case 0x6000...0x7FFF:
                // CNROM has no PRG-RAM; ignore writes safely.
                break

            case prgStart...prgEnd:
                // Any CPU write to $8000-$FFFF latches the 8KB CHR bank index.
                // Bus-conflict masking is omitted for broad iNES Mapper 3 compatibility.
                chrBank = Int(value) % chrBankCount

            default:
                break
            }
        }
    }
}
