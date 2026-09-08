import Foundation

/// Drives an `NES` on a thread of its own and publishes completed frames.
///
/// This type exists to own one specific unsafe operation. `NES.run` is a
/// synchronous loop that never returns on its own, so the only way to drive it
/// from a UI is to give it a dedicated thread — and the instant a reference to
/// the emulator escapes, another thread can mutate it out from under that loop.
///
/// Keeping `emulator` private here makes that unreachable rather than merely
/// documented: there is no way to obtain the running `NES`, so there is no way
/// to race it. Anything the client legitimately needs while a session is live
/// (input, pause, save state) has to be added here as an explicit, synchronized
/// method — which is the point. The actor serializes the session's own
/// bookkeeping; it deliberately does *not* run the emulation loop, so it never
/// blocks a cooperative thread.
public actor NESRunner {
    private let emulator: NES
    private var isRunning = false

    public init(cartridge: NES.Cartridge? = nil) {
        self.emulator = NES(cartridge: cartridge)
    }

    /// Swaps in a cartridge and resets the machine.
    ///
    /// - Throws: `NESError.session(.alreadyRunning)` if a session is already live.
    ///   Loading underneath a running emulation thread would be a data race.
    public func load(cartridge: NES.Cartridge?) throws {
        guard !isRunning else { throw NESError.session(.alreadyRunning) }

        emulator.load(cartridge: cartridge)
    }

    /// Starts emulation and returns a stream of completed frames.
    ///
    /// - Note: `AsyncThrowingStream`'s build closure runs synchronously, so the
    ///   emulation loop *cannot* be started from inside it — doing so would block
    ///   the caller for as long as the emulator runs. The loop gets its own thread
    ///   instead, and the returned stream is usable immediately.
    ///
    /// - Parameter framesPerSecond: Real-time pacing target. Unthrottled, the
    ///   emulator produces frames as fast as the host can manage (~185fps on
    ///   current hardware), which is both wrong for playback and faster than any
    ///   consumer can render. Pass `0` to disable pacing and run flat out.
    public func start(
        options: NESRunOption? = nil,
        framesPerSecond: Double = 60
    ) throws -> AsyncThrowingStream<NES.FrameOrFinish, Error> {
        guard !isRunning else { throw NESError.session(.alreadyRunning) }

        isRunning = true

        // The one place in the package where the emulator crosses a thread
        // boundary. It is safe *because* `emulator` is private to this actor and
        // no other method touches it for the lifetime of the stream.
        nonisolated(unsafe) let emulator = self.emulator
        let frameInterval = framesPerSecond > 0 ? 1 / framesPerSecond : 0

        // `bufferingNewest(1)` keeps the consumer honest: if rendering a frame
        // takes longer than producing one, the stale frames are dropped instead
        // of piling up in an unbounded queue that the UI can never drain.
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let thread = Thread {
                var nextFrameDeadline = Date.timeIntervalSinceReferenceDate

                do {
                    let result = try emulator.run(options: options) { frameResult in
                        switch frameResult {
                        case let .success(frame):
                            continuation.yield(.frame(frame))

                            guard frameInterval > 0 else { return }

                            nextFrameDeadline += frameInterval
                            let now = Date.timeIntervalSinceReferenceDate

                            if now < nextFrameDeadline {
                                Thread.sleep(forTimeInterval: nextFrameDeadline - now)
                            } else {
                                // Ran long. Resynchronize to now rather than
                                // accumulating debt and then sprinting to repay it.
                                nextFrameDeadline = now
                            }
                        case let .failure(error):
                            continuation.finish(throwing: error)
                        }
                    }

                    continuation.yield(.finish(result))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            thread.name = "com.mazjap.SwiftNES.emulation"
            thread.start()
        }
    }
}
