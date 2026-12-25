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
    private var pendingDMCDMACycles: UInt16 = 0
    
    /// - Parameter cartridge: The cartridge to boot with, if any.
    public init(cartridge: Cartridge? = nil) {
        self.cartridge = cartridge
        let memoryManager = CPU.MMU(cartridge: cartridge)
        
        self.cpu = CPU(memoryManager: memoryManager)
        self.ppu = PPU(cartridge: cartridge, triggerNMI: { [unowned cpu] in
            cpu.triggerNMI()
        })
        self.apu = APU()
        self.input = InputHandler()
        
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
        memoryManager.readAPUStatus = { [unowned apu] openBus in
            apu.readStatus(openBus: openBus)
        }
        memoryManager.writeAPURegister = { [unowned apu] value, address in
            apu.write(value, to: address)
        }
        cpu.apuIRQPending = { [unowned apu] in
            apu.irqAsserted
        }
        apu.readMemory = { [unowned memoryManager] address in
            memoryManager.read(from: address)
        }
        apu.onDMCDMACycles = { [unowned self] cycles in
            self.pendingDMCDMACycles &+= cycles
        }
        
        self.reset()
    }

    /// Replaces the active Game Genie codes for the currently loaded cartridge.
    ///
    /// Codes are applied to CPU reads from PRG-ROM only. Passing an empty array
    /// disables all Game Genie replacements without changing ROM data.
    public func setGameGenieCodes(_ codes: [GameGenieCode]) {
        cpu.memoryManager.setGameGenieCodes(codes)
    }

    /// Applies selected catalog entries, or clears them when disabled.
    public func setGameGenieCheats(_ cheats: [GameGenieCheat], enabled: Bool = true) {
        let codes = enabled ? cheats.map(\.decodedCode) : []
        setGameGenieCodes(codes)
    }

    /// Configures the APU output sample rate in Hz.
    public func configureAudio(sampleRate: Double) {
        apu.configureAudio(sampleRate: sampleRate)
    }

    /// Sets the held buttons for both controllers ahead of the next frame.
    public func setInputs(
        playerOne: Controller.Button,
        playerTwo: Controller.Button = []
    ) {
        input.set(playerOne: playerOne, playerTwo: playerTwo)
    }

    /// Executes a single CPU instruction and advances the PPU and APU to match.
    ///
    /// - Returns: The number of CPU cycles consumed by the instruction.
    @discardableResult
    public func stepInstruction() -> UInt16 {
        let instructionCycles = cpu.executeNextInstruction()
        var totalCycles = instructionCycles

        // Mapper IRQ timers are clocked by the CPU/M2 bus.
        for _ in 0..<Int(instructionCycles) {
            cartridge?.mapper.cpuClock()
        }

        // PPU steps 3 times per CPU cycle
        for _ in 0..<Int(instructionCycles) * 3 {
            ppu.step()
        }

        // APU steps once per CPU cycle
        for _ in 0..<Int(instructionCycles) {
            apu.step()
        }

        // Drain any DMC DMA stall cycles triggered during instruction execution or APU stepping
        while pendingDMCDMACycles > 0 {
            let dmaCycles = pendingDMCDMACycles
            pendingDMCDMACycles = 0

            cpu.addDMACycles(dmaCycles)
            totalCycles &+= dmaCycles

            for _ in 0..<Int(dmaCycles) {
                cartridge?.mapper.cpuClock()
            }

            for _ in 0..<Int(dmaCycles) * 3 {
                ppu.step()
            }

            for _ in 0..<Int(dmaCycles) {
                apu.step()
            }
        }

        return totalCycles
    }

    /// Advances emulation synchronously until the PPU finishes the next frame.
    ///
    /// - Throws: `NESError.cartridge(.noCartridge)` if no cartridge is loaded.
    public func stepFrame() throws -> PPU.Frame {
        guard cartridge != nil else { throw NESError.cartridge(.noCartridge) }

        ppu.frameReady = false
        while !ppu.frameReady {
            stepInstruction()
        }
        ppu.frameReady = false
        return ppu.makeFrame()
    }

    /// Advances emulation until either the PPU completes a frame or `options`
    /// triggers an early exit.
    ///
    /// Pass the same `totalCycles` and `totalInstructions` counters across
    /// successive frames to enforce a run limit across an entire session.
    ///
    /// - Throws: `NESError.cartridge(.noCartridge)` if no cartridge is loaded.
    public func stepFrame(
        options: NESRunOption?,
        totalCycles: inout UInt64,
        totalInstructions: inout UInt64
    ) throws -> FrameOrFinish {
        guard cartridge != nil else { throw NESError.cartridge(.noCartridge) }

        ppu.frameReady = false
        while true {
            let cpuCycles = stepInstruction()
            totalCycles += UInt64(cpuCycles)
            totalInstructions += 1

            if let result = checkRunLimit(
                options: options,
                totalCycles: totalCycles,
                totalInstructions: totalInstructions
            ) {
                ppu.frameReady = false
                return .finish(result)
            }

            if ppu.frameReady {
                ppu.frameReady = false
                return .frame(ppu.makeFrame())
            }
        }
    }
    
    func run(options: NESRunOption? = nil) throws -> NESRunResult {
        guard cartridge != nil else { throw NESError.cartridge(.noCartridge) }
        
        var totalCycles: UInt64 = 0
        var totalInstructions: UInt64 = 0

        while true {
            let cpuCycles = stepInstruction()
            totalCycles += UInt64(cpuCycles)
            totalInstructions += 1

            if let result = checkRunLimit(
                options: options,
                totalCycles: totalCycles,
                totalInstructions: totalInstructions
            ) {
                return result
            }
        }
    }
    
    public func run(options: NESRunOption? = nil, frameCallback: @escaping (Result<PPU.Frame, Error>) -> Void) throws -> NESRunResult {
        ppu.setFrameCallback(frameCallback)
        return try run(options: options)
    }

    private func checkRunLimit(
        options: NESRunOption?,
        totalCycles: UInt64,
        totalInstructions: UInt64
    ) -> NESRunResult? {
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
        return nil
    }
    
    public enum FrameOrFinish: Sendable {
        case frame(PPU.Frame)
        case finish(NESRunResult)
    }
    
    public func reset() {
        pendingDMCDMACycles = 0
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
