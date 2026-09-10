extension NES {
    /// Namespace for the standard NES controller.
    public enum Controller {
        /// The two controller ports on the front of the console.
        public enum Player: Sendable, CaseIterable {
            /// Read through $4016.
            case one
            /// Read through $4017.
            case two
        }

        /// The buttons on a standard NES controller.
        ///
        /// Each button's bit matches its position in the controller's shift
        /// register, so the order the CPU reads them out of $4016/$4017 is just
        /// bit 0 through bit 7: A, B, Select, Start, Up, Down, Left, Right.
        /// A button set's `rawValue` is therefore exactly the byte the
        /// controller latches when strobed.
        public struct Button: OptionSet, Sendable, Hashable {
            public var rawValue: UInt8

            public init(rawValue: UInt8) {
                self.rawValue = rawValue
            }

            public static let a = Button(rawValue: 1)
            public static let b = Button(rawValue: 1 << 1)
            public static let select = Button(rawValue: 1 << 2)
            public static let start = Button(rawValue: 1 << 3)
            public static let up = Button(rawValue: 1 << 4)
            public static let down = Button(rawValue: 1 << 5)
            public static let left = Button(rawValue: 1 << 6)
            public static let right = Button(rawValue: 1 << 7)

            public static let dPad: Button = [.up, .down, .left, .right]
            public static let all = Button(rawValue: 0xFF)
        }
    }
}
