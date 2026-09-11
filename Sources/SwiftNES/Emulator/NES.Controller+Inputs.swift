import Foundation

extension NES.Controller {
    /// The buttons currently held on each controller.
    ///
    /// This is the only input state shared across threads, and any thread may
    /// call it: the frontend writes to it as input events arrive, and the
    /// emulation thread reads from it whenever a game strobes or polls a
    /// controller. Everything past that point (the shift registers and the
    /// strobe line) lives in `NES.Controller.Port` and belongs to the
    /// emulation thread.
    ///
    /// Every access is guarded by a lock, which is what makes the
    /// `Sendable` conformance sound. `NSLock` rather than
    /// `OSAllocatedUnfairLock` or `Mutex` because I want this
    /// package to support as many versions as possible.
    public final class Inputs: @unchecked Sendable {
        private let lock = NSLock()
        private var playerOne: Button = []
        private var playerTwo: Button = []
        
        public init() {}
        
        /// The buttons currently held on `player`'s controller.
        public func buttons(for player: Player) -> Button {
            withLock {
                switch player {
                case .one: playerOne
                case .two: playerTwo
                }
            }
        }
        
        /// Replaces everything held on `player`'s controller with `buttons`.
        public func set(_ buttons: Button, for player: Player) {
            modify(player) { $0 = buttons }
        }
        
        /// Adds `buttons` to what `player` is holding.
        public func press(_ buttons: Button, for player: Player) {
            modify(player) { $0.formUnion(buttons) }
        }
        
        /// Removes `buttons` from what `player` is holding.
        public func release(_ buttons: Button, for player: Player) {
            modify(player) { $0.subtract(buttons) }
        }
        
        /// Lets go of every button on both controllers.
        public func releaseAll() {
            withLock {
                playerOne = []
                playerTwo = []
            }
        }
        
        private func modify(_ player: Player, _ change: (inout Button) -> Void) {
            withLock {
                switch player {
                case .one: change(&playerOne)
                case .two: change(&playerTwo)
                }
            }
        }
        
        // Helper bc `NSLocking.withLock` needs macOS 14/iOS 17 which are newer than supported
        private func withLock<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }
    }
}
