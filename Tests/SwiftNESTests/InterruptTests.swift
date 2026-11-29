import Testing
@testable import SwiftNES

@Suite("CPU Interrupt Tests")
class InterruptTests: TestBase {
    
    // MARK: - Convenience
    
    func setupCPUState(pc: UInt16 = 0x8000) -> CPUTestContext {
        let nes = createTestNES(withPcAtAddress: pc)
        
        // Initialize test vectors
        nes.cpu.memoryManager.write(0xFA, to: 0xFFFA) // NMI low
        nes.cpu.memoryManager.write(0x10, to: 0xFFFB) // NMI high
        nes.cpu.memoryManager.write(0xFC, to: 0xFFFC) // Reset low
        nes.cpu.memoryManager.write(0x10, to: 0xFFFD) // Reset high
        nes.cpu.memoryManager.write(0xFE, to: 0xFFFE) // IRQ low
        nes.cpu.memoryManager.write(0x10, to: 0xFFFF) // IRQ high
        
        return CPUTestContext(
            nes: nes,
            initialPC: pc,
            expected: ExpectedState(cycles: 0, pcIncrement: 0)
        )
    }
    
    // MARK: - IRQ Tests
    
    @Test("Basic IRQ handling")
    func testBasicIRQ() {
        let context = setupCPUState()
        
        // Set up initial state
        context.mmu.write(0xAD, to: 0x8000) // LDA absolute
        context.mmu.write(0x00, to: 0x8001)
        context.mmu.write(0x20, to: 0x8002)
        
        let initialSP = context.cpu.registers.stackPointer
        
        context.cpu.triggerIRQ()
        context.cpu.executeNextInstruction()
        
        #expect(context.cpu.registers.programCounter == 0x10FE, "IRQ should jump to interrupt vector")
        
        let pulledStatus = context.checkStack()
        let pulledPCLow = context.checkStack(back: 1)
        let pulledPCHigh = context.checkStack(back: 2)
        
        let pulledPC = UInt16(pulledPCHigh) << 8 | UInt16(pulledPCLow)
        
        #expect(pulledPC == 0x8003, "PC should be pushed with next instruction address")
        #expect(pulledStatus & Status.break.rawValue == 0, "Break flag should be clear in pushed status")
        
        #expect(context.cpu.registers.stackPointer == initialSP - 3, "Stack pointer should be decremented by 3")
        #expect(context.cpu.registers.status.contains(.interrupt), "Interrupt flag should be set")
        #expect(context.elapsedCycles == 4 + 7, "IRQ should add 7 cycles after instruction")
    }
    
    @Test("IRQ with interrupt disable flag")
    func testIRQDisabled() {
        let context = setupCPUState()
       
       // Set up initial state
       context.mmu.write(0xAD, to: 0x8000) // LDA absolute
       context.mmu.write(0x00, to: 0x8001)
       context.mmu.write(0x20, to: 0x8002)
       
       let initialSP = context.cpu.registers.stackPointer
       let initialPC = context.cpu.registers.programCounter
       
       context.cpu.registers.status.setFlag(.interrupt, to: true)
       context.cpu.triggerIRQ()
       context.cpu.executeNextInstruction()
       
       #expect(context.cpu.registers.stackPointer == initialSP, "Stack pointer should not change when IRQ is disabled")
       #expect(context.cpu.registers.programCounter == initialPC + 3, "PC should advance normally when IRQ is disabled")
       #expect(context.cpu.registers.status.contains(.interrupt), "Interrupt flag should remain set")
       #expect(context.elapsedCycles == 4, "Only instruction cycles should be counted")
    }
    
    @Test("IRQ timing")
    func testIRQTiming() {
        var context = setupCPUState()
        
        context.mmu.write(0xAD, to: 0x8000) // LDA absolute (4 cycles)
        context.mmu.write(0x00, to: 0x8001)
        context.mmu.write(0x20, to: 0x8002)
        
        context.cpu.triggerIRQ()
        let cycles = context.cpu.executeNextInstruction()
        
        #expect(cycles == 4 + 7, "IRQ should add 7 cycles after instruction completion")
        #expect(context.cpu.registers.programCounter == 0x10FE, "IRQ vector should be loaded after instruction completes")
        
        // Test with different instruction lengths
        context = setupCPUState()
        context.mmu.write(0x0A, to: 0x8000) // ASL A (2 cycles)
        context.cpu.triggerIRQ()
        let shortCycles = context.cpu.executeNextInstruction()
        #expect(shortCycles == 2 + 7, "IRQ should add 7 cycles after short instruction")
        
        context = setupCPUState()
        context.mmu.write(0x6C, to: 0x8000) // JMP indirect (5 cycles)
        context.mmu.write(0x00, to: 0x8001)
        context.mmu.write(0x20, to: 0x8002)
        context.cpu.triggerIRQ()
        let longCycles = context.cpu.executeNextInstruction()
        #expect(longCycles == 5 + 7, "IRQ should add 7 cycles after long instruction")
    }

    // MARK: - NMI Tests
    
    @Test("Basic NMI handling")
    func testBasicNMI() {
        let context = setupCPUState()
        
        // Set up initial state
        context.mmu.write(0xAD, to: 0x8000) // LDA absolute
        context.mmu.write(0x00, to: 0x8001)
        context.mmu.write(0x20, to: 0x8002)
        
        let initialSP = context.cpu.registers.stackPointer
        
        context.cpu.triggerNMI()
        context.cpu.executeNextInstruction()
        
        #expect(context.cpu.registers.programCounter == 0x10FA, "NMI should jump to interrupt vector")
        
        let pulledStatus = context.checkStack()
        let pulledPCLow = context.checkStack(back: 1)
        let pulledPCHigh = context.checkStack(back: 2)
        
        let pulledPC = UInt16(pulledPCHigh) << 8 | UInt16(pulledPCLow)
        
        #expect(pulledPC == 0x8003, "PC should be pushed with next instruction address")
        #expect(pulledStatus & Status.break.rawValue == 0, "Break flag should be clear in pushed status")
        
        #expect(context.cpu.registers.stackPointer == initialSP - 3, "Stack pointer should be decremented by 3")
        #expect(context.cpu.registers.status.contains(.interrupt), "Interrupt flag should be set")
        #expect(context.elapsedCycles == 4 + 7, "NMI should add 7 cycles after instruction")
    }
    
    @Test("NMI occurs regardless of interrupt flag")
    func testNMINotMaskable() {
        let context = setupCPUState()
       
       // Set up initial state
       context.mmu.write(0xAD, to: 0x8000) // LDA absolute
       context.mmu.write(0x00, to: 0x8001)
       context.mmu.write(0x20, to: 0x8002)
       
       context.cpu.registers.status.setFlag(.interrupt, to: true)
       
       let initialSP = context.cpu.registers.stackPointer
       
       context.cpu.triggerNMI()
       context.cpu.executeNextInstruction()
       
       #expect(context.cpu.registers.programCounter == 0x10FA, "NMI should jump to interrupt vector even with interrupt flag set")
       #expect(context.cpu.registers.stackPointer == initialSP - 3, "Stack operations should occur despite interrupt flag")
       
       let pushedPC = UInt16(context.checkStack(back: 2)) << 8 | UInt16(context.checkStack(back: 1))
       #expect(pushedPC == 0x8003, "PC should be pushed despite interrupt flag")
       
       #expect(context.cpu.registers.status.contains(.interrupt), "Interrupt flag should remain set")
       #expect(context.elapsedCycles == 4 + 7, "NMI cycles should be added despite interrupt flag")
    }
    
    @Test("NMI priority over IRQ")
    func testNMIPriority() {
        let context = setupCPUState()
        
        // Set up initial state
        context.mmu.write(0xAD, to: 0x8000) // LDA absolute
        context.mmu.write(0x00, to: 0x8001)
        context.mmu.write(0x20, to: 0x8002)
        
        let initialSP = context.cpu.registers.stackPointer
        
        context.cpu.triggerIRQ()
        context.cpu.triggerNMI()
        context.cpu.executeNextInstruction()
        
        #expect(context.cpu.registers.programCounter == 0x10FA, "NMI vector should be used instead of IRQ vector")
        
        let pushedPC = UInt16(context.checkStack(back: 2)) << 8 | UInt16(context.checkStack(back: 1))
        
        #expect(pushedPC == 0x8003, "PC should be pushed by NMI")
        #expect(context.cpu.registers.stackPointer == initialSP - 3, "Stack pointer should reflect single interrupt handling")
        
        context.cpu.executeNextInstruction()
        #expect(context.cpu.registers.programCounter == 0x10FE, "IRQ should be handled on next instruction")
    }

    // MARK: - Reset Tests
    
    @Test("Reset handling")
    func testReset() {
        let context = setupCPUState()
        
        context.cpu.registers.accumulator = 0xFF
        context.cpu.registers.indexX = 0xFF
        context.cpu.registers.indexY = 0xFF
        context.cpu.registers.stackPointer = 0xFF
        context.cpu.registers.status = Status(rawValue: 0xFF)
        
        context.cpu.push(0x42)
        context.cpu.push(0x43)
        
        let stackPointerBeforeReset = context.cpu.registers.stackPointer
        context.cpu.registers.status.setFlag(.interrupt, to: false)
        
        context.cpu.reset()
        
        #expect(context.cpu.registers.programCounter == 0x10FC,
               "Reset should load PC from reset vector")
        #expect(context.cpu.registers.stackPointer == stackPointerBeforeReset &- 3, "Stack pointer should be decremented by 3")
        #expect(context.cpu.registers.status.contains(.interrupt), "Interrupt flag should be set")
        
        let originalStackValue = context.mmu.read(from: 0x01FF)
        #expect(originalStackValue == 0x42, "Stack contents should not be affected")
        
        #expect(context.cpu.clockCycleCount == 7, "Reset should take 7 cycles")
    }
    
    @Test("Reset takes priority")
    func testResetPriority() {
        let context = setupCPUState()
        
        // Set up initial state
        context.mmu.write(0xEA, to: 0x10FC) // NOP implied
        
        context.cpu.registers.accumulator = 0xFF
        context.cpu.registers.indexX = 0xFF
        context.cpu.registers.indexY = 0xFF
        context.cpu.registers.stackPointer = 0xFF
        context.cpu.registers.status = Status(rawValue: 0xFF)
        
        context.cpu.triggerIRQ()
        context.cpu.triggerNMI()
        
        context.cpu.reset()
        
        #expect(context.cpu.registers.programCounter == 0x10FC, "Reset should load PC from reset vector, not IRQ or NMI vectors")
        #expect(context.cpu.registers.stackPointer == 0xFC, "Reset should decrement SP to 0xFC without pushing to stack")
        #expect(context.cpu.registers.status.contains(.interrupt), "Interrupt flag should be set")
        
        context.cpu.executeNextInstruction()
        #expect(context.cpu.registers.programCounter != 0x10FA && context.cpu.registers.programCounter != 0x10FE, "IRQ and NMI should be cleared by reset")
    }

    // MARK: - Stack Operation Tests
    
    @Test("Interrupt stack operations")
    func testInterruptStack() {
        let context = setupCPUState()
       
       // Set up initial state with some data already on stack
       context.cpu.push(0x42)
       context.cpu.push(0x43)
       let initialSP = context.cpu.registers.stackPointer
       
       context.mmu.write(0xAD, to: 0x8000) // LDA absolute
       context.mmu.write(0x00, to: 0x8001)
       context.mmu.write(0x20, to: 0x8002)
       
       context.cpu.triggerIRQ()
       context.cpu.executeNextInstruction()
       
       // Verify IRQ stack operations
       let irqStatus = context.checkStack()
       let irqPCLow = context.checkStack(back: 1)
       let irqPCHigh = context.checkStack(back: 2)
       
       #expect(irqStatus & Status.break.rawValue == 0, "IRQ should push status with break clear")
       #expect(UInt16(irqPCHigh) << 8 | UInt16(irqPCLow) == 0x8003,
              "IRQ should push next instruction address")
       #expect(context.cpu.registers.stackPointer == initialSP - 3,
              "IRQ should push 3 bytes to stack")
       
       // Reset test state
       let nmiContext = setupCPUState()
       nmiContext.cpu.push(0x42)
       nmiContext.cpu.push(0x43)
       let nmiInitialSP = nmiContext.cpu.registers.stackPointer
       
       nmiContext.mmu.write(0xAD, to: 0x8000) // LDA absolute
       nmiContext.mmu.write(0x00, to: 0x8001)
       nmiContext.mmu.write(0x20, to: 0x8002)
       
       nmiContext.cpu.triggerNMI()
       nmiContext.cpu.executeNextInstruction()
       
       // Verify NMI stack operations
       let nmiStatus = nmiContext.checkStack()
       let nmiPCLow = nmiContext.checkStack(back: 1)
       let nmiPCHigh = nmiContext.checkStack(back: 2)
       
       #expect(nmiStatus & Status.break.rawValue == 0, "NMI should push status with break clear")
       #expect(UInt16(nmiPCHigh) << 8 | UInt16(nmiPCLow) == 0x8003,
              "NMI should push next instruction address")
       #expect(nmiContext.cpu.registers.stackPointer == nmiInitialSP - 3,
              "NMI should push 3 bytes to stack")
       
       // Verify existing stack data is preserved
       #expect(nmiContext.mmu.read(from: 0x0100 + UInt16(nmiInitialSP + 1)) == 0x43,
              "Existing stack data should be preserved")
       #expect(nmiContext.mmu.read(from: 0x0100 + UInt16(nmiInitialSP + 2)) == 0x42,
              "Existing stack data should be preserved")
    }
    
    @Test("RTI instruction")
    func testRTI() {
       let context = setupCPUState()
       
       let originalStatus = Status([.carry, .zero, .overflow])
       let returnPC: UInt16 = 0x1234
       
       context.cpu.push(UInt8((returnPC >> 8) & 0xFF)) // PC high
       context.cpu.push(UInt8(returnPC & 0xFF)) // PC low
       context.cpu.push(originalStatus.rawValue) // Status
       
       context.mmu.write(0x40, to: 0x8000) // RTI opcode
       let initialSP = context.cpu.registers.stackPointer
       
       context.cpu.executeNextInstruction()
       
       #expect(context.cpu.registers.programCounter == returnPC, "PC should be restored to value from stack")
       #expect(context.cpu.registers.status == originalStatus, "Status register should be restored from stack")
       #expect(context.cpu.registers.stackPointer == initialSP + 3, "Stack pointer should reflect 3 pulls")
       #expect(context.elapsedCycles == 6, "RTI should take 6 cycles")
    }

    // MARK: - Level-Triggered APU IRQ & Plumbing Tests

    @Test("Level-triggered APU IRQ is held while I=1 and fires immediately after CLI")
    func testAPUIRQHeldWhileDisabledFiresAfterCLI() {
        let context = setupCPUState()

        context.mmu.write(0xEA, to: 0x8000) // NOP (2 cycles)
        context.mmu.write(0x58, to: 0x8001) // CLI (2 cycles)
        context.mmu.write(0xEA, to: 0x8002) // NOP (2 cycles)

        context.cpu.registers.status.setFlag(.interrupt, to: true)
        context.nes.apu.irqAsserted = true

        // While I=1, NOP runs normally without servicing IRQ
        let nopCycles = context.cpu.executeNextInstruction()
        #expect(nopCycles == 2)
        #expect(context.cpu.registers.programCounter == 0x8001)
        #expect(context.cpu.registers.status.contains(.interrupt))
        #expect(context.nes.apu.irqAsserted)

        // CLI clears I; level-triggered APU IRQ must fire immediately
        let cliCycles = context.cpu.executeNextInstruction()
        #expect(cliCycles == 2 + 7)
        #expect(context.cpu.registers.programCounter == 0x10FE)
        #expect(context.cpu.registers.status.contains(.interrupt))
        #expect(context.nes.apu.irqAsserted, "CPU must not clear level-triggered APU IRQ line")

        let pushedStatus = context.checkStack()
        let pushedPC = UInt16(context.checkStack(back: 2)) << 8 | UInt16(context.checkStack(back: 1))
        #expect(pushedPC == 0x8002)
        #expect(pushedStatus & Status.interrupt.rawValue == 0)
        #expect(pushedStatus & Status.break.rawValue == 0)
    }

    @Test("Level-triggered APU IRQ re-fires after RTI until cleared")
    func testAPUIRQRefiresAfterRTIUntilCleared() {
        let context = setupCPUState()

        // Point IRQ vector to $9000 so handler has room in cartridge space
        context.mmu.write(0x00, to: 0xFFFE)
        context.mmu.write(0x90, to: 0xFFFF)

        // Main program at $8000
        context.mmu.write(0xEA, to: 0x8000) // NOP
        context.mmu.write(0xEA, to: 0x8001) // NOP

        // IRQ handler at $9000: INC $10; RTI
        context.mmu.write(0xE6, to: 0x9000) // INC $10
        context.mmu.write(0x10, to: 0x9001)
        context.mmu.write(0x40, to: 0x9002) // RTI

        context.nes.apu.irqAsserted = true

        // First entry into IRQ after NOP at $8000
        let firstCycles = context.cpu.executeNextInstruction()
        #expect(firstCycles == 2 + 7)
        #expect(context.cpu.registers.programCounter == 0x9000)

        // Execute INC $10
        context.cpu.executeNextInstruction()
        #expect(context.mmu.read(from: 0x0010) == 1)
        #expect(context.cpu.registers.programCounter == 0x9002)

        // Execute RTI while apu.irqAsserted is STILL true -> must immediately re-enter IRQ
        let refireCycles = context.cpu.executeNextInstruction()
        #expect(refireCycles == 6 + 7)
        #expect(context.cpu.registers.programCounter == 0x9000)
        #expect(context.cpu.registers.status.contains(.interrupt))

        // Execute INC $10 again
        context.cpu.executeNextInstruction()
        #expect(context.mmu.read(from: 0x0010) == 2)

        // Acknowledge / clear the APU IRQ line before RTI
        context.nes.apu.irqAsserted = false

        // RTI now returns cleanly to $8001 without re-firing IRQ
        let cleanRTICycles = context.cpu.executeNextInstruction()
        #expect(cleanRTICycles == 6)
        #expect(context.cpu.registers.programCounter == 0x8001)
        #expect(!context.cpu.registers.status.contains(.interrupt))

        // Next instruction executes normally
        let nextCycles = context.cpu.executeNextInstruction()
        #expect(nextCycles == 2)
        #expect(context.cpu.registers.programCounter == 0x8002)
        #expect(context.mmu.read(from: 0x0010) == 2)
    }

    @Test("NMI takes priority over asserted APU IRQ, and APU IRQ fires after NMI RTI")
    func testNMITakesPriorityOverAPUIRQ() {
        let context = setupCPUState()

        // NMI vector -> $9100, IRQ vector -> $9000
        context.mmu.write(0x00, to: 0xFFFA)
        context.mmu.write(0x91, to: 0xFFFB)
        context.mmu.write(0x00, to: 0xFFFE)
        context.mmu.write(0x90, to: 0xFFFF)

        // Main program at $8000
        context.mmu.write(0xEA, to: 0x8000) // NOP
        context.mmu.write(0xEA, to: 0x8001) // NOP

        // NMI handler at $9100: INC $20; RTI
        context.mmu.write(0xE6, to: 0x9100)
        context.mmu.write(0x20, to: 0x9101)
        context.mmu.write(0x40, to: 0x9102)

        // IRQ handler at $9000: INC $21; RTI
        context.mmu.write(0xE6, to: 0x9000)
        context.mmu.write(0x21, to: 0x9001)
        context.mmu.write(0x40, to: 0x9002)

        // Assert both NMI and level-triggered APU IRQ simultaneously
        context.nes.apu.irqAsserted = true
        context.cpu.triggerNMI()

        // NOP at $8000 -> NMI must win
        let nmiEntryCycles = context.cpu.executeNextInstruction()
        #expect(nmiEntryCycles == 2 + 7)
        #expect(context.cpu.registers.programCounter == 0x9100)
        #expect(context.cpu.registers.status.contains(.interrupt))
        #expect(context.nes.apu.irqAsserted)

        // Inside NMI handler, INC $20 runs while I=1 keeps APU IRQ masked
        context.cpu.executeNextInstruction()
        #expect(context.mmu.read(from: 0x0020) == 1)
        #expect(context.mmu.read(from: 0x0021) == 0)
        #expect(context.cpu.registers.programCounter == 0x9102)

        // NMI RTI restores I=0 -> asserted APU IRQ must fire immediately
        let nmiRTICycles = context.cpu.executeNextInstruction()
        #expect(nmiRTICycles == 6 + 7)
        #expect(context.cpu.registers.programCounter == 0x9000)
        #expect(context.cpu.registers.status.contains(.interrupt))

        // Inside IRQ handler, INC $21 runs
        context.cpu.executeNextInstruction()
        #expect(context.mmu.read(from: 0x0021) == 1)

        // Clear APU IRQ and return cleanly to $8001
        context.nes.apu.irqAsserted = false
        let irqRTICycles = context.cpu.executeNextInstruction()
        #expect(irqRTICycles == 6)
        #expect(context.cpu.registers.programCounter == 0x8001)
        #expect(!context.cpu.registers.status.contains(.interrupt))
    }

    @Test("MMU routes APU registers, preserves $4014/$4016, and returns $40 open bus on write-only APU reads")
    func testMMUAPURegisterRouting() {
        var statusOpenBusSeen: UInt8?
        var apuWrites: [(UInt16, UInt8)] = []
        var oamDMAPage: UInt8?
        var controllerWrite: UInt8?

        let mmu = NES.CPU.MMU(
            handleOAMDMA: { oamDMAPage = $0 },
            writeController: { controllerWrite = $0 },
            readAPUStatus: { openBus in
                statusOpenBusSeen = openBus
                return 0xC5
            },
            writeAPURegister: { value, address in
                apuWrites.append((address, value))
            }
        )

        // Write-only APU registers and $4014 return $40 open bus
        for address: UInt16 in 0x4000...0x4014 {
            #expect(mmu.read(from: address) == 0x40)
        }

        // $4015 delegates to readAPUStatus with $40 open bus
        #expect(mmu.read(from: 0x4015) == 0xC5)
        #expect(statusOpenBusSeen == 0x40)

        // Writes to $4000-$4013, $4015, $4017 route to writeAPURegister
        mmu.write(0x11, to: 0x4000)
        mmu.write(0x22, to: 0x4013)
        mmu.write(0x33, to: 0x4014) // OAM DMA
        mmu.write(0x44, to: 0x4015)
        mmu.write(0x55, to: 0x4016) // Controller strobe
        mmu.write(0x66, to: 0x4017) // Frame counter

        #expect(oamDMAPage == 0x33)
        #expect(controllerWrite == 0x55)
        #expect(apuWrites.count == 4)
        #expect(apuWrites[0].0 == 0x4000 && apuWrites[0].1 == 0x11)
        #expect(apuWrites[1].0 == 0x4013 && apuWrites[1].1 == 0x22)
        #expect(apuWrites[2].0 == 0x4015 && apuWrites[2].1 == 0x44)
        #expect(apuWrites[3].0 == 0x4017 && apuWrites[3].1 == 0x66)

        // NES wires apu.readMemory and configureAudio(sampleRate:)
        let nes = createTestNES()
        nes.cpu.memoryManager.write(0xA7, to: 0xC123)
        #expect(nes.apu.readMemory?(0xC123) == 0xA7)

        nes.configureAudio(sampleRate: 48_000)
        #expect(nes.apu.sampleRate == 48_000)
    }

    @Test("NES stepInstruction accounts for DMC DMA stall cycles across CPU and PPU")
    func testDMCDMACycleAccounting() {
        let context = setupCPUState()
        context.mmu.write(0xEA, to: 0x8000) // NOP (2 cycles)

        let initialCPUCycles = context.cpu.clockCycleCount
        let initialPPUCycle = context.nes.ppu.cycle
        let initialPPUScanline = context.nes.ppu.scanline

        // Queue 4 DMC DMA stall cycles as if triggered by a DMC fetch
        context.nes.apu.onDMCDMACycles?(4)

        let totalCycles = context.nes.stepInstruction()

        // 2 instruction cycles + 4 DMC DMA cycles = 6 total CPU cycles, 18 PPU dots
        #expect(totalCycles == 6)
        #expect(context.cpu.clockCycleCount == initialCPUCycles + 6)
        #expect(context.nes.ppu.scanline == initialPPUScanline)
        #expect(context.nes.ppu.cycle == initialPPUCycle + 18)

        // Pending DMC cycles must not leak across reset
        context.nes.apu.onDMCDMACycles?(4)
        context.nes.reset()
        context.nes.cpu.registers.programCounter = 0x8000
        let postResetCycles = context.nes.stepInstruction()
        #expect(postResetCycles == 2)
    }
}
