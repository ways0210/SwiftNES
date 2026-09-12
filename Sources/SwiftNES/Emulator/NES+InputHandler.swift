extension NES {
    /// The controller ports as the CPU sees them through $4016 and $4017.
    ///
    /// Two kinds of state meet here, and they have different owners:
    /// - `controllers` is the live button state. It's `Sendable` and lock-guarded,
    ///   so the frontend can update it from any thread while emulation runs.
    /// - The two `ports` are the shift registers and strobe line. Only the
    ///   emulation thread touches them, through `read(from:)`, `write(_:)` and
    ///   `reset()`, which is why this class itself isn't `Sendable`.
    public class InputHandler {
        /// The buttons currently held on each controller. Safe to use from any thread.
        public let controllers: Controller.Inputs

        private var portOne = Controller.Port()
        private var portTwo = Controller.Port()

        /// The upper bits of a $4016/$4017 read aren't driven by the controller,
        /// so they hold whatever was last on the data bus. For the usual
        /// `LDA $4016` that's the high byte of the address operand, $40. Some
        /// games (e.g. Paperboy) depend on seeing it.
        static let openBus: UInt8 = 0x40

        public init(controllers: Controller.Inputs = .init()) {
            self.controllers = controllers
        }

        /// Handles a CPU write to $4016. Bit 0 drives the strobe line, which
        /// both controllers share.
        func write(_ value: UInt8) {
            let strobe = value & 1 == 1

            portOne.write(strobe: strobe, live: controllers.buttons(for: .one))
            portTwo.write(strobe: strobe, live: controllers.buttons(for: .two))
        }

        /// Handles a CPU read from $4016 (player one) or $4017 (player two).
        /// - Returns: The next button's state in bit 0, with open bus above it.
        func read(from player: Controller.Player) -> UInt8 {
            let live = controllers.buttons(for: player)

            let bit = switch player {
            case .one: portOne.read(live: live)
            case .two: portTwo.read(live: live)
            }

            return Self.openBus | bit
        }

        /// Clears the strobe line and both shift registers. Held buttons are
        /// left alone, since the console's reset doesn't reach the controllers.
        func reset() {
            portOne.reset()
            portTwo.reset()
        }
    }
}
