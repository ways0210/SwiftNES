import Synchronization
import SwiftNES

extension NESRunner {
    /// Thread-safe controller input buffer bridged into `NES` before each frame.
    ///
    /// Any thread may update this without awaiting the runner actor, which
    /// preserves event ordering for rapid press/release pairs. Both players'
    /// 8-bit button masks are packed into a single `Atomic<UInt16>` (player one
    /// in the low byte, player two in the high byte), keeping every operation
    /// lock-free and compiler-verified `Sendable`.
    public final class Inputs: Sendable {
        public typealias Button = NES.Controller.Button
        public typealias Player = NES.Controller.Player

        private let state = Atomic<UInt16>(0)

        public init() {}

        /// Atomically captures the buttons currently held on both controllers.
        public func snapshot() -> (playerOne: Button, playerTwo: Button) {
            let packed = state.load(ordering: .acquiring)
            return (
                playerOne: Button(rawValue: UInt8(truncatingIfNeeded: packed)),
                playerTwo: Button(rawValue: UInt8(truncatingIfNeeded: packed >> 8))
            )
        }

        /// The buttons currently held on `player`'s controller.
        public func buttons(for player: Player) -> Button {
            let packed = state.load(ordering: .acquiring)
            let raw = switch player {
            case .one: UInt8(truncatingIfNeeded: packed)
            case .two: UInt8(truncatingIfNeeded: packed >> 8)
            }
            return Button(rawValue: raw)
        }

        /// Replaces everything held on `player`'s controller with `buttons`.
        public func set(_ buttons: Button, for player: Player) {
            let (mask, shifted) = Self.maskAndValue(buttons, for: player)
            var current = state.load(ordering: .relaxed)

            while true {
                let next = (current & ~mask) | shifted
                let (exchanged, original) = state.compareExchange(
                    expected: current,
                    desired: next,
                    ordering: .acquiringAndReleasing
                )
                if exchanged { return }
                current = original
            }
        }

        /// Adds `buttons` to what `player` is holding.
        public func press(_ buttons: Button, for player: Player) {
            let (_, shifted) = Self.maskAndValue(buttons, for: player)
            state.bitwiseOr(shifted, ordering: .acquiringAndReleasing)
        }

        /// Removes `buttons` from what `player` is holding.
        public func release(_ buttons: Button, for player: Player) {
            let (_, shifted) = Self.maskAndValue(buttons, for: player)
            state.bitwiseAnd(~shifted, ordering: .acquiringAndReleasing)
        }

        /// Lets go of every button on both controllers.
        public func releaseAll() {
            state.store(0, ordering: .releasing)
        }

        private static func maskAndValue(
            _ buttons: Button,
            for player: Player
        ) -> (mask: UInt16, value: UInt16) {
            switch player {
            case .one: (0x00FF, UInt16(buttons.rawValue))
            case .two: (0xFF00, UInt16(buttons.rawValue) << 8)
            }
        }
    }
}
