import Synchronization
import Testing
@testable import SwiftNES

@Suite("Logger Tests")
struct LoggerTests {
    @Test("Log level ordering increases from debug to error")
    func testLevelOrdering() {
        #expect(NESLogLevel.debug < .info)
        #expect(NESLogLevel.info < .notice)
        #expect(NESLogLevel.notice < .warning)
        #expect(NESLogLevel.warning < .error)
    }

    @Test("Default configuration avoids flooding debug opcode logs")
    func testDefaults() {
        #expect(NESLogger.minimumLevel == .info)
        #if DEBUG
        #expect(NESLogger.handler != nil)
        #else
        #expect(NESLogger.handler == nil)
        #endif
    }

    @Test("Messages below minimumLevel skip autoclosure evaluation")
    func testBelowMinimumLevelSkipsAutoclosure() {
        let evaluated = Atomic<Bool>(false)
        let received = Atomic<Bool>(false)

        NESLogger.log(
            .debug,
            {
                evaluated.store(true, ordering: .relaxed)
                return "expensive trace"
            }(),
            minimumLevel: .info,
            handler: { _, _ in
                received.store(true, ordering: .relaxed)
            }
        )

        let wasEvaluated = evaluated.load(ordering: .relaxed)
        let wasReceived = received.load(ordering: .relaxed)
        #expect(!wasEvaluated)
        #expect(!wasReceived)
    }

    @Test("Nil handler skips autoclosure evaluation")
    func testNilHandlerSkipsAutoclosure() {
        let evaluated = Atomic<Bool>(false)

        NESLogger.log(
            .error,
            {
                evaluated.store(true, ordering: .relaxed)
                return "error detail"
            }(),
            minimumLevel: .debug,
            handler: nil
        )

        let wasEvaluated = evaluated.load(ordering: .relaxed)
        #expect(!wasEvaluated)
    }

    @Test("Messages at or above minimumLevel are forwarded to handler")
    func testForwardsMatchingMessages() {
        let captured = Mutex<(NESLogLevel, String)?>(nil)

        NESLogger.log(
            .warning,
            "mapper warning 0x\(UInt16(0x4020).hexString())",
            minimumLevel: .info,
            handler: { level, message in
                captured.withLock { $0 = (level, message) }
            }
        )

        let entry = captured.withLock { $0 }
        #expect(entry?.0 == .warning)
        #expect(entry?.1 == "mapper warning 0x4020")
    }
}
