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
    /// 当前 CPU 寄存器（排查“卡死在哪”时很有用）。
    public let cpuA: UInt8
    public let cpuX: UInt8
    public let cpuY: UInt8
    public let cpuSP: UInt8
    public let cpuStatus: UInt8
    /// CPU 是否被 JAM/KIL/STP 指令锁死（真实硬件上就是死机）。
    public let cpuJammed: Bool
    /// 运行时遇到未实现/非法指令的次数。
    public let illegalOpcodeCount: Int

    public init(
        cpuProgramCounter: UInt16,
        cpuLastOpcode: UInt8,
        cpuCycleCount: UInt64,
        ppuFrame: Int,
        ppuScanline: Int,
        ppuDot: Int,
        mapperNumber: UInt16?,
        mapperIRQPending: Bool,
        apuIRQPending: Bool,
        cpuA: UInt8 = 0,
        cpuX: UInt8 = 0,
        cpuY: UInt8 = 0,
        cpuSP: UInt8 = 0,
        cpuStatus: UInt8 = 0,
        cpuJammed: Bool = false,
        illegalOpcodeCount: Int = 0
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
        self.cpuA = cpuA
        self.cpuX = cpuX
        self.cpuY = cpuY
        self.cpuSP = cpuSP
        self.cpuStatus = cpuStatus
        self.cpuJammed = cpuJammed
        self.illegalOpcodeCount = illegalOpcodeCount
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
            apuIRQPending: apu.irqAsserted,
            cpuA: cpu.registers.accumulator,
            cpuX: cpu.registers.indexX,
            cpuY: cpu.registers.indexY,
            cpuSP: cpu.registers.stackPointer,
            cpuStatus: cpu.registers.status.rawValue,
            cpuJammed: cpu.isJammed,
            illegalOpcodeCount: cpu.illegalOpcodeCount
        )
    }
}
