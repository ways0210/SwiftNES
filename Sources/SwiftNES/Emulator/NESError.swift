public enum NESError: Error, Sendable {
    case cartridge(CartridgeError)
}

public enum CartridgeError: Error, Sendable {
    case noCartridge
    case invalidHeader([UInt8])
}
