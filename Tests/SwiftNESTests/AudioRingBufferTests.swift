import Synchronization
import SwiftNESRunner
import Testing

@Suite("Audio Ring Buffer Tests")
struct AudioRingBufferTests {
    typealias AudioBuffer = NESRunner.AudioBuffer

    // MARK: - Capacity & Initialization

    @Test("Default and rounded power-of-two capacities")
    func testCapacityRounding() {
        #expect(AudioBuffer().capacity == 8_192)
        #expect(AudioBuffer(minimumCapacity: -10).capacity == 64)
        #expect(AudioBuffer(minimumCapacity: 0).capacity == 64)
        #expect(AudioBuffer(minimumCapacity: 1).capacity == 64)
        #expect(AudioBuffer(minimumCapacity: 63).capacity == 64)
        #expect(AudioBuffer(minimumCapacity: 64).capacity == 64)
        #expect(AudioBuffer(minimumCapacity: 65).capacity == 128)
        #expect(AudioBuffer(minimumCapacity: 127).capacity == 128)
        #expect(AudioBuffer(minimumCapacity: 128).capacity == 128)
        #expect(AudioBuffer(minimumCapacity: 1_000).capacity == 1_024)
        #expect(AudioBuffer(minimumCapacity: 8_192).capacity == 8_192)
        #expect(AudioBuffer(minimumCapacity: 8_193).capacity == 16_384)
    }

    @Test("Starts empty with full free space and leaves destination untouched on read")
    func testEmptyState() {
        let buffer = AudioBuffer(minimumCapacity: 64)
        #expect(buffer.availableSamples == 0)
        #expect(buffer.freeSpace == 64)

        var output = [Float](repeating: -42.0, count: 16)
        let readCount = output.withUnsafeMutableBufferPointer { buffer.read(into: $0) }
        #expect(readCount == 0)
        #expect(output == [Float](repeating: -42.0, count: 16))
        #expect(buffer.availableSamples == 0)
        #expect(buffer.freeSpace == 64)
    }

    // MARK: - Basic FIFO & Edge Cases

    @Test("Basic write and read preserves FIFO order")
    func testBasicFIFO() {
        let buffer = AudioBuffer(minimumCapacity: 64)
        let firstBatch: [Float] = [0.25, -0.5, 0.75, -1.0]
        let secondBatch: [Float] = [0.1, 0.2, 0.3]

        #expect(buffer.write(firstBatch) == 4)
        let secondWritten = secondBatch.withUnsafeBufferPointer { buffer.write($0) }
        #expect(secondWritten == 3)
        #expect(buffer.availableSamples == 7)
        #expect(buffer.freeSpace == 57)

        var part1 = [Float](repeating: 0, count: 3)
        let count1 = part1.withUnsafeMutableBufferPointer { buffer.read(into: $0) }
        #expect(count1 == 3)
        #expect(part1 == [0.25, -0.5, 0.75])
        #expect(buffer.availableSamples == 4)
        #expect(buffer.freeSpace == 60)

        var part2 = [Float](repeating: 0, count: 4)
        let count2 = part2.withUnsafeMutableBufferPointer { buffer.read(into: $0) }
        #expect(count2 == 4)
        #expect(part2 == [-1.0, 0.1, 0.2, 0.3])
        #expect(buffer.availableSamples == 0)
        #expect(buffer.freeSpace == 64)
    }

    @Test("Empty write and empty read are no-ops")
    func testEmptyOperations() {
        let buffer = AudioBuffer(minimumCapacity: 64)
        let empty: [Float] = []
        #expect(buffer.write(empty) == 0)
        #expect(buffer.write(UnsafeBufferPointer<Float>(start: nil, count: 0)) == 0)

        var emptyDest: [Float] = []
        let readCount = emptyDest.withUnsafeMutableBufferPointer { buffer.read(into: $0) }
        #expect(readCount == 0)
        #expect(buffer.read(into: UnsafeMutableBufferPointer<Float>(start: nil, count: 0)) == 0)
        #expect(buffer.readOrZeroFill(into: UnsafeMutableBufferPointer<Float>(start: nil, count: 0)) == 0)
    }

    // MARK: - Wrap-Around, Underrun & Overrun

    @Test("Wrap-around across ring boundary multiple times preserves exact sequence")
    func testRepeatedWrapAround() {
        let buffer = AudioBuffer(minimumCapacity: 64)
        var nextWrite = 0
        var nextRead = 0
        var output = [Float](repeating: 0, count: 29)

        // Exercise 100 iterations (~2300 samples across a 64-sample ring -> >35 full wraps).
        for iteration in 0..<100 {
            let writeLen = (iteration % 5 == 0) ? 31 : 23
            let chunk = (0..<writeLen).map { Float(nextWrite + $0) }
            let written = buffer.write(chunk)
            nextWrite += written

            let readLen = (iteration % 3 == 0) ? 29 : 19
            let readCount = output.withUnsafeMutableBufferPointer { ptr in
                let slice = UnsafeMutableBufferPointer(rebasing: ptr[0..<readLen])
                return buffer.read(into: slice)
            }

            for i in 0..<readCount {
                #expect(output[i] == Float(nextRead + i))
            }
            nextRead += readCount
        }

        // Drain remaining buffered samples.
        var tail = [Float](repeating: 0, count: 64)
        let tailCount = tail.withUnsafeMutableBufferPointer { buffer.read(into: $0) }
        for i in 0..<tailCount {
            #expect(tail[i] == Float(nextRead + i))
        }
        nextRead += tailCount

        #expect(nextRead == nextWrite)
        #expect(buffer.availableSamples == 0)
        #expect(buffer.freeSpace == 64)
    }

    @Test("Partial read on underrun returns available count without touching tail")
    func testPartialReadOnUnderrun() {
        let buffer = AudioBuffer(minimumCapacity: 64)
        #expect(buffer.write([1.0, 2.0, 3.0, 4.0, 5.0]) == 5)

        let sentinel: Float = -999.0
        var output = [Float](repeating: sentinel, count: 12)
        let readCount = output.withUnsafeMutableBufferPointer { buffer.read(into: $0) }

        #expect(readCount == 5)
        #expect(Array(output[0..<5]) == [1.0, 2.0, 3.0, 4.0, 5.0])
        #expect(Array(output[5..<12]) == [Float](repeating: sentinel, count: 7))
        #expect(buffer.availableSamples == 0)
        #expect(buffer.freeSpace == 64)
    }

    @Test("Overrun drops excess samples cleanly without corrupting buffered data")
    func testOverrunDropsExcess() {
        let buffer = AudioBuffer(minimumCapacity: 64)

        let batch1 = (0..<40).map { Float($0) }
        let batch2 = (100..<150).map { Float($0) }
        let batch3 = (200..<210).map { Float($0) }

        #expect(buffer.write(batch1) == 40)
        #expect(buffer.write(batch2) == 24) // Only 24 slots remain; trailing 26 dropped.
        #expect(buffer.write(batch3) == 0)  // Full; all dropped.
        #expect(buffer.availableSamples == 64)
        #expect(buffer.freeSpace == 0)

        // Read 10 samples to make room and force wrap-around on next write.
        var head = [Float](repeating: 0, count: 10)
        let headCount = head.withUnsafeMutableBufferPointer { buffer.read(into: $0) }
        #expect(headCount == 10)
        #expect(head == (0..<10).map { Float($0) })
        #expect(buffer.freeSpace == 10)

        let batch4 = (300..<315).map { Float($0) }
        #expect(buffer.write(batch4) == 10) // Only 10 slots free; wraps around.
        #expect(buffer.availableSamples == 64)
        #expect(buffer.freeSpace == 0)

        var all = [Float](repeating: 0, count: 64)
        let allCount = all.withUnsafeMutableBufferPointer { buffer.read(into: $0) }
        #expect(allCount == 64)

        let expected =
            (10..<40).map { Float($0) } +
            (100..<124).map { Float($0) } +
            (300..<310).map { Float($0) }
        #expect(all == expected)
        #expect(buffer.availableSamples == 0)
        #expect(buffer.freeSpace == 64)
    }

    @Test("readOrZeroFill pads trailing elements with silence on underrun")
    func testReadOrZeroFill() {
        let buffer = AudioBuffer(minimumCapacity: 64)
        #expect(buffer.write([0.5, -0.25, 0.75]) == 3)

        var output = [Float](repeating: 99.0, count: 8)
        let readCount = output.withUnsafeMutableBufferPointer { buffer.readOrZeroFill(into: $0) }
        #expect(readCount == 3)
        #expect(output == [0.5, -0.25, 0.75, 0.0, 0.0, 0.0, 0.0, 0.0])

        // Calling again when empty fills entire buffer with silence.
        output = [Float](repeating: 77.0, count: 8)
        let emptyRead = output.withUnsafeMutableBufferPointer { buffer.readOrZeroFill(into: $0) }
        #expect(emptyRead == 0)
        #expect(output == [Float](repeating: 0.0, count: 8))

        // Full read does not zero out valid samples.
        let fullData: [Float] = [1, 2, 3, 4, 5, 6, 7, 8]
        #expect(buffer.write(fullData) == 8)
        output = [Float](repeating: -1.0, count: 8)
        let fullRead = output.withUnsafeMutableBufferPointer { buffer.readOrZeroFill(into: $0) }
        #expect(fullRead == 8)
        #expect(output == fullData)
    }

    // MARK: - Clear & Reset

    @Test("requestClear discards prior samples, preserves newer ones, and reclaims space on read")
    func testRequestClear() {
        let buffer = AudioBuffer(minimumCapacity: 64)
        #expect(buffer.write([1, 2, 3, 4, 5]) == 5)
        #expect(buffer.availableSamples == 5)

        buffer.requestClear()
        #expect(buffer.availableSamples == 0)
        // Idempotent second call before consumer reads.
        buffer.requestClear()
        #expect(buffer.availableSamples == 0)

        var out = [Float](repeating: 123.0, count: 8)
        let readAfterClear = out.withUnsafeMutableBufferPointer { buffer.readOrZeroFill(into: $0) }
        #expect(readAfterClear == 0)
        #expect(out == [Float](repeating: 0.0, count: 8))
        #expect(buffer.freeSpace == 64)

        // Samples written AFTER requestClear() must be preserved.
        #expect(buffer.write([10, 20, 30]) == 3)
        buffer.requestClear()
        #expect(buffer.write([40, 50]) == 2)
        #expect(buffer.availableSamples == 2)

        var postClear = [Float](repeating: -1.0, count: 4)
        let postCount = postClear.withUnsafeMutableBufferPointer { buffer.read(into: $0) }
        #expect(postCount == 2)
        #expect(Array(postClear[0..<2]) == [40, 50])
        #expect(buffer.availableSamples == 0)
        #expect(buffer.freeSpace == 64)
    }

    @Test("reset restores empty state in quiescent mode")
    func testReset() {
        let buffer = AudioBuffer(minimumCapacity: 64)
        #expect(buffer.write((0..<50).map { Float($0) }) == 50)
        var scratch = [Float](repeating: 0, count: 30)
        _ = scratch.withUnsafeMutableBufferPointer { buffer.read(into: $0) }
        #expect(buffer.write((50..<90).map { Float($0) }) == 40)
        buffer.requestClear()

        buffer.reset()
        #expect(buffer.availableSamples == 0)
        #expect(buffer.freeSpace == 64)

        #expect(buffer.write([7, 8, 9]) == 3)
        var out = [Float](repeating: 0, count: 3)
        let count = out.withUnsafeMutableBufferPointer { buffer.read(into: $0) }
        #expect(count == 3)
        #expect(out == [7, 8, 9])
    }

    // MARK: - Concurrent SPSC Stress Tests (TSan)

    /// Producer retries until all samples are written, while consumer reads
    /// concurrently in mismatched chunk sizes. Verifies lossless exact FIFO
    /// sequence across hundreds of ring wrap-arounds with zero data races.
    @Test("Concurrent lossless SPSC preserves exact monotonic sequence")
    func testConcurrentSPSCLossless() async {
        let buffer = AudioBuffer(minimumCapacity: 256)
        let totalSamples = 150_000

        let producer = Task.detached {
            var scratch = [Float](repeating: 0, count: 128)
            var sent = 0
            var step = 0

            while sent < totalSamples {
                let chunkSize = min(totalSamples - sent, 1 + (step * 37) % 127)
                for i in 0..<chunkSize {
                    scratch[i] = Float(sent + i)
                }

                var offset = 0
                while offset < chunkSize {
                    let written = scratch.withUnsafeBufferPointer { ptr in
                        let slice = UnsafeBufferPointer(rebasing: ptr[offset..<chunkSize])
                        return buffer.write(slice)
                    }
                    if written > 0 {
                        offset += written
                    } else {
                        await Task.yield()
                    }
                }

                sent += chunkSize
                step += 1
            }
        }

        let consumer = Task.detached { () -> (received: Int, mismatchCount: Int) in
            var scratch = [Float](repeating: 0, count: 96)
            var received = 0
            var mismatches = 0
            var step = 0

            while received < totalSamples {
                let chunkSize = 1 + (step * 29) % 95
                let readCount = scratch.withUnsafeMutableBufferPointer { ptr in
                    let slice = UnsafeMutableBufferPointer(rebasing: ptr[0..<chunkSize])
                    return buffer.read(into: slice)
                }

                if readCount > 0 {
                    for i in 0..<readCount {
                        if scratch[i] != Float(received + i) {
                            mismatches += 1
                        }
                    }
                    received += readCount
                } else {
                    await Task.yield()
                }
                step += 1
            }

            return (received, mismatches)
        }

        await producer.value
        let result = await consumer.value

        #expect(result.received == totalSamples)
        #expect(result.mismatchCount == 0)
        #expect(buffer.availableSamples == 0)
        #expect(buffer.freeSpace == 256)
    }

    /// Producer writes non-blocking (dropping excess on overrun), consumer reads
    /// via both `read` and `readOrZeroFill`, and a third task concurrently fires
    /// `requestClear()` and inspects `availableSamples` / `freeSpace`.
    /// Verifies strict monotonicity and zero TSan races.
    @Test("Concurrent SPSC with drop-on-full and requestClear is race-free and monotonic")
    func testConcurrentSPSCWithRequestClear() async {
        let buffer = AudioBuffer(minimumCapacity: 128)
        let producerDone = Atomic<Bool>(false)
        let totalIterations = 2_500

        let producer = Task.detached {
            var scratch = [Float](repeating: 0, count: 64)
            var nextValue = 1 // Start at 1 so 0.0 unambiguously represents silence.

            for iteration in 0..<totalIterations {
                let chunkSize = 1 + (iteration * 19) % 63
                for i in 0..<chunkSize {
                    scratch[i] = Float(nextValue + i)
                }
                let written = scratch.withUnsafeBufferPointer { ptr in
                    let slice = UnsafeBufferPointer(rebasing: ptr[0..<chunkSize])
                    return buffer.write(slice)
                }
                nextValue += max(written, 1)

                if iteration % 8 == 0 {
                    await Task.yield()
                }
            }

            producerDone.store(true, ordering: .releasing)
        }

        let consumer = Task.detached { () -> (samplesRead: Int, outOfOrder: Int, badZeroFill: Int) in
            var scratch = [Float](repeating: -1.0, count: 48)
            var lastSeen: Float = 0
            var totalRead = 0
            var outOfOrder = 0
            var badZeroFill = 0
            var iteration = 0

            while !producerDone.load(ordering: .acquiring) || buffer.availableSamples > 0 {
                let chunkSize = 1 + (iteration * 13) % 47
                let useZeroFill = (iteration % 2 == 0)

                if useZeroFill {
                    for i in 0..<chunkSize { scratch[i] = -1.0 }
                    let count = scratch.withUnsafeMutableBufferPointer { ptr in
                        let slice = UnsafeMutableBufferPointer(rebasing: ptr[0..<chunkSize])
                        return buffer.readOrZeroFill(into: slice)
                    }
                    for i in 0..<count {
                        let sample = scratch[i]
                        if sample <= lastSeen {
                            outOfOrder += 1
                        }
                        lastSeen = sample
                    }
                    for i in count..<chunkSize where scratch[i] != 0.0 {
                        badZeroFill += 1
                    }
                    totalRead += count
                } else {
                    let count = scratch.withUnsafeMutableBufferPointer { ptr in
                        let slice = UnsafeMutableBufferPointer(rebasing: ptr[0..<chunkSize])
                        return buffer.read(into: slice)
                    }
                    for i in 0..<count {
                        let sample = scratch[i]
                        if sample <= lastSeen {
                            outOfOrder += 1
                        }
                        lastSeen = sample
                    }
                    totalRead += count
                }

                iteration += 1
                if iteration % 16 == 0 {
                    await Task.yield()
                }
            }

            return (totalRead, outOfOrder, badZeroFill)
        }

        let clearer = Task.detached { () -> Int in
            var outOfBoundsCount = 0
            var clearCalls = 0
            while !producerDone.load(ordering: .acquiring) {
                let avail = buffer.availableSamples
                let free = buffer.freeSpace
                if avail < 0 || avail > buffer.capacity || free < 0 || free > buffer.capacity {
                    outOfBoundsCount += 1
                }
                if clearCalls % 7 == 0 {
                    buffer.requestClear()
                }
                clearCalls += 1
                await Task.yield()
            }
            return outOfBoundsCount
        }

        await producer.value
        let outOfBounds = await clearer.value
        let consumerResult = await consumer.value

        #expect(outOfBounds == 0)
        #expect(consumerResult.outOfOrder == 0)
        #expect(consumerResult.badZeroFill == 0)
        #expect(consumerResult.samplesRead >= 0)
    }
}
