import SwiftNES

/// Drives a synchronous `NES` instance in a background `Task`, paces frames with
/// `ContinuousClock`, and publishes completed frames as an `AsyncThrowingStream`.
///
/// Keeping `emulator` private to this actor ensures only one task can touch the
/// emulator at a time. Callers feed live button state through the lock-free
/// `controllers` buffer, which is snapshotted into the core before each frame.
public actor NESRunner {
    private let emulator: NES
    private var runningTask: Task<Void, Never>?
    private var activeSessionID: UInt64 = 0

    /// The buttons held on each controller, snapshotted into `NES` before each frame.
    ///
    /// Marked `nonisolated` and backed by `Atomic<UInt16>` so UI/input threads
    /// can update it synchronously without creating separate actor-hopping tasks
    /// that could reorder rapid press/release events.
    public nonisolated let controllers = Inputs()

    /// Lock-free SPSC ring buffer receiving mono PCM samples (`[-1.0, 1.0]`)
    /// drained from the APU after each frame.
    ///
    /// Marked `nonisolated` so real-time audio render threads (such as
    /// `AVAudioSourceNode`) can pull samples directly without awaiting this actor.
    public nonisolated let audio = AudioBuffer()

    public init(cartridge: NES.Cartridge? = nil) {
        self.emulator = NES(cartridge: cartridge)
    }

    deinit {
        runningTask?.cancel()
    }

    /// Configures the emulator's output sample rate and clears any stale buffered audio.
    public func configureAudio(sampleRate: Double) {
        emulator.configureAudio(sampleRate: sampleRate)
        audio.requestClear()
    }

    /// Swaps in a cartridge and resets the machine.
    ///
    /// - Throws: `NESRunnerError.alreadyRunning` if a session is currently live.
    public func load(cartridge: NES.Cartridge?) throws {
        guard runningTask == nil else { throw NESRunnerError.alreadyRunning }

        emulator.load(cartridge: cartridge)
        audio.requestClear()
    }

    /// Stops any active emulation session and waits until the loop has exited.
    public func stop() async {
        guard let task = runningTask else { return }

        task.cancel()
        await task.value
        audio.requestClear()
    }

    /// Starts emulation and returns a stream of completed frames.
    ///
    /// - Parameters:
    ///   - options: Optional stop condition checked across frames.
    ///   - framesPerSecond: Real-time pacing target. Pass `0` to run unthrottled.
    /// - Throws: `NESRunnerError.alreadyRunning` if a session is currently live.
    public func start(
        options: NESRunOption? = nil,
        framesPerSecond: Double = 60
    ) throws -> AsyncThrowingStream<NES.FrameOrFinish, Error> {
        guard runningTask == nil else { throw NESRunnerError.alreadyRunning }

        activeSessionID &+= 1
        let sessionID = activeSessionID

        // Safe because `emulator` is private to this actor and `runningTask`
        // prevents any other method from touching it until the task finishes.
        nonisolated(unsafe) let emulator = self.emulator
        let controllers = self.controllers
        let audio = self.audio
        let frameDuration: Duration? = framesPerSecond > 0
            ? .seconds(1.0 / framesPerSecond)
            : nil

        // `bufferingNewest(1)` drops stale frames if rendering falls behind
        // instead of piling up an unbounded queue.
        let (stream, continuation) = AsyncThrowingStream<NES.FrameOrFinish, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )

        let task = Task.detached(priority: .userInitiated) { [weak self] in
            let clock = ContinuousClock()
            var nextFrameDeadline = clock.now
            var totalCycles: UInt64 = 0
            var totalInstructions: UInt64 = 0
            var audioScratch: [Float] = []
            audioScratch.reserveCapacity(1024)

            var finishResult: NESRunResult?
            var thrownError: Error?

            do {
                while !Task.isCancelled {
                    let (playerOne, playerTwo) = controllers.snapshot()
                    emulator.setInputs(playerOne: playerOne, playerTwo: playerTwo)

                    let output = try emulator.stepFrame(
                        options: options,
                        totalCycles: &totalCycles,
                        totalInstructions: &totalInstructions
                    )

                    // Drain audio independently of the video stream so dropped
                    // video frames under `.bufferingNewest(1)` never drop audio.
                    emulator.apu.drainAudioSamples(into: &audioScratch)
                    if !audioScratch.isEmpty {
                        audio.write(audioScratch)
                    }

                    switch output {
                    case let .frame(frame):
                        continuation.yield(.frame(frame))

                        if let frameDuration {
                            nextFrameDeadline += frameDuration
                            let now = clock.now

                            if now < nextFrameDeadline {
                                try await clock.sleep(until: nextFrameDeadline, tolerance: .zero)
                            } else {
                                // Ran long. Resynchronize to now rather than
                                // accumulating debt and sprinting to repay it.
                                nextFrameDeadline = now
                                await Task.yield()
                            }
                        } else {
                            await Task.yield()
                        }

                    case let .finish(result):
                        finishResult = result
                    }

                    if finishResult != nil {
                        break
                    }
                }
            } catch is CancellationError {
                // Stream terminated or `stop()` called; exit cleanly.
            } catch {
                thrownError = error
            }

            // Clear session state before finishing the stream so callers that
            // wake up when `for try await` returns can immediately `load` or `start`.
            await self?.clearSession(id: sessionID)

            if let finishResult {
                continuation.yield(.finish(finishResult))
                continuation.finish()
            } else if let thrownError {
                continuation.finish(throwing: thrownError)
            } else {
                continuation.finish()
            }
        }

        runningTask = task

        continuation.onTermination = { _ in
            task.cancel()
        }

        return stream
    }

    private func clearSession(id: UInt64) {
        if activeSessionID == id {
            runningTask = nil
        }
    }
}
