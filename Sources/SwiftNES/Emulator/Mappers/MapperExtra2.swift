import Foundation

// MARK: - 第二批板子：VRC6 / VRC1 / VRC7 / FME-7 / Irem / Taito / Sunsoft

extension NES.Cartridge {
    /// VRC6（mapper 24 = VRC6b，26 = VRC6a 的近似支持）。
    /// PRG 16KB 可换 + 末 16KB 固定，CHR 8×1KB，IRQ 与 VRC4 同一套。
    class MapperVRC6: MapperBase {
        private let hasIRQ: Bool
        private var irq = VRCIRQ()

        override var irqPending: Bool { irq.pending }

        init(
            programMemory: [UInt8],
            characterMemory: [UInt8],
            mirroringMode: NametableMirroring = .vertical,
            hasIRQ: Bool = true
        ) {
            self.hasIRQ = hasIRQ
            super.init(programMemory: programMemory, characterMemory: characterMemory, mirroringMode: mirroringMode)
            resetBanks()
        }

        override func resetBanks() {
            setPRG16(0, 0)
            setPRG16Last(1)
            for slot in 0..<8 { setCHR1K(slot, slot) }
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            switch address & 0xF000 {
            case 0x8000:
                setPRG16(0, Int(value & 0x0F))
            case 0xB000:
                guard (address & 0x000F) == 3 else { return }
                switch value & 0x03 {
                case 0: mirroringMode = .vertical
                case 1: mirroringMode = .horizontal
                case 2: mirroringMode = .singleScreenLower
                default: mirroringMode = .singleScreenUpper
                }
            case 0xC000, 0xD000:
                let base = Int((address >> 12) - 0x0C) * 4
                let slot = base + Int(address & 0x03)
                setCHR1K(slot, Int(value & 0x0F))
            case 0xE000:
                guard hasIRQ else { return }
                switch address & 0x000F {
                case 0: irq.setLatch(value)
                case 1: irq.writeControl(value)
                case 2: irq.acknowledge()
                default: break
                }
            default:
                break
            }
        }

        override func cpuClock() {
            guard hasIRQ else { return }
            irq.clockCPU()
        }
    }

    /// VRC1（mapper 75）：PRG 3×8KB + 末 8KB 固定，CHR 2×4KB，横/纵镜像。
    class MapperVRC1: MapperBase {
        private var chrLow0 = 0
        private var chrLow1 = 0
        private var chrHigh0 = 0
        private var chrHigh1 = 0

        override func resetBanks() {
            setPRG8(0, 0)
            setPRG8(1, 1)
            setPRG8(2, 2)
            setPRG8Last(3)
            updateCHR()
        }

        private func updateCHR() {
            setCHR4K(0, chrLow0 | (chrHigh0 << 4))
            setCHR4K(1, chrLow1 | (chrHigh1 << 4))
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            switch address & 0xF000 {
            case 0x8000:
                setPRG8(0, Int(value & 0x0F))
            case 0x9000:
                mirroringMode = (value & 0x01) == 0 ? .vertical : .horizontal
                chrHigh0 = Int((value >> 1) & 0x01)
                chrHigh1 = Int((value >> 2) & 0x03)
                updateCHR()
            case 0xA000:
                setPRG8(1, Int(value & 0x0F))
            case 0xC000:
                setPRG8(2, Int(value & 0x0F))
            case 0xE000:
                chrLow0 = Int(value & 0x0F)
                chrLow1 = Int((value >> 4) & 0x0F)
                updateCHR()
            default:
                break
            }
        }
    }

    /// VRC7（mapper 85）：PRG 3×8KB 可换 + 末 8KB，CHR 8×1KB。
    /// 数据线高低半字节是反的；内置 FM 音源（OPLL）不做，只保证画面与操作。
    class MapperVRC7: MapperBase {
        private var prg = [0, 1, 2]
        private var chr = [Int](repeating: 0, count: 8)
        /// 寄存器选择线：A3（VRC7b，兔宝宝 2 那一版）或 A4（VRC7a，拉格朗日点）
        private var layoutBit = 3
        private var layoutLocked = false
        private var irq = VRCIRQ()

        override var irqPending: Bool { irq.pending }

        override func resetBanks() {
            updatePRG()
            updateCHR()
        }

        private func updatePRG() {
            setPRG8(0, prg[0])
            setPRG8(1, prg[1])
            setPRG8(2, prg[2])
            setPRG8Last(3)
        }

        private func updateCHR() {
            for slot in 0..<8 { setCHR1K(slot, chr[slot]) }
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            let swapped = ((value & 0x0F) << 4) | ((value >> 4) & 0x0F)

            if !layoutLocked {
                if (address & 0x08) != 0 {
                    layoutBit = 3
                    layoutLocked = true
                } else if (address & 0x10) != 0 {
                    layoutBit = 4
                    layoutLocked = true
                }
            }
            let high = ((address >> layoutBit) & 1) != 0

            switch address & 0xF000 {
            case 0x8000:
                if high {
                    prg[1] = Int(swapped & 0x3F)
                } else {
                    prg[0] = Int(swapped & 0x3F)
                }
                updatePRG()
            case 0x9000:
                // 高半边是音源（$9010/$9030），不接
                guard !high else { return }
                prg[2] = Int(swapped & 0x3F)
                updatePRG()
            case 0xA000, 0xB000, 0xC000, 0xD000:
                let base = (Int((address & 0xF000) >> 12) - 0x0A) * 2
                let slot = base + (high ? 1 : 0)
                guard (0..<8).contains(slot) else { return }
                chr[slot] = Int(swapped)
                updateCHR()
            case 0xE000:
                if high {
                    irq.setLatch(swapped)
                } else {
                    switch value & 0x03 {
                    case 0: mirroringMode = .horizontal
                    case 1: mirroringMode = .vertical
                    case 2: mirroringMode = .singleScreenLower
                    default: mirroringMode = .singleScreenUpper
                    }
                }
            case 0xF000:
                if high {
                    irq.acknowledge()
                } else {
                    irq.writeControl(value)
                }
            default:
                break
            }
        }

        override func cpuClock() {
            irq.clockCPU()
        }
    }

    /// Sunsoft FME-7（mapper 69）：$8000 选命令、$A000 写参数。
    class MapperFME7: MapperBase {
        private var command = 0
        private var irqLatch = 0
        private var irqCounter = 0
        private var irqEnabled = false
        private var irqBuiltUp = false

        override var irqPending: Bool { irqBuiltUp }

        override func resetBanks() {
            setPRG8(0, 0)
            setPRG8(1, 1)
            setPRG8(2, 2)
            setPRG8Last(3)
            for slot in 0..<8 { setCHR1K(slot, slot) }
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            if (address & 0xE000) == 0x8000 {
                command = Int(value & 0x0F)
                return
            }
            guard (address & 0xE000) == 0xA000 else { return }
            switch command {
            case 0...7:
                setCHR1K(command, Int(value))
            case 8:
                setPRG8(0, Int(value & 0x3F))
            case 9:
                setPRG8(1, Int(value & 0x3F))
            case 0xA:
                setPRG8(2, Int(value & 0x3F))
            case 0xB:
                switch value & 0x03 {
                case 0: mirroringMode = .vertical
                case 1: mirroringMode = .horizontal
                case 2: mirroringMode = .singleScreenLower
                default: mirroringMode = .singleScreenUpper
                }
            case 0xC:
                irqEnabled = (value & 0x80) != 0
                irqBuiltUp = false
                if value & 0x01 != 0 { irqCounter = irqLatch }
            case 0xD:
                irqLatch = (irqLatch & 0xFF00) | Int(value)
            case 0xE:
                irqLatch = (irqLatch & 0x00FF) | (Int(value) << 8)
            default:
                break
            }
        }

        override func cpuClock() {
            guard irqEnabled else { return }
            if irqCounter == 0 {
                irqCounter = irqLatch
                irqBuiltUp = true
            } else {
                irqCounter -= 1
            }
        }
    }

    /// Irem G-101（mapper 32）：2×8KB 可换 + 2×8KB 固定，CHR 8×1KB。
    class MapperIremG101: MapperBase {
        private var prg0 = 0
        private var prg1 = 0

        override func resetBanks() {
            updatePRG()
            for slot in 0..<8 { setCHR1K(slot, slot) }
        }

        private func updatePRG() {
            setPRG8(0, prg0)
            setPRG8(1, prg1)
            setPRG8(2, max(0, prg8Count - 2))
            setPRG8Last(3)
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            switch address & 0xF000 {
            case 0x8000:
                prg0 = Int(value & 0x1F)
                updatePRG()
            case 0x9000:
                let mirror = (value & 0x01) != 0
                if value & 0x02 != 0 {
                    mirroringMode = mirror ? .singleScreenUpper : .singleScreenLower
                } else {
                    mirroringMode = mirror ? .horizontal : .vertical
                }
            case 0xA000:
                prg1 = Int(value & 0x1F)
                updatePRG()
            case 0xB000:
                setCHR1K(Int(address & 0x07), Int(value))
            default:
                break
            }
        }
    }

    /// Taito TC0190 / TC0690（mapper 33 / 48）。
    class MapperTaito: MapperBase {
        private var prg0 = 0
        private var prg1 = 0
        private var chr2k0 = 0
        private var chr2k1 = 0
        private var chr1k = [0, 0, 0, 0]

        override func resetBanks() {
            updatePRG()
            updateCHR()
        }

        private func updatePRG() {
            setPRG8(0, prg0)
            setPRG8(1, prg1)
            setPRG8(2, max(0, prg8Count - 2))
            setPRG8Last(3)
        }

        private func updateCHR() {
            setCHR2K(0, chr2k0)
            setCHR2K(1, chr2k1)
            for slot in 0..<4 { setCHR1K(4 + slot, chr1k[slot]) }
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            switch address & 0xF000 {
            case 0x8000:
                switch address & 0x0003 {
                case 0: prg0 = Int(value & 0x1F); updatePRG()
                case 1: chr2k0 = Int(value & 0x3F); updateCHR()
                case 2: prg1 = Int(value & 0x1F); updatePRG()
                default: chr2k1 = Int(value & 0x3F); updateCHR()
                }
            case 0xA000:
                chr1k[Int(address & 0x03)] = Int(value & 0x3F)
                updateCHR()
            case 0xC000:
                mirroringMode = (value & 0x01) == 0 ? .vertical : .horizontal
            default:
                break
            }
        }
    }

    /// Irem H3001（mapper 65）：3×8KB 可换 + 末 8KB 固定，CHR 8×1KB，CPU 周期 IRQ。
    class MapperIremH3001: MapperBase {
        private var prg = [0, 1, 2]
        private var irqLatch = 0
        private var irqCounter = 0
        private var irqEnabled = false
        private var irqBuiltUp = false

        override var irqPending: Bool { irqBuiltUp }

        override func resetBanks() {
            updatePRG()
            for slot in 0..<8 { setCHR1K(slot, slot) }
        }

        private func updatePRG() {
            setPRG8(0, prg[0])
            setPRG8(1, prg[1])
            setPRG8(2, prg[2])
            setPRG8Last(3)
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            switch address & 0xF000 {
            case 0x8000:
                prg[0] = Int(value & 0x0F)
                updatePRG()
            case 0x9000:
                switch address & 0x0007 {
                case 1:
                    if value & 0x80 != 0 {
                        mirroringMode = (value & 0x01) != 0 ? .singleScreenUpper : .singleScreenLower
                    } else {
                        mirroringMode = (value & 0x01) != 0 ? .horizontal : .vertical
                    }
                case 3:
                    irqEnabled = (value & 0x80) != 0
                    irqBuiltUp = false
                    if value & 0x01 != 0 { irqCounter = irqLatch }
                case 4:
                    irqLatch = (irqLatch & 0xFF00) | Int(value)
                case 5:
                    irqLatch = (irqLatch & 0x00FF) | (Int(value) << 8)
                default:
                    break
                }
            case 0xA000:
                prg[1] = Int(value & 0x0F)
                updatePRG()
            case 0xB000:
                prg[2] = Int(value & 0x0F)
                updatePRG()
            case 0xC000:
                setCHR1K(Int(address & 0x07), Int(value))
            default:
                break
            }
        }

        override func cpuClock() {
            guard irqEnabled else { return }
            if irqCounter == 0 {
                irqCounter = irqLatch
                irqBuiltUp = true
            } else {
                irqCounter -= 1
            }
        }
    }

    /// Sunsoft-3（mapper 67）：CHR 4×2KB，PRG 2×16KB，带 IRQ。
    class MapperSunsoft3: MapperBase {
        private var chr2k = [0, 1, 2, 3]
        private var irqCounter = 0
        private var irqEnabled = false
        private var irqBuiltUp = false

        override var irqPending: Bool { irqBuiltUp }

        override func resetBanks() {
            setPRG16(0, 0)
            setPRG16Last(1)
            updateCHR()
        }

        private func updateCHR() {
            for slot in 0..<4 { setCHR2K(slot, chr2k[slot]) }
        }

        override func writeRegister(_ value: UInt8, to address: UInt16) {
            switch address & 0xF800 {
            case 0x8800:
                chr2k[0] = Int(value)
                updateCHR()
            case 0x9800:
                chr2k[1] = Int(value)
                updateCHR()
            case 0xA000:
                chr2k[2] = Int(value)
                updateCHR()
            case 0xB000:
                chr2k[3] = Int(value)
                updateCHR()
            case 0xC000:
                mirroringMode = (value & 0x01) == 0 ? .vertical : .horizontal
            case 0xD000:
                setPRG16(0, Int(value & 0x0F))
            case 0xE000:
                setPRG16(1, Int(value & 0x0F))
            case 0xE800:
                irqCounter = 0
                irqBuiltUp = false
            case 0xF000:
                irqEnabled = (value & 0x01) != 0
                if value & 0x01 != 0 {
                    irqCounter = 0
                    irqBuiltUp = false
                }
            case 0xF800:
                irqEnabled = (value & 0x01) != 0
            default:
                break
            }
        }

        override func cpuClock() {
            guard irqEnabled else { return }
            irqCounter += 1
            if irqCounter >= 0x4000 {
                irqCounter = 0
                irqBuiltUp = true
            }
        }
    }
}
