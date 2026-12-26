import Foundation

// MARK: - Mapper 21 / 22 / 23 / 25（Konami VRC2 / VRC4）

extension NES.Cartridge {
    /// VRC2/VRC4 家族。区别只在“寄存器用哪两根地址线选”，所以用一个类 + 可调位偏移搞定：
    /// - 23 = VRC2b / VRC4f（A0、A1）或 VRC4e（A2、A3），运行时按写入地址自动判断
    /// - 21 = VRC4a（A1、A2）/ VRC4c（A6、A7）
    /// - 25 = VRC4b（A1、A0）/ VRC4d（A3、A2）
    /// - 22 = VRC2a（A1、A0，且 CHR 编号要右移一位）
    class MapperVRC: MapperBase {
        private var nibbleShift: Int
        private let autoLayout: Bool
        private let chrShift: Int
        private let isVRC4: Bool

        private var sawLowBits = false
        private var sawHighBits = false
        private var layoutLocked = false

        private var prgBank0 = 0
        private var prgBank1 = 0
        private var chrLowNibble = [Int](repeating: 0, count: 8)
        private var chrHighNibble = [Int](repeating: 0, count: 8)
        private var swapMode = false
        private var wramEnabled = true

        private var irq = VRCIRQ()

        override var irqPending: Bool { irq.pending }

        init(
            programMemory: [UInt8],
            characterMemory: [UInt8],
            mirroringMode: NametableMirroring = .vertical,
            nibbleShift: Int = 2,
            autoLayout: Bool = false,
            chrShift: Int = 0,
            isVRC4: Bool = true
        ) {
            self.nibbleShift = nibbleShift
            self.autoLayout = autoLayout
            self.chrShift = chrShift
            self.isVRC4 = isVRC4
            super.init(programMemory: programMemory, characterMemory: characterMemory, mirroringMode: mirroringMode)
            resetBanks()
        }

        override func resetBanks() {
            prgBank0 = 0
            prgBank1 = 1
            updatePRG()
            updateCHR()
        }

        private var groupShift: Int { nibbleShift + 1 }

        private func observeLayout(_ address: UInt16) {
            guard autoLayout, !layoutLocked else { return }
            let low = (address & 0x03) != 0
            let high = (address & 0x0C) != 0
            if low { sawLowBits = true }
            if high { sawHighBits = true }
            if sawLowBits && !sawHighBits {
                nibbleShift = 0
                layoutLocked = true
            } else if sawHighBits && !sawLowBits {
                nibbleShift = 2
                layoutLocked = true
            }
        }

        private func updatePRG() {
            let secondToLast = max(0, prg8Count - 2)
            if isVRC4 && swapMode {
                setPRG8(0, secondToLast)
                setPRG8(1, prgBank1)
                setPRG8(2, prgBank0)
                setPRG8(3, max(0, prg8Count - 1))
            } else {
                setPRG8(0, prgBank0)
                setPRG8(1, prgBank1)
                setPRG8(2, secondToLast)
                setPRG8(3, max(0, prg8Count - 1))
            }
        }

        private func updateCHR() {
            for slot in 0..<8 {
                let value = chrLowNibble[slot] | (chrHighNibble[slot] << 4)
                let bank = chrShift > 0 ? (value >> chrShift) : value
                setCHR1K(slot, bank & 0xFF)
            }
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            observeLayout(address)

            let block = address & 0xF000
            if block == 0x9000 {
                if !isVRC4 {
                    mirroringMode = (value & 0x01) == 0 ? .vertical : .horizontal
                    return
                }
                switch address & 0x000F {
                case 0x0:
                    switch value & 0x03 {
                    case 0: mirroringMode = .vertical
                    case 1: mirroringMode = .horizontal
                    case 2: mirroringMode = .singleScreenLower
                    default: mirroringMode = .singleScreenUpper
                    }
                case 0x2:
                    swapMode = (value & 0x01) != 0
                    wramEnabled = (value & 0x02) != 0
                    updatePRG()
                default:
                    break
                }
                return
            }

            if block == 0xF000 && isVRC4 {
                switch address & 0x000F {
                case 0x0:
                    irq.setLatchLow(value)
                case 0x1:
                    irq.setLatchHigh(value)
                case 0x2:
                    irq.writeControl(value)
                case 0x3:
                    irq.acknowledge()
                default:
                    break
                }
                return
            }

            let nibble = Int((address >> nibbleShift) & 1)
            let group = Int((address >> groupShift) & 1)
            let bank = nibble == 0 ? Int(value & 0x0F) : Int((value & 0x0F) << 4)

            switch block {
            case 0x8000:
                prgBank0 = (nibble == 0 ? (prgBank0 & 0xF0) : (prgBank0 & 0x0F)) | bank
                prgBank0 &= 0x1F
                updatePRG()
            case 0xA000:
                prgBank1 = (nibble == 0 ? (prgBank1 & 0xF0) : (prgBank1 & 0x0F)) | bank
                prgBank1 &= 0x1F
                updatePRG()
            case 0xB000, 0xC000, 0xD000, 0xE000:
                let base = (Int(block >> 12) - 0x0B) * 2
                let slot = base + group
                guard (0..<8).contains(slot) else { return }
                if nibble == 0 {
                    chrLowNibble[slot] = Int(value & 0x0F)
                } else {
                    chrHighNibble[slot] = Int(value & 0x0F)
                }
                updateCHR()
            default:
                break
            }
        }

        override func cpuClock() {
            guard isVRC4 else { return }
            irq.clockCPU()
        }
    }
}
