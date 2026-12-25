/// A read-only snapshot of the emulator's live hardware counters and interrupt state.
///
/// This is intended for frontends and diagnostic tools. Reading a snapshot does not
/// advance emulation or mutate CPU, PPU, APU, or cartridge state.
public struct NESDiagnosticsSnapshot: Sendable, Equatable {
    public let cpuProgramCounter: UInt16
    public let cpuLastOpcode: UInt8
    public let cpuCycleCount: UInt64
    public let ppuFrame: Int
    public let ppuScanline: Int
    public let ppuDot: Int
    public let mapperNumber: UInt16?
    public let mapperIRQPending: Bool
    public let apuIRQPending: Bool

    public init(
        cpuProgramCounter: UInt16,
        cpuLastOpcode: UInt8,
        cpuCycleCount: UInt64,
        ppuFrame: Int,
        ppuScanline: Int,
        ppuDot: Int,
        mapperNumber: UInt16?,
        mapperIRQPending: Bool,
        apuIRQPending: Bool
    ) {
        self.cpuProgramCounter = cpuProgramCounter
        self.cpuLastOpcode = cpuLastOpcode
        self.cpuCycleCount = cpuCycleCount
        self.ppuFrame = ppuFrame
        self.ppuScanline = ppuScanline
        self.ppuDot = ppuDot
        self.mapperNumber = mapperNumber
        self.mapperIRQPending = mapperIRQPending
        self.apuIRQPending = apuIRQPending
    }
}

extension NintendoEntertainmentSystem {
    /// Returns the current CPU/PPU/mapper/APU execution state for diagnostics.
    public func diagnosticsSnapshot() -> NESDiagnosticsSnapshot {
        NESDiagnosticsSnapshot(
            cpuProgramCounter: cpu.registers.programCounter,
            cpuLastOpcode: cpu.lastInstruction,
            cpuCycleCount: cpu.clockCycleCount,
            ppuFrame: ppu.frame,
            ppuScanline: ppu.scanline,
            ppuDot: ppu.cycle,
            mapperNumber: cartridge?.romIdentity?.mapperNumber,
            mapperIRQPending: cartridge?.mapper.irqPending ?? false,
            apuIRQPending: apu.irqAsserted
        )
    }
}
