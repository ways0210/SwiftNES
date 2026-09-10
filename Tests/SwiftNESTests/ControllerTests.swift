import Testing
@testable import SwiftNES

@Suite("Controller Tests")
struct ControllerTests {
    typealias Button = NES.Controller.Button

    // MARK: - Button Model

    @Test("Buttons occupy their shift register positions", arguments: [
        (Button.a, 0),
        (Button.b, 1),
        (Button.select, 2),
        (Button.start, 3),
        (Button.up, 4),
        (Button.down, 5),
        (Button.left, 6),
        (Button.right, 7)
    ])
    func testButtonShiftOrder(button: Button, bit: Int) {
        #expect(button.rawValue == 1 << bit, "\(button) should be bit \(bit)")
    }

    @Test("Button combinations form the latched byte")
    func testButtonCombination() {
        let pressed: Button = [.a, .start, .left]
        #expect(pressed.rawValue == 0b0100_1001)
    }

    @Test("Convenience sets cover the expected buttons")
    func testConvenienceSets() {
        #expect(Button.dPad.rawValue == 0b1111_0000)
        #expect(Button.all == [.a, .b, .select, .start, .up, .down, .left, .right])
    }
}
