import Testing
@testable import SwiftNES

@Suite("Game Genie Catalog Tests")
struct GameGenieCatalogTests {
    @Test("Catalog matches the exact Super Mario Bros. World payload")
    func matchesSuperMarioWorldExactly() {
        let identity = NESROMIdentity(
            crc32: 0xD445_F698,
            fileCRC32: 0x393A_432F,
            payloadSize: 40_960,
            fileSize: 40_976,
            mapperNumber: 0
        )

        let matches = GameGenieCatalog.games(matching: identity)
        #expect(matches.count == 1)
        #expect(matches.first?.title == "Super Mario Bros.")
        #expect(GameGenieCatalog.cheats(for: identity).contains {
            $0.code == "SXIOPO" && $0.title == "无限生命"
        })
    }

    @Test("Catalog matches the exact Contra USA payload")
    func matchesContraUSAExactly() {
        let identity = NESROMIdentity(
            crc32: 0xF603_5030,
            fileCRC32: 0x52CD_5CD8,
            payloadSize: 131_072,
            fileSize: 131_088,
            mapperNumber: 2
        )

        let matches = GameGenieCatalog.games(matching: identity)
        #expect(matches.count == 1)
        #expect(matches.first?.title == "Contra")
        #expect(GameGenieCatalog.cheats(for: identity).contains {
            $0.code == "SLAIUZ" && $0.title == "无限生命"
        })
    }

    @Test("Catalog matches Super C USA and its MMC3 mapper")
    func matchesSuperCUSA() {
        let identity = NESROMIdentity(
            crc32: 0x305B_4E62,
            fileCRC32: 0x8BE2_AC58,
            payloadSize: 262_144,
            fileSize: 262_160,
            mapperNumber: 4
        )

        #expect(GameGenieCatalog.games(matching: identity).first?.title == "Super C")
        #expect(GameGenieCatalog.cheats(for: identity).contains {
            $0.code == "SZOVXZVG" && $0.title == "无限续关"
        })
    }

    @Test("Catalog matches Adventure Island USA and its CNROM mapper")
    func matchesAdventureIslandUSA() {
        let identity = NESROMIdentity(
            crc32: 0xF8A7_13BE,
            fileCRC32: 0x995B_3FFF,
            payloadSize: 65_536,
            fileSize: 65_552,
            mapperNumber: 3
        )

        #expect(GameGenieCatalog.games(matching: identity).first?.title == "Adventure Island")
        #expect(GameGenieCatalog.cheats(for: identity).contains {
            $0.code == "SZOEGPVG" && $0.title == "无限生命"
        })
    }

    @Test("Catalog matches Double Dragon USA and its MMC1 mapper")
    func matchesDoubleDragonUSA() {
        let identity = NESROMIdentity(
            crc32: 0x0F1C_C048,
            fileCRC32: 0xF385_0BCE,
            payloadSize: 262_144,
            fileSize: 262_160,
            mapperNumber: 1
        )

        #expect(GameGenieCatalog.games(matching: identity).first?.title == "Double Dragon")
        #expect(GameGenieCatalog.cheats(for: identity).contains {
            $0.code == "EEUTLZZE" && $0.title == "无限生命"
        })
    }

    @Test("Catalog matches Castlevania USA and its UxROM mapper")
    func matchesCastlevaniaUSA() {
        let identity = NESROMIdentity(
            crc32: 0x0AC1_AA8F,
            fileCRC32: 0xAE0F_A667,
            payloadSize: 131_072,
            fileSize: 131_088,
            mapperNumber: 2
        )

        #expect(GameGenieCatalog.games(matching: identity).first?.title == "Castlevania")
        #expect(GameGenieCatalog.cheats(for: identity).contains {
            $0.code == "SZSVLYSE" && $0.title == "无限生命值"
        })
    }

    @Test("Unknown or modified ROM identities never receive guessed cheats")
    func rejectsUnknownROMs() {
        let unknown = NESROMIdentity(
            crc32: 0x1234_5678,
            fileCRC32: 0x8765_4321,
            payloadSize: 40_960,
            fileSize: 40_976,
            mapperNumber: 0
        )
        let wrongMapper = NESROMIdentity(
            crc32: 0xD445_F698,
            fileCRC32: 0x393A_432F,
            payloadSize: 40_960,
            fileSize: 40_976,
            mapperNumber: 2
        )

        #expect(GameGenieCatalog.games(matching: nil).isEmpty)
        #expect(GameGenieCatalog.cheats(for: unknown).isEmpty)
        #expect(GameGenieCatalog.cheats(for: wrongMapper).isEmpty)
    }

    @Test("Every bundled Game Genie code decodes successfully")
    func allCatalogCodesDecode() {
        #expect(GameGenieCatalog.games.allSatisfy { game in
            game.cheats.allSatisfy {
                GameGenieCode.decode($0.code) == $0.decodedCode
            }
        })
    }
}
