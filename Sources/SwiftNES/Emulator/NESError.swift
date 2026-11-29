public enum NESError: Error, Equatable, Sendable {
    case cartridge(CartridgeError)
}

public enum CartridgeError: Error, Equatable, Sendable {
    case noCartridge
    case invalidHeader([UInt8])
    case unsupportedMapper(UInt16)
}
