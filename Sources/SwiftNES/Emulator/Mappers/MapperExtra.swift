import Foundation

// MARK: - 通用底座

extension NES.Cartridge {
    /// 通用底座：4 个 8KB PRG 槽（$8000/$A000/$C000/$E000）+ 8 个 1KB CHR 槽，
    /// 自带 PRG-RAM 与可选 CHR-RAM。子类只覆写 `writeRegister` 就能做自己的换 bank 逻辑。
    class MapperBase: Mapper {
        let prgROM: [UInt8]
        let chrROM: [UInt8]
        let hasCHRRAM: Bool
        var chrRAM: [UInt8]
        var prgRAM: [UInt8]
        var mirroringMode: NametableMirroring

        let prgStart: UInt16 = 0x8000
        let prgEnd: UInt16 = 0xFFFF

        /// 每个槽在 PRG-ROM 里的字节偏移。
        /// CHR-RAM 容量，CPROM 这类板子是 16KB。
        var chrRAMCapacity: Int { 0x2000 }

        /// 初始化时还不知道子类的容量，先给足 16KB，读的时候按 chrRAMCapacity 收口。
        static let blankCHRRAMSize = 0x4000

        /// 扫描线 IRQ 状态，需要 IRQ 的板子覆写这个。
        var irqPending: Bool { false }

        /// PPU 地址变化回调（MMC2/MMC4 的图案表 latch、JY 的 A12 计数用）。
        func ppuAddressChanged(_ address: UInt16, ppuCycle: UInt64) {}

        var prgBankOffsets: [Int] = [0, 0, 0, 0]
        /// 每个 1KB CHR 槽在 CHR 里的字节偏移。
        var chrBankOffsets: [Int] = [0, 0, 0, 0, 0, 0, 0, 0]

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
                ? [UInt8](repeating: 0, count: Self.blankCHRRAMSize)
                : []
            self.prgRAM = [UInt8](repeating: 0, count: 0x2000)
            resetBanks()
        }

        // MARK: 尺寸

        var prg8Count: Int { max(1, prgROM.count / 0x2000) }
        var prg16Count: Int { max(1, prgROM.count / 0x4000) }
        var prg32Count: Int { max(1, prgROM.count / 0x8000) }
        var chrTotalSize: Int { hasCHRRAM ? min(chrRAM.count, chrRAMCapacity) : max(chrROM.count, 0x2000) }
        var chr1Count: Int { max(1, chrTotalSize / 0x400) }
        var chr2Count: Int { max(1, chrTotalSize / 0x800) }
        var chr4Count: Int { max(1, chrTotalSize / 0x1000) }
        var chr8Count: Int { max(1, chrTotalSize / 0x2000) }

        // MARK: 换 bank

        func resetBanks() {
            prgBankOffsets = [0, 0x2000, 0x4000, 0x6000]
            chrBankOffsets = (0..<8).map { $0 * 0x400 }
        }

        func setPRG8(_ slot: Int, _ bank: Int) {
            prgBankOffsets[max(0, min(3, slot))] = (bank % prg8Count) * 0x2000
        }

        func setPRG8Last(_ slot: Int) {
            setPRG8(slot, prg8Count - 1)
        }

        /// slot 0 = $8000-$BFFF，slot 1 = $C000-$FFFF。
        func setPRG16(_ slot: Int, _ bank: Int) {
            let offset = (bank % prg16Count) * 0x4000
            let base = max(0, min(1, slot)) * 2
            prgBankOffsets[base] = offset
            prgBankOffsets[base + 1] = offset + 0x2000
        }

        func setPRG16Last(_ slot: Int) {
            setPRG16(slot, prg16Count - 1)
        }

        func setPRG32(_ bank: Int) {
            let offset = (bank % prg32Count) * 0x8000
            prgBankOffsets = [offset, offset + 0x2000, offset + 0x4000, offset + 0x6000]
        }

        func setCHR1K(_ slot: Int, _ bank: Int) {
            chrBankOffsets[max(0, min(7, slot))] = (bank % chr1Count) * 0x400
        }

        func setCHR2K(_ slot: Int, _ bank: Int) {
            let offset = (bank % chr2Count) * 0x800
            let base = max(0, min(3, slot)) * 2
            chrBankOffsets[base] = offset
            chrBankOffsets[base + 1] = offset + 0x400
        }

        func setCHR4K(_ slot: Int, _ bank: Int) {
            let offset = (bank % chr4Count) * 0x1000
            let base = max(0, min(1, slot)) * 4
            for index in 0..<4 {
                chrBankOffsets[base + index] = offset + index * 0x400
            }
        }

        func setCHR8K(_ bank: Int) {
            let offset = (bank % chr8Count) * 0x2000
            for index in 0..<8 {
                chrBankOffsets[index] = offset + index * 0x400
            }
        }

        // MARK: 内存

        func read(from address: UInt16) -> UInt8 {
            switch address {
            case 0x0000...0x1FFF:
                let slot = Int(address >> 10)
                let offset = chrBankOffsets[slot] + Int(address & 0x03FF)
                if hasCHRRAM {
                    return chrRAM[offset % max(min(chrRAM.count, chrRAMCapacity), 1)]
                }
                guard !chrROM.isEmpty else { return 0 }
                return chrROM[offset % chrROM.count]

            case 0x6000...0x7FFF:
                return prgRAM[Int(address - 0x6000)]

            case 0x8000...0xFFFF:
                guard !prgROM.isEmpty else { return 0 }
                let slot = Int((address - 0x8000) >> 13)
                let offset = prgBankOffsets[slot] + Int(address & 0x1FFF)
                return prgROM[offset % prgROM.count]

            default:
                return 0
            }
        }

        func write(_ value: UInt8, to address: UInt16) {
            switch address {
            case 0x0000...0x1FFF:
                guard hasCHRRAM else { return }
                let slot = Int(address >> 10)
                let offset = chrBankOffsets[slot] + Int(address & 0x03FF)
                chrRAM[offset % max(min(chrRAM.count, chrRAMCapacity), 1)] = value

            case 0x4020...0x5FFF:
                // NINA 这类板子的寄存器在 $4100-$5FFF。
                writeRegister(value, to: address)

            case 0x6000...0x7FFF:
                writeLow(value, to: address)

            case 0x8000...0xFFFF:
                writeRegister(value, to: address)

            default:
                break
            }
        }

        /// 子类在这里处理 $8000-$FFFF 的写（换 bank / 镜像 / IRQ）。
        func writeRegister(_ value: UInt8, to address: UInt16) {}

        /// 子类在这里处理 $6000-$7FFF 的写；默认就是写 PRG-RAM。
        func writeLow(_ value: UInt8, to address: UInt16) {
            prgRAM[Int(address - 0x6000)] = value
        }
    }
}

// MARK: - Mapper 66 / 11（GNROM、Color Dreams）

extension NES.Cartridge {
    /// Mapper 66：一个寄存器同时选 32KB PRG 和 8KB CHR（高 4 位 PRG，低 4 位 CHR）。
    /// Mapper 11（Color Dreams）用同样的思路，区别是 CHR 位宽小。
    class MapperGNROM: MapperBase {
        private let useColorDreamsLayout: Bool

        init(
            programMemory: [UInt8],
            characterMemory: [UInt8],
            mirroringMode: NametableMirroring = .horizontal,
            colorDreamsLayout: Bool = false
        ) {
            self.useColorDreamsLayout = colorDreamsLayout
            super.init(programMemory: programMemory, characterMemory: characterMemory, mirroringMode: mirroringMode)
            resetBanks()
        }

        override func resetBanks() {
            setPRG32(0)
            setCHR8K(0)
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            let prgBank: Int
            let chrBank: Int
            if useColorDreamsLayout {
                prgBank = Int((value >> 4) & 0x03)
                chrBank = Int(value & 0x0F)
            } else {
                prgBank = Int((value >> 4) & 0x0F)
                chrBank = Int(value & 0x0F)
            }
            setPRG32(prgBank)
            setCHR8K(chrBank)
        }
    }

    /// Mapper 232（Codemasters / BF9096 Quattro）：靠写 $C000-$FFFF 选 64KB 组。
    class Mapper232: MapperBase {
        override func resetBanks() {
            setPRG32(0)
            setCHR8K(0)
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            guard address >= 0xC000 else { return }
            let block = Int((value >> 3) & 0x03)
            setPRG32(block)
            setCHR8K(block)
        }
    }
}

// MARK: - Mapper 13（CPROM）

extension NES.Cartridge {
    /// Mapper 13（CPROM）：板上是 16KB CHR-RAM，$1000 那半可换 4KB 块。
    class MapperCPROM: MapperBase {
        override var chrRAMCapacity: Int { 0x4000 }

        override func resetBanks() {
            setCHR4K(0, 0)
            setCHR4K(1, 1)
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            setCHR4K(1, Int(value & 0x03))
        }
    }
}

// MARK: - Mapper 34（BNROM / NINA-001）

extension NES.Cartridge {
    /// Mapper 34：整块 32KB PRG 换 bank，CHR 固定（有 CHR-RAM 的版本直接写 CHR-RAM）。
    class MapperBNROM: MapperBase {
        override func resetBanks() {
            setPRG32(0)
            setCHR8K(0)
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            if hasCHRRAM {
                setPRG32(Int(value))
            } else {
                setPRG32(Int(value & 0x0F))
            }
        }
    }
}

// MARK: - Mapper 71（Codemasters）

extension NES.Cartridge {
    /// Mapper 71：$C000-$FFFF 写 16KB PRG bank；$8000-$9FFF 写单屏镜像。
    class MapperCodemasters: MapperBase {
        override func resetBanks() {
            setPRG16(0, 0)
            setPRG16Last(1)
            setCHR8K(0)
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            switch address {
            case 0x8000...0x9FFF:
                mirroringMode = (value & 0x10) != 0 ? .singleScreenUpper : .singleScreenLower
            case 0xC000...0xFFFF:
                setPRG16(0, Int(value))
            default:
                break
            }
        }
    }
}

// MARK: - Mapper 79 / 113 / 146（NINA-003/006 与同类）

extension NES.Cartridge {
    /// Mapper 79 / 146：$4100-$5FFF 写，低位选 8KB CHR、高位选 32KB PRG。
    /// Mapper 113：同样的口，但低位选 PRG、高位选 CHR。
    class MapperNINA: MapperBase {
        private let prgInLowBits: Bool

        init(
            programMemory: [UInt8],
            characterMemory: [UInt8],
            mirroringMode: NametableMirroring = .horizontal,
            prgInLowBits: Bool = false
        ) {
            self.prgInLowBits = prgInLowBits
            super.init(programMemory: programMemory, characterMemory: characterMemory, mirroringMode: mirroringMode)
            resetBanks()
        }

        override func resetBanks() {
            setPRG32(0)
            setCHR8K(0)
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            guard address >= 0x4100, address <= 0x5FFF else { return }
            let low = Int(value & 0x07)
            let high = Int((value >> 3) & 0x07)
            if prgInLowBits {
                setPRG32(low)
                setCHR8K(high)
            } else {
                setCHR8K(low)
                setPRG32(high)
            }
        }
    }

    /// Mapper 180：$8000 选 16KB PRG（固定在 $8000），CHR 固定 8KB。
    class Mapper180: MapperBase {
        override func resetBanks() {
            setPRG16(0, 0)
            setPRG16Last(1)
            setCHR8K(0)
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            guard address <= 0x9FFF else { return }
            setPRG16(0, Int(value))
        }
    }
}

// MARK: - Mapper 87

extension NES.Cartridge {
    /// Mapper 87：PRG 32KB 固定，8KB CHR 只有两块靠 bit0 切。
    class MapperCHRSwap: MapperBase {
        override func resetBanks() {
            setPRG16(0, 0)
            setPRG16Last(1)
            setCHR8K(0)
        }

        override func writeLow(_ value: UInt8, to address: UInt16) {
            setCHR8K(Int(value & 0x01))
        }
    }
}

// MARK: - Mapper 9 / 10（MMC2 / MMC4）

extension NES.Cartridge {
    /// Mapper 9（MMC2）：$A000 选 8KB PRG，CHR 用两个 4KB 块，并靠 PPU 读 $FD/$FE
    /// 切换下一张图案表（Punch-Out 的动画就是这么做的）。
    class MapperMMC2: MapperBase {
        private var latch0: Int = 0
        private var latch1: Int = 0
        private var chrBank0: Int = 0
        private var chrBank1: Int = 0

        override func resetBanks() {
            setPRG8(0, 0)
            setPRG8(1, 1)
            setPRG8Last(2)
            setPRG8Last(3)
            applyCHR()
        }

        private func applyCHR() {
            setCHR4K(0, latch0 == 0 ? chrBank0 : chrBank0 + 1)
            setCHR4K(1, latch1 == 0 ? chrBank1 : chrBank1 + 1)
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            switch address {
            case 0xA000...0xAFFF:
                setPRG8(0, Int(value & 0x0F))
            case 0xB000...0xBFFF:
                chrBank0 = Int(value & 0x1F) & 0x1E
                applyCHR()
            case 0xC000...0xCFFF:
                chrBank1 = Int(value & 0x1F) & 0x1E
                applyCHR()
            case 0xD000...0xDFFF:
                chrBank0 = Int(value & 0x1F) & 0x1E
                applyCHR()
            case 0xE000...0xEFFF:
                chrBank1 = Int(value & 0x1F) & 0x1E
                applyCHR()
            case 0xF000...0xFFFF:
                mirroringMode = (value & 0x01) != 0 ? .vertical : .horizontal
            default:
                break
            }
        }

        override func ppuAddressChanged(_ address: UInt16, ppuCycle: UInt64) {
            // $0FD8：图案表 0 的低位块读完 → 切 latch0 = 0；$0FE8 → latch0 = 1（同理表 1）。
            if address >= 0x0FD8, address <= 0x0FDF {
                if latch0 != 0 { latch0 = 0; applyCHR() }
            } else if address >= 0x0FE8, address <= 0x0FEF {
                if latch0 != 1 { latch0 = 1; applyCHR() }
            } else if address >= 0x1FD8, address <= 0x1FDF {
                if latch1 != 0 { latch1 = 0; applyCHR() }
            } else if address >= 0x1FE8, address <= 0x1FEF {
                if latch1 != 1 { latch1 = 1; applyCHR() }
            }
        }
    }

    /// Mapper 10（MMC4）：PRG 是 $8000 16KB 可换 + $C000 固定，CHR 也是 4KB latch（Fire Emblem）。
    class MapperMMC4: MapperBase {
        private var latch0: Int = 0
        private var latch1: Int = 0
        private var chrBank0: Int = 0
        private var chrBank1: Int = 0

        override func resetBanks() {
            setPRG16(0, 0)
            setPRG16Last(1)
            applyCHR()
        }

        private func applyCHR() {
            setCHR4K(0, latch0 == 0 ? chrBank0 : chrBank0 + 1)
            setCHR4K(1, latch1 == 0 ? chrBank1 : chrBank1 + 1)
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            switch address {
            case 0xA000...0xAFFF:
                setPRG16(0, Int(value & 0x0F))
            case 0xB000...0xBFFF:
                chrBank0 = Int(value & 0x1F) & 0x1E
                applyCHR()
            case 0xC000...0xCFFF:
                chrBank1 = Int(value & 0x1F) & 0x1E
                applyCHR()
            case 0xD000...0xDFFF:
                chrBank0 = Int(value & 0x1F) & 0x1E
                applyCHR()
            case 0xE000...0xEFFF:
                chrBank1 = Int(value & 0x1F) & 0x1E
                applyCHR()
            case 0xF000...0xFFFF:
                mirroringMode = (value & 0x01) != 0 ? .vertical : .horizontal
            default:
                break
            }
        }

        override func ppuAddressChanged(_ address: UInt16, ppuCycle: UInt64) {
            if address >= 0x0FD8, address <= 0x0FDF {
                if latch0 != 0 { latch0 = 0; applyCHR() }
            } else if address >= 0x0FE8, address <= 0x0FEF {
                if latch0 != 1 { latch0 = 1; applyCHR() }
            } else if address >= 0x1FD8, address <= 0x1FDF {
                if latch1 != 0 { latch1 = 0; applyCHR() }
            } else if address >= 0x1FE8, address <= 0x1FEF {
                if latch1 != 1 { latch1 = 1; applyCHR() }
            }
        }
    }
}

// MARK: - Mapper 91（J.Y. Company の ASIC）

extension NES.Cartridge {
    /// Mapper 91：CHR 在 $6000-$6003 选 2KB，PRG 在 $7000/$7001 选 8KB，
    /// 扫描线靠固定的 64 次 PPU A12 上升触发。
    class MapperJY: MapperBase {
        /// A12 上升计数到 64 就发 IRQ。
        private let irqThreshold = 64
        private var a12Counter = 0
        private var irqEnabled = false
        private var irqFlag = false
        private var a12High = false

        override var irqPending: Bool { irqFlag }

        override func resetBanks() {
            setPRG8(0, 0)
            setPRG8(1, 1)
            setPRG16Last(1)
            setCHR2K(0, 0)
            setCHR2K(1, 1)
            setCHR2K(2, 2)
            setCHR2K(3, 3)
        }

        override func writeLow(_ value: UInt8, to address: UInt16) {
            writeRegister(value, to: address)
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            let masked = address & 0xF007
            switch masked {
            case 0x6000:
                setCHR2K(0, Int(value & 0x3F))
            case 0x6001:
                setCHR2K(1, Int(value & 0x3F))
            case 0x6002:
                setCHR2K(2, Int(value & 0x3F))
            case 0x6003:
                setCHR2K(3, Int(value & 0x3F))
            case 0x7000:
                setPRG8(0, Int(value & 0x3F))
            case 0x7001:
                setPRG8(1, Int(value & 0x3F))
            case 0x7006:
                irqFlag = false
            case 0x7007:
                a12Counter = 0
                irqFlag = false
                irqEnabled = true
            default:
                // submapper 0 的 $8000-$9FFF 是外层 bank，普通 ROM 很少用，忽略。
                break
            }
        }

        override func ppuAddressChanged(_ address: UInt16, ppuCycle: UInt64) {
            let newA12 = (address & 0x1000) != 0
            if newA12 && !a12High {
                a12Counter += 1
                if irqEnabled && a12Counter >= irqThreshold {
                    irqFlag = true
                    irqEnabled = false
                }
            }
            a12High = newA12
        }
    }
}

// MARK: - 兜底：不认识的 Mapper 也让它跑起来

extension NES.Cartridge {
    /// 不认识的 Mapper 不再直接报错：按 ROM 尺寸猜一个最像的板子。
    ///
    /// - 没有 CHR-ROM（用 CHR-RAM）→ 当 UxROM（16KB PRG 换 bank）
    /// - PRG 只有 32KB 且带 CHR-ROM → 当 CNROM（8KB CHR 换 bank）
    /// - 其余 → 当 MMC3
    ///
    /// 猜不一定 100% 对，但比“开不了”强得多，而且打不开时界面会提示用的是兼容模式。
    class MapperCompat: MapperBase {
        enum Kind {
            case uxrom
            case cnrom
            case mmc3
        }

        let kind: Kind

        override init(
            programMemory: [UInt8],
            characterMemory: [UInt8],
            mirroringMode: NametableMirroring = .horizontal
        ) {
            if characterMemory.isEmpty {
                kind = .uxrom
            } else if programMemory.count <= 0x8000 {
                kind = .cnrom
            } else {
                kind = .mmc3
            }
            super.init(programMemory: programMemory, characterMemory: characterMemory, mirroringMode: mirroringMode)
        }

        override func resetBanks() {
            switch kind {
            case .uxrom:
                setPRG16(0, 0)
                setPRG16Last(1)
                setCHR8K(0)
            case .cnrom:
                setPRG16(0, 0)
                setPRG16Last(1)
                setCHR8K(0)
            case .mmc3:
                setPRG8(0, 0)
                setPRG8(1, 1)
                setPRG8(2, prg8Count >= 2 ? prg8Count - 2 : 0)
                setPRG8Last(3)
                for slot in 0..<8 { setCHR1K(slot, slot) }
            }
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            switch kind {
            case .uxrom:
                setPRG16(0, Int(value))
            case .cnrom:
                setCHR8K(Int(value & 0x0F))
            case .mmc3:
                // MMC3 的寄存器太细，这里只做最常见的“整块换 bank”，保证能进游戏。
                if (address & 0xE001) == 0x8001 {
                    setPRG8(0, Int(value & 0x3F))
                }
            }
        }
    }
}
