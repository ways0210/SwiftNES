public enum NESRunnerError: Error, Sendable, Equatable {
    /// A second `start()` or `load(cartridge:)` was attempted while an emulation
    /// session was already running.
    case alreadyRunning
}
