extension NES {
    /// The controller ports as the CPU sees them through $4016 and $4017.
    ///
    /// Core input state is deliberately unsynchronized and deterministic: the
    /// host updates the held buttons between frames (via `NES.setInputs` or
    /// `set(_:for:)`), and the ports sample that snapshot whenever the CPU
    /// strobes or polls $4016/$4017.
    public class InputHandler {
        /// The buttons currently held on player one's controller.
        public private(set) var playerOne: Controller.Button = []

        /// The buttons currently held on player two's controller.
        public private(set) var playerTwo: Controller.Button = []

        private var portOne = Controller.Port()
        private var portTwo = Controller.Port()

        /// The upper bits of a $4016/$4017 read aren't driven by the controller,
        /// so they hold whatever was last on the data bus. For the usual
        /// `LDA $4016` that's the high byte of the address operand, $40. Some
        /// games (e.g. Paperboy) depend on seeing it.
        static let openBus: UInt8 = 0x40

        public init() {}

        /// The buttons currently held on `player`'s controller.
        public func buttons(for player: Controller.Player) -> Controller.Button {
            switch player {
            case .one: playerOne
            case .two: playerTwo
            }
        }

        /// Replaces everything held on `player`'s controller with `buttons`.
        public func set(_ buttons: Controller.Button, for player: Controller.Player) {
            switch player {
            case .one: playerOne = buttons
            case .two: playerTwo = buttons
            }
        }

        /// Replaces the held buttons for both controllers at once.
        public func set(playerOne: Controller.Button, playerTwo: Controller.Button) {
            self.playerOne = playerOne
            self.playerTwo = playerTwo
        }

        /// Handles a CPU write to $4016. Bit 0 drives the strobe line, which
        /// both controllers share.
        func write(_ value: UInt8) {
            let strobe = value & 1 == 1

            portOne.write(strobe: strobe, live: playerOne)
            portTwo.write(strobe: strobe, live: playerTwo)
        }

        /// Handles a CPU read from $4016 (player one) or $4017 (player two).
        /// - Returns: The next button's state in bit 0, with open bus above it.
        func read(from player: Controller.Player) -> UInt8 {
            let bit = switch player {
            case .one: portOne.read(live: playerOne)
            case .two: portTwo.read(live: playerTwo)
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
