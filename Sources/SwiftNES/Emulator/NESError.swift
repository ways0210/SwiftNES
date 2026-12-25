import Foundation

public enum NESError: Error, Equatable, Sendable {
    case cartridge(CartridgeError)
}

public enum CartridgeError: Error, Equatable, Sendable {
    case noCartridge
    case invalidHeader([UInt8])
    case unsupportedMapper(UInt16)
}

extension NESError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .cartridge(let error):
            return error.errorDescription
        }
    }
}

extension CartridgeError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .noCartridge:
            return "没有加载游戏卡带，请重新导入或启动游戏。"
        case .invalidHeader:
            return "NES ROM 文件头或数据长度无效。请检查文件是否完整，或是否属于其他格式。"
        case .unsupportedMapper(let mapper):
            return "当前模拟器暂不支持此游戏使用的 Mapper \(mapper)。ROM 文件不一定损坏，后续可根据该 Mapper 增加兼容支持。"
        }
    }
}
