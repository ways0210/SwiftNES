import Foundation

extension NES.Cartridge {
    /// Konami VRC4 / VRC6 / VRC7 共用的 IRQ 模块。
    /// 特点：按 CPU 周期计数，用 341/3 的预分频器模拟扫描线。
    struct VRCIRQ {
        var latch: UInt8 = 0
        var counter: UInt8 = 0
        var enabled = false
        var enableAfterAck = false
        var cycleMode = false
        var pending = false
        var prescaler = 341

        mutating func setLatch(_ value: UInt8) {
            latch = value
        }

        mutating func setLatchLow(_ value: UInt8) {
            latch = (latch & 0xF0) | (value & 0x0F)
        }

        mutating func setLatchHigh(_ value: UInt8) {
            latch = (latch & 0x0F) | ((value & 0x0F) << 4)
        }

        mutating func reset() {
            latch = 0
            counter = 0
            enabled = false
            enableAfterAck = false
            cycleMode = false
            pending = false
            prescaler = 341
        }

        mutating func writeControl(_ value: UInt8) {
            enableAfterAck = (value & 0x01) != 0
            cycleMode = (value & 0x04) != 0
            enabled = (value & 0x02) != 0
            if enabled { counter = latch }
            pending = false
            prescaler = 341
        }

        mutating func acknowledge() {
            pending = false
            enabled = enableAfterAck
        }

        mutating func clockCPU() {
            guard enabled else { return }
            if cycleMode {
                tick()
                return
            }
            prescaler -= 3
            if prescaler <= 0 {
                prescaler += 341
                tick()
            }
        }

        private mutating func tick() {
            if counter == 0xFF {
                counter = latch
                pending = true
            } else {
                counter &+= 1
            }
        }
    }
}
