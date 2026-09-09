@testable import SwiftNES

typealias Status = NES.CPU.Registers.Status

extension NES.Cartridge {
    class MapperTest: Mapper {
        var mirroringMode: SwiftNES.NametableMirroring
        let hasCHRRAM = false
        
        func read(from address: UInt16) -> UInt8 {
            guard address >= prgStart && address <= prgEnd else {
                fatalError("Address out of bounds")
            }
            
            return prgROM[Int(address - prgStart)]
        }
        
        func write(_ value: UInt8, to address: UInt16) {
            guard address >= prgStart && address <= prgEnd else {
                fatalError("Address out of bounds")
            }
            
            prgROM[Int(address - prgStart)] = value
        }
        
        var prgROM: [UInt8]
        var chrROM: [UInt8]
        
        var prgStart: UInt16 = 0x0000
        var prgEnd: UInt16
        
        init(prgRomSize: UInt16 = 0xFFFF, mirroringMode: SwiftNES.NametableMirroring = .horizontal) {
            self.prgEnd = prgStart + prgRomSize
            self.prgROM = Array(repeating: 0, count: Int(prgRomSize) + 1)
            self.chrROM = []
            self.mirroringMode = mirroringMode
        }
    }
}

extension NES.CPU {
    convenience init(memoryManager: NES.CPU.MMU, registers: Registers, clockCycleCount: UInt64) {
        self.init(memoryManager: memoryManager)
        self.registers = registers
        self.clockCycleCount = clockCycleCount
    }
}

extension NES.CPU.MMU {
    convenience init(usingTestMapper: Bool) {
        self.init(cartridge: .init(mapper: NES.Cartridge.MapperTest()))
    }
}

class TestBase {
    /// Creates a fresh NES for each test
    func createTestNES(withPcAtAddress: UInt16 = 0x8000) -> NES {
        let nes = NES(cartridge: NES.Cartridge(mapper: NES.Cartridge.MapperTest()))
        nes.cpu.registers.status = .empty
        nes.cpu.registers.programCounter = withPcAtAddress
        
        return nes
    }
}

/// Test context holding CPU state for a single test
struct CPUTestContext {
    let nes: NES
    let initialPC: UInt16
    var expected: ExpectedState

    /// `clockCycleCount` when this context was built.
    ///
    /// `NES.CPU.reset()` seeds the counter with the 7 cycles a real reset takes,
    /// so the absolute counter is always 7 higher than the cost of the instruction a
    /// test just ran. Assertions compare `elapsedCycles` against that baseline
    /// instead.
    let initialCycles: UInt64

    init(nes: NES, initialPC: UInt16, expected: ExpectedState) {
        self.nes = nes
        self.initialPC = initialPC
        self.expected = expected
        self.initialCycles = nes.cpu.clockCycleCount
    }

    /// Cycles consumed since the context was created.
    var elapsedCycles: UInt64 { cpu.clockCycleCount &- initialCycles }

    var cpu: NES.CPU { nes.cpu }
    var mmu: NES.CPU.MMU { cpu.memoryManager }
    
    /// Uses the cpu's current stack pointer to check the current stack item offset by 1 + `back`
    /// - Parameter back: The offset to apply to the current stack pointer. Defaults to 0
    /// If the stack is [0, 5, 6, 7], where index 0 is the location of the stack pointer:
    /// - back=0 results in 5
    /// - back=1 results in 6
    /// - back=2 results in 7
    func checkStack(back: UInt16 = 0) -> UInt8 {
        mmu.read(from: 0x0100 + UInt16(cpu.registers.stackPointer) + back + 1)
    }
}
