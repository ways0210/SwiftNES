import Foundation

public typealias NES = NintendoEntertainmentSystem

public enum NESMaxRunCount: Sendable {
    case cycles(UInt64)
    case instructions(UInt64)
}

public enum NESRunResult: Sendable {
    case limitReached(NESMaxRunCount)
    case instructionOccurred(UInt8)
}

public enum NESRunOption: Sendable {
    case maxRunCount(NESMaxRunCount)
    case specificInstruction(Set<UInt8>)
}

public class NintendoEntertainmentSystem {
    public let cpu: CPU
    public let ppu: PPU
    public let apu: APU
    public let input: InputHandler
    public private(set) var cartridge: Cartridge?
    
    /// - Parameters:
    ///   - cartridge: The cartridge to boot with, if any.
    ///   - controllers: The live button state the controller ports read from.
    ///     Pass one in to keep a reference that's safe to update from other threads.
    public init(cartridge: Cartridge? = nil, controllers: Controller.Inputs = .init()) {
        self.cartridge = cartridge
        let memoryManager = CPU.MMU(cartridge: cartridge)
        
        self.cpu = CPU(memoryManager: memoryManager)
        self.ppu = PPU(cartridge: cartridge, triggerNMI: { [unowned cpu] in
            cpu.triggerNMI()
        })
        self.apu = APU()
        self.input = InputHandler(controllers: controllers)
        
        memoryManager.handleOAMDMA = { [unowned cpu] page in
            cpu.performOAMDMA(page: page)
        }
        memoryManager.readPPURegister = { [unowned ppu] register in
            ppu.read(from: register)
        }
        memoryManager.writePPURegister = { [unowned ppu] value, register in
            ppu.write(value, to: register)
        }
        memoryManager.readController = { [unowned input] player in
            input.read(from: player)
        }
        memoryManager.writeController = { [unowned input] value in
            input.write(value)
        }
        
        self.reset()
    }
    
    func run(options: NESRunOption? = nil) throws -> NESRunResult {
        guard cartridge != nil else { throw NESError.cartridge(.noCartridge) }
        
        var totalCycles: UInt64 = 0
        var totalInstructions: UInt64 = 0

        while true {
            // Execute one CPU instruction
            let cpuCycles = cpu.executeNextInstruction()
            
            totalCycles += UInt64(cpuCycles)
            totalInstructions += 1
            
            // PPU steps 3 times per CPU cycle
            for _ in 0..<cpuCycles * 3 {
                ppu.step()
            }
            
            // APU steps once per CPU cycle
            for _ in 0..<cpuCycles {
                apu.step()
            }
            
            // Early exit check. The counts carried back are the totals actually
            // reached, which can overshoot the limit by up to one instruction —
            // the loop only tests on instruction boundaries.
            switch options {
            case let .maxRunCount(.cycles(maxCycles)):
                if totalCycles >= maxCycles {
                    return .limitReached(.cycles(totalCycles))
                }
            case let .maxRunCount(.instructions(maxInstructions)):
                if totalInstructions >= maxInstructions {
                    return .limitReached(.instructions(totalInstructions))
                }
            case let .specificInstruction(instructionSet):
                if instructionSet.contains(cpu.lastInstruction) {
                    return .instructionOccurred(cpu.lastInstruction)
                }
            case .none:
                break
            }
        }
    }
    
    public func run(options: NESRunOption? = nil, frameCallback: @escaping (Result<PPU.Frame, Error>) -> Void) throws -> NESRunResult {
        ppu.setFrameCallback(frameCallback)
        return try run(options: options)
    }
    
    public enum FrameOrFinish: Sendable {
        case frame(PPU.Frame)
        case finish(NESRunResult)
    }
    
    public func reset() {
        cpu.reset()
        ppu.reset(cartridge: cartridge)
        apu.reset()
        input.reset()
        
        // Leave MMU alone bc some games apparently check RAM to determine if console was reset or just powered on.
        // Held buttons should also survive bc on real hardware, pressing reset does not affect whether a button is being held.
    }
    
    public func load(cartridge: Cartridge?) {
        self.cartridge = cartridge
        cpu.memoryManager.cartridge = cartridge
        ppu.memoryManager.cartridge = cartridge

        // The reset vector lives in the cartridge, so the CPU has to be reset
        // *after* the swap. Without this the program counter keeps whatever the
        // previous cartridge (or no cartridge at all) resolved to.
        reset()
    }
}
