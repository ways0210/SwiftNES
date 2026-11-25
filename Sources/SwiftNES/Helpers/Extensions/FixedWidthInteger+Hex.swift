extension FixedWidthInteger {
    /// Zero-padded hexadecimal representation sized to the integer's bit width
    /// (e.g. `"0A"` for `UInt8(10)`, `"00FF"` for `UInt16(255)`).
    func hexString(uppercase: Bool = true) -> String {
        let width = Self.bitWidth / 4
        let raw = String(self, radix: 16, uppercase: uppercase)
        if raw.count >= width {
            return raw
        }
        return String(repeating: "0", count: width - raw.count) + raw
    }
}
