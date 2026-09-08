import Foundation

enum NESError: Error {
    case cartridge(CartridgeError)
    case session(SessionError)
}

enum SessionError: Error {
    /// A second `start()`/`load()` was attempted while a session was already
    /// driving the emulator on its own thread.
    case alreadyRunning
}

enum CartridgeError: Error {
    case noCartridge
    case invalidHeader([UInt8])
}
