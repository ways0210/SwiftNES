extension NES.Controller {
    /// The shift register inside a standard controller, as seen through one port.
    ///
    /// Writing 1 to bit 0 of $4016 raises the strobe line. While it is high the
    /// register continuously reloads from the buttons being held, and when it
    /// drops the last state loaded is what gets shifted out. Each read returns
    /// one bit, A first. Once all eight buttons are shifted out the register is
    /// full of the 1s fed in behind them, which is what official controllers
    /// return on every read after the eighth.
    ///
    /// This type only models the register.
    ///
    /// - Note: Owned by the emulation thread. Live button state comes in as an
    ///   argument so this type never touches anything shared.
    struct Port {
        private(set) var shiftRegister: UInt8 = 0
        private(set) var strobe = false
        
        /// Handles a write to $4016.
        /// - Parameters:
        ///   - strobe: Bit 0 of the written value.
        ///   - live: The buttons held at the moment of the write.
        mutating func write(strobe: Bool, live: Button) {
            // Reloading when the strobe was *already* high covers the falling
            // edge: the register keeps whatever was held when the line dropped,
            // not whatever was held when it was first raised.
            if strobe || self.strobe {
                shiftRegister = live.rawValue
            }
            
            self.strobe = strobe
        }
        
        /// Handles a read from this port's register.
        /// - Parameter live: The buttons held at the moment of the read. Only
        ///   used while strobe is high, when the register is still reloading.
        /// - Returns: The next button's state in bit 0. Every other bit is 0.
        mutating func read(live: Button) -> UInt8 {
            if strobe {
                shiftRegister = live.rawValue
            }
            
            let bit = shiftRegister & 1
            shiftRegister = (shiftRegister >> 1) | 0x80
            
            return bit
        }
        
        mutating func reset() {
            shiftRegister = 0
            strobe = false
        }
    }
}
