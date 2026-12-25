/// A named, validated Game Genie entry suitable for a per-game cheat list.
public struct GameGenieCheat: Sendable, Equatable, Identifiable {
    public let title: String
    public let code: String
    public let decodedCode: GameGenieCode

    public var id: String { code }

    public init?(title: String, code: String) {
        guard let decodedCode = GameGenieCode.decode(code) else { return nil }
        self.title = title
        self.code = code
        self.decodedCode = decodedCode
    }
}

/// A cheat collection tied to one exact PRG+CHR payload identity.
public struct GameGenieGame: Sendable, Equatable, Identifiable {
    public let title: String
    public let region: String
    public let identity: NESROMIdentity
    public let cheats: [GameGenieCheat]

    public var id: String {
        "\(identity.crc32):\(identity.payloadSize):\(identity.mapperNumber)"
    }

    fileprivate init(
        title: String,
        region: String,
        identity: NESROMIdentity,
        cheats: [GameGenieCheat]
    ) {
        self.title = title
        self.region = region
        self.identity = identity
        self.cheats = cheats
    }
}

/// Bundled, exact-match Game Genie data.
///
/// Entries are deliberately keyed by the No-Intro headerless payload CRC,
/// payload size, and mapper. A title or filename match is never used as a
/// fallback. The bundled starter set currently covers two verified releases.
public enum GameGenieCatalog {
    public static let games: [GameGenieGame] = [
        GameGenieGame(
            title: "Super Mario Bros.",
            region: "World",
            identity: NESROMIdentity(
                crc32: 0xD445_F698,
                fileCRC32: 0x393A_432F,
                payloadSize: 40_960,
                fileSize: 40_976,
                mapperNumber: 0
            ),
            cheats: [
                GameGenieCheat(title: "减慢奔跑速度", code: "AZSLPIAK")!,
                GameGenieCheat(title: "加快跳跃速度", code: "AUSUPLAZ")!,
                GameGenieCheat(title: "受伤后不失去强化状态", code: "SXULKNSE")!,
                GameGenieCheat(title: "所有强化道具变为无敌星", code: "ALASKA")!,
                GameGenieCheat(title: "无限生命", code: "SXIOPO")!,
                GameGenieCheat(title: "加高跳跃（需加速）", code: "GPZUAG")!,
                GameGenieCheat(title: "超高跳跃（需加速）", code: "GAZUAG")!
            ]
        ),
        GameGenieGame(
            title: "Contra",
            region: "USA",
            identity: NESROMIdentity(
                crc32: 0xF603_5030,
                fileCRC32: 0x52CD_5CD8,
                payloadSize: 131_072,
                fileSize: 131_088,
                mapperNumber: 2
            ),
            cheats: [
                GameGenieCheat(title: "无限生命", code: "SLAIUZ")!,
                GameGenieCheat(title: "死亡后保留武器", code: "GXIIUX")!,
                GameGenieCheat(title: "敌人无视玩家", code: "SLTIYG")!,
                GameGenieCheat(title: "死亡后获得机枪", code: "PEIIXZ")!,
                GameGenieCheat(title: "死亡后获得火焰枪", code: "ZEIIXZ")!,
                GameGenieCheat(title: "死亡后获得散弹枪", code: "LEIIXZ")!
            ]
        )
    ]

    /// Returns cheats only when the game payload CRC, payload size, and mapper
    /// all match a catalog entry exactly. Unknown or modified ROMs return [].
    public static func games(matching identity: NESROMIdentity?) -> [GameGenieGame] {
        guard let identity else { return [] }
        return games.filter {
            $0.identity.crc32 == identity.crc32
                && $0.identity.payloadSize == identity.payloadSize
                && $0.identity.mapperNumber == identity.mapperNumber
        }
    }

    public static func cheats(for identity: NESROMIdentity?) -> [GameGenieCheat] {
        games(matching: identity).flatMap(\.cheats)
    }
}
