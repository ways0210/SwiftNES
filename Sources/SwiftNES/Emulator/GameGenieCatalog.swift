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
        ),
        GameGenieGame(
            title: "Super C",
            region: "USA",
            identity: NESROMIdentity(
                crc32: 0x305B_4E62,
                fileCRC32: 0x8BE2_AC58,
                payloadSize: 262_144,
                fileSize: 262_160,
                mapperNumber: 4
            ),
            cheats: [
                GameGenieCheat(title: "1 条命（双人）", code: "AEXTLIZA")!,
                GameGenieCheat(title: "6 条命（双人）", code: "IEXTLIZA")!,
                GameGenieCheat(title: "9 条命（双人）", code: "AEXTLIZE")!,
                GameGenieCheat(title: "从第 2 区域开始", code: "PEETLIAA")!,
                GameGenieCheat(title: "从第 3 区域开始", code: "ZEETLIAA")!,
                GameGenieCheat(title: "从第 4 区域开始", code: "LEETLIAA")!,
                GameGenieCheat(title: "从第 5 区域开始", code: "GEETLIAA")!,
                GameGenieCheat(title: "从第 6 区域开始", code: "IEETLIAA")!,
                GameGenieCheat(title: "从第 7 区域开始", code: "TEETLIAA")!,
                GameGenieCheat(title: "击中敌兵获得奖励生命", code: "AENTTTZA")!,
                GameGenieCheat(title: "9 次续关", code: "TEEVIIZA")!,
                GameGenieCheat(title: "无限续关", code: "SZOVXZVG")!,
                GameGenieCheat(title: "双人无敌", code: "SOKEIPSL")!,
                GameGenieCheat(title: "死亡后保留武器", code: "GZVAZTSP")!,
                GameGenieCheat(title: "双人开始时拥有大量生命", code: "NNXTLIZE")!,
                GameGenieCheat(title: "标题画面显示选关", code: "ENXVYGEI")!
            ]
        ),
        GameGenieGame(
            title: "Double Dragon",
            region: "USA",
            identity: NESROMIdentity(
                crc32: 0x0F1C_C048,
                fileCRC32: 0xF385_0BCE,
                payloadSize: 262_144,
                fileSize: 262_160,
                mapperNumber: 1
            ),
            cheats: [
                GameGenieCheat(title: "冻结倒计时", code: "AAUNYLPA")!,
                GameGenieCheat(title: "开始时 1 条命", code: "AEUTLZZA")!,
                GameGenieCheat(title: "开始时 6 条命", code: "IEUTLZZA")!,
                GameGenieCheat(title: "开始时 9 条命", code: "AEUTLZZE")!,
                GameGenieCheat(title: "玩家 1 能量增加", code: "XTKYOEZK")!,
                GameGenieCheat(title: "敌人不会反击", code: "IIIEOO")!,
                GameGenieCheat(title: "无限生命", code: "EEUTLZZE")!,
                GameGenieCheat(title: "快速增加爱心", code: "VKKYXLVT")!,
                GameGenieCheat(title: "关闭第 4 关墙壁陷阱", code: "NYZSIU")!,
                GameGenieCheat(title: "每次击中敌人增加爱心", code: "EKINNL")!
            ]
        ),
        GameGenieGame(
            title: "Castlevania",
            region: "USA",
            identity: NESROMIdentity(
                crc32: 0x0AC1_AA8F,
                fileCRC32: 0xAE0F_A667,
                payloadSize: 131_072,
                fileSize: 131_088,
                mapperNumber: 2
            ),
            cheats: [
                GameGenieCheat(title: "无限生命", code: "OXNGLZVK")!,
                GameGenieCheat(title: "开始时 40 个爱心", code: "AXOGOPIE")!,
                GameGenieCheat(title: "开始时 80 个爱心", code: "ASOGOPIA")!,
                GameGenieCheat(title: "无限时间", code: "SXXXYAAX")!,
                GameGenieCheat(title: "死亡后保留武器", code: "GZOGYUSE")!,
                GameGenieCheat(title: "无限生命值", code: "SZSVLYSE")!,
                GameGenieCheat(title: "开始时 99 个爱心", code: "LVOGOPIA")!,
                GameGenieCheat(title: "跳跃高度增加 1.5 倍", code: "ENPPEL")!,
                GameGenieCheat(title: "跳跃高度增加 2 倍", code: "EVPPEL")!,
                GameGenieCheat(title: "受击一次后无敌", code: "VXNVXAVG")!
            ]
        ),
        GameGenieGame(
            title: "Adventure Island",
            region: "USA",
            identity: NESROMIdentity(
                crc32: 0xF8A7_13BE,
                fileCRC32: 0x995B_3FFF,
                payloadSize: 65_536,
                fileSize: 65_552,
                mapperNumber: 3
            ),
            cheats: [
                GameGenieCheat(title: "无限生命", code: "SZOEGPVG")!,
                GameGenieCheat(title: "能量条不再倒计时", code: "SXKKIAVG")!,
                GameGenieCheat(title: "免疫落石伤害", code: "GXNGLAKA")!,
                GameGenieCheat(title: "保留武器", code: "GZXEAPSA")!,
                GameGenieCheat(title: "原地超级跳跃", code: "SPEEIIEG")!,
                GameGenieCheat(title: "跑动时超级跳跃", code: "SPEETSOZ")!,
                GameGenieCheat(title: "蜜蜂道具持续到关卡结束", code: "EPOATYEI")!,
                GameGenieCheat(title: "自动击败关底 Boss", code: "ASOOXLEL")!,
                GameGenieCheat(title: "从任意位置收集水果", code: "EIUEOLEL")!,
                GameGenieCheat(title: "始终拥有植物能力", code: "AEEEKUZP")!,
                GameGenieCheat(title: "收集物不会消失", code: "ATKAEUVI")!,
                GameGenieCheat(title: "吃到生命道具可累积至 255", code: "NNVANOPE")!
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
