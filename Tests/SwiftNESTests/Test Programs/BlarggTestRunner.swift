@testable import SwiftNES

/// Result reported by a test ROM conforming to blargg's `$6000` status protocol.
struct BlarggTestResult: Sendable, Equatable {
    let status: UInt8
    let message: String
    let cyclesExecuted: UInt64
    let resetCount: Int

    var passed: Bool { status == 0 }
}

/// Failure modes for executing a blargg `$6000` status-protocol test ROM.
enum BlarggTestError: Error, Sendable, Equatable {
    case timedOut
    case signatureNeverAppeared
}

/// Runs NES test ROMs that report status via blargg's `$6000` memory-mapped protocol.
///
/// Protocol layout in cartridge PRG-RAM (`$6000-$7FFF`):
/// - `$6000`: Status byte
///   - `0x80`: Test still running
///   - `0x81`: Test requests a soft console reset after >= 100ms (~180,000 CPU cycles)
///   - `0x00`: Passed
///   - `0x01...0x7F`: Failed with error code
/// - `$6001-$6003`: Signature bytes `0xDE`, `0xB0`, `0x61`
/// - `$6004+`: Null-terminated ASCII status message
enum BlarggTestRunner {
    private enum ProtocolAddress {
        static let status: UInt16 = 0x6000
        static let signature0: UInt16 = 0x6001
        static let signature1: UInt16 = 0x6002
        static let signature2: UInt16 = 0x6003
        static let messageStart: UInt16 = 0x6004
    }

    private enum ProtocolValue {
        static let signatureByte0: UInt8 = 0xDE
        static let signatureByte1: UInt8 = 0xB0
        static let signatureByte2: UInt8 = 0x61
        static let statusRunning: UInt8 = 0x80
        static let statusNeedsReset: UInt8 = 0x81
    }

    private static let pollIntervalInstructions = 1024
    private static let resetDelayCycles: UInt64 = 180_000
    private static let maxMessageLength = 1024

    static func run(
        cartridge: NES.Cartridge,
        maxCycles: UInt64 = 60_000_000
    ) throws -> BlarggTestResult {
        let nes = NES(cartridge: cartridge)
        var totalCycles: UInt64 = 0
        var resetCount = 0
        var sawSignature = false
        var instructionsSincePoll = 0

        while totalCycles < maxCycles {
            totalCycles &+= UInt64(nes.stepInstruction())
            instructionsSincePoll += 1

            guard instructionsSincePoll >= pollIntervalInstructions else { continue }
            instructionsSincePoll = 0

            guard hasValidSignature(nes) else { continue }
            sawSignature = true

            let status = nes.cpu.memoryManager.read(from: ProtocolAddress.status)
            switch status {
            case 0x00...0x7F:
                return BlarggTestResult(
                    status: status,
                    message: readStatusMessage(nes),
                    cyclesExecuted: totalCycles,
                    resetCount: resetCount
                )
            case ProtocolValue.statusNeedsReset:
                // Hold emulation running for ~100ms (~180,000 NTSC CPU cycles)
                // before asserting soft reset, as required by blargg's reset tests.
                var waitCycles: UInt64 = 0
                while waitCycles < resetDelayCycles && totalCycles < maxCycles {
                    let stepCycles = UInt64(nes.stepInstruction())
                    totalCycles &+= stepCycles
                    waitCycles &+= stepCycles
                }
                if totalCycles >= maxCycles {
                    throw BlarggTestError.timedOut
                }
                nes.reset()
                resetCount += 1
                instructionsSincePoll = 0
            case ProtocolValue.statusRunning:
                continue
            default:
                continue
            }
        }

        // Perform one final poll in case the ROM finished between poll boundaries.
        if hasValidSignature(nes) {
            sawSignature = true
            let status = nes.cpu.memoryManager.read(from: ProtocolAddress.status)
            if status <= 0x7F {
                return BlarggTestResult(
                    status: status,
                    message: readStatusMessage(nes),
                    cyclesExecuted: totalCycles,
                    resetCount: resetCount
                )
            }
        }

        throw sawSignature ? BlarggTestError.timedOut : BlarggTestError.signatureNeverAppeared
    }

    private static func hasValidSignature(_ nes: NES) -> Bool {
        let mmu = nes.cpu.memoryManager
        return mmu.read(from: ProtocolAddress.signature0) == ProtocolValue.signatureByte0
            && mmu.read(from: ProtocolAddress.signature1) == ProtocolValue.signatureByte1
            && mmu.read(from: ProtocolAddress.signature2) == ProtocolValue.signatureByte2
    }

    private static func readStatusMessage(_ nes: NES) -> String {
        let mmu = nes.cpu.memoryManager
        var bytes: [UInt8] = []
        bytes.reserveCapacity(64)

        for offset in 0..<maxMessageLength {
            let address = ProtocolAddress.messageStart &+ UInt16(offset)
            let byte = mmu.read(from: address)
            if byte == 0x00 {
                break
            }
            bytes.append(byte)
        }

        return String(decoding: bytes, as: UTF8.self)
    }
}
