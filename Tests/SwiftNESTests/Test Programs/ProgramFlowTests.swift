import Testing
import Foundation
@testable import SwiftNES

extension NESRunOption {
    static let test = Self.maxRunCount(.cycles(1_000_000))
}

@Suite("Program Flow Tests")
class ProgramFlowTests {
    enum TestError: Error {
        case fileNotFound
        case couldNotReadFile
    }
    
    func cartridge(forResource resource: String, ofType type: String = "nes") throws -> NES.Cartridge {
        guard let path = Bundle.module.path(forResource: resource, ofType: type) else {
            throw TestError.fileNotFound
        }
        guard let data = FileManager.default.contents(atPath: path) else {
            throw TestError.couldNotReadFile
        }
        
        return try NES.Cartridge(bytes: Array(data))
    }
    
    /// Runs a ROM to the cycle limit and returns the last frame it produced.
    ///
    /// These ROMs report their results on screen and through the APU rather than
    /// through the `$6000` status protocol blargg's later suites use, so there is no
    /// pass/fail byte to read back. What can be checked automatically is that the
    /// ROM executes, that the run reaches the limit instead of wedging or trapping,
    /// and that the PPU produces frames.
    private func runToLimit(_ resource: String) throws -> (result: NESRunResult, frames: Int, lastFrame: NES.PPU.Frame?) {
        let nes = NES(cartridge: try cartridge(forResource: resource))
        var frames = 0
        var lastFrame: NES.PPU.Frame?

        let result = try nes.run(options: .test) { frameResult in
            if case let .success(frame) = frameResult {
                frames += 1
                lastFrame = frame
            }
        }

        return (result, frames, lastFrame)
    }

    @Test("CPU Dummy Reads")
    func runDummyReads() throws {
        let (result, frames, lastFrame) = try runToLimit("cpu_dummy_reads")

        guard case .limitReached(.cycles) = result else {
            Issue.record("ROM stopped for an unexpected reason: \(result)")
            return
        }

        #expect(frames > 0, "ROM should have produced at least one frame")
        #expect(lastFrame?.data.count == NES.PPU.Frame.pixelCount)

        withKnownIssue("Result is only reported on screen and through the APU, so it cannot be asserted automatically yet") {
            #expect(Bool(false))
        }
    }
    
    @Test("CPU Branch Tests")
    func runBranchBasics() throws {
        for rom in ["branch_basics", "forward_branch", "backward_branch"] {
            let (result, frames, _) = try runToLimit(rom)

            guard case .limitReached(.cycles) = result else {
                Issue.record("\(rom) stopped for an unexpected reason: \(result)")
                continue
            }

            #expect(frames > 0, "\(rom) should have produced at least one frame")
        }

        withKnownIssue("Results are only reported on screen and through the APU, so they cannot be asserted automatically yet") {
            #expect(Bool(false))
        }
    }

    @Test("Synchronous stepFrame advances the emulator by one complete frame")
    func testStepFrameProducesFrame() throws {
        let nes = NES(cartridge: try cartridge(forResource: "branch_basics"))

        let firstFrame = try nes.stepFrame()
        let secondFrame = try nes.stepFrame()

        #expect(firstFrame.data.count == NES.PPU.Frame.pixelCount)
        #expect(secondFrame.data.count == NES.PPU.Frame.pixelCount)
    }
}
