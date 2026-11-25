public enum NESLogLevel: Int, Comparable, Sendable {
    case debug = 0
    case info
    case notice
    case warning
    case error

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .debug: "DEBUG"
        case .info: "INFO"
        case .notice: "NOTICE"
        case .warning: "WARNING"
        case .error: "ERROR"
        }
    }
}

public enum NESLogger {
    public typealias Handler = @Sendable (NESLogLevel, String) -> Void

    /// Minimum level forwarded to `handler`. Defaults to `.info` so per-opcode
    /// `.debug` traces do not flood stdout in debug builds unless opted in.
    public nonisolated(unsafe) static var minimumLevel: NESLogLevel = .info

    /// Pluggable static log sink. Defaults to `print` in `DEBUG` builds and
    /// `nil` (no-op) in release builds. Configure before starting emulation.
    #if DEBUG
    public nonisolated(unsafe) static var handler: Handler? = { level, message in
        print("[\(level.label)] \(message)")
    }
    #else
    public nonisolated(unsafe) static var handler: Handler? = nil
    #endif

    @inline(__always)
    static func log(_ level: NESLogLevel, _ message: @autoclosure () -> String) {
        log(level, message(), minimumLevel: minimumLevel, handler: handler)
    }

    @inline(__always)
    static func log(
        _ level: NESLogLevel,
        _ message: @autoclosure () -> String,
        minimumLevel: NESLogLevel,
        handler: Handler?
    ) {
        guard level >= minimumLevel, let handler else { return }
        handler(level, message())
    }

    @inline(__always)
    static func debug(_ message: @autoclosure () -> String) {
        log(.debug, message())
    }

    @inline(__always)
    static func info(_ message: @autoclosure () -> String) {
        log(.info, message())
    }

    @inline(__always)
    static func notice(_ message: @autoclosure () -> String) {
        log(.notice, message())
    }

    @inline(__always)
    static func warning(_ message: @autoclosure () -> String) {
        log(.warning, message())
    }

    @inline(__always)
    static func error(_ message: @autoclosure () -> String) {
        log(.error, message())
    }
}
