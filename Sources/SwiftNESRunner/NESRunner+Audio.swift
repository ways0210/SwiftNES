import Synchronization

extension NESRunner {
    /// Lock-free single-producer, single-consumer (SPSC) PCM ring buffer for
    /// transporting audio samples from the emulation loop to a real-time audio
    /// render callback (such as `AVAudioSourceNode`).
    ///
    /// - Thread safety: Exactly one producer thread may call `write(_:)` and
    ///   at most one consumer thread may call ``read(into:)`` or
    ///   ``readOrZeroFill(into:)`` concurrently. Both hot paths perform zero
    ///   locks and zero heap allocations.
    /// - Clearing: Call ``requestClear()`` from any thread to discard buffered
    ///   samples safely while the consumer may still be running; call
    ///   ``reset()`` only when neither producer nor consumer is active.
    public final class AudioBuffer: @unchecked Sendable {
        /// The minimum supported ring buffer capacity, in samples.
        public static let minimumCapacity = 64

        /// The default ring buffer capacity, in samples (~170–185 ms at 44.1–48 kHz).
        public static let defaultCapacity = 8_192

        /// The actual power-of-two capacity of the buffer, in samples.
        public let capacity: Int

        private let mask: UInt64
        private let storage: UnsafeMutableBufferPointer<Float>
        private let writeIndex = Atomic<UInt64>(0)
        private let readIndex = Atomic<UInt64>(0)
        private let clearTarget = Atomic<UInt64>(0)

        /// Creates a ring buffer with capacity rounded up to the next power of
        /// two, at least ``minimumCapacity`` (64) samples.
        public init(minimumCapacity: Int = defaultCapacity) {
            let actualCapacity = Self.nextPowerOfTwo(atLeast: minimumCapacity)
            self.capacity = actualCapacity
            self.mask = UInt64(actualCapacity - 1)

            let buffer = UnsafeMutableBufferPointer<Float>.allocate(capacity: actualCapacity)
            buffer.initialize(repeating: 0)
            self.storage = buffer
        }

        deinit {
            storage.deinitialize()
            storage.deallocate()
        }

        /// Number of buffered samples currently available for the consumer to read.
        ///
        /// Samples scheduled to be skipped by ``requestClear()`` are excluded.
        public var availableSamples: Int {
            let read = readIndex.load(ordering: .acquiring)
            let target = clearTarget.load(ordering: .acquiring)
            let write = writeIndex.load(ordering: .acquiring)
            let effectiveRead = max(read, min(target, write))
            guard write >= effectiveRead else { return 0 }
            return min(capacity, Int(write &- effectiveRead))
        }

        /// Number of sample slots currently free for the producer to write.
        ///
        /// Slots skipped via ``requestClear()`` are reclaimed once the consumer
        /// observes the clear on its next read, preserving strict SPSC safety.
        public var freeSpace: Int {
            let read = readIndex.load(ordering: .acquiring)
            let write = writeIndex.load(ordering: .acquiring)
            let used = write >= read ? Int(write &- read) : 0
            return max(0, capacity - used)
        }

        /// Appends up to ``freeSpace`` samples from `samples` into the ring buffer.
        ///
        /// If the consumer falls behind, excess samples beyond available free
        /// space are cleanly dropped without touching `readIndex`, preserving
        /// lock-free SPSC guarantees.
        ///
        /// - Returns: The number of samples actually written.
        @discardableResult
        public func write(_ samples: UnsafeBufferPointer<Float>) -> Int {
            guard !samples.isEmpty,
                  let sourceBase = samples.baseAddress,
                  let storageBase = storage.baseAddress else {
                return 0
            }

            let write = writeIndex.load(ordering: .relaxed)
            let read = readIndex.load(ordering: .acquiring)
            let used = write >= read ? Int(write &- read) : 0
            let available = max(0, capacity - used)
            let count = min(samples.count, available)
            guard count > 0 else { return 0 }

            let start = Int(write & mask)
            let firstPart = min(count, capacity - start)
            storageBase.advanced(by: start).update(from: sourceBase, count: firstPart)

            let secondPart = count - firstPart
            if secondPart > 0 {
                storageBase.update(from: sourceBase.advanced(by: firstPart), count: secondPart)
            }

            writeIndex.store(write &+ UInt64(count), ordering: .releasing)
            return count
        }

        /// Appends up to ``freeSpace`` samples from `samples` into the ring buffer.
        ///
        /// - Returns: The number of samples actually written.
        @discardableResult
        public func write(_ samples: [Float]) -> Int {
            samples.withUnsafeBufferPointer { buffer in
                write(buffer)
            }
        }

        /// Reads up to `min(destination.count, availableSamples)` samples into
        /// `destination` in FIFO order without modifying any trailing elements.
        ///
        /// Must only be called from the single consumer thread.
        ///
        /// - Returns: The number of samples written into `destination`.
        @discardableResult
        public func read(into destination: UnsafeMutableBufferPointer<Float>) -> Int {
            var read = readIndex.load(ordering: .relaxed)
            let target = clearTarget.load(ordering: .acquiring)
            let write = writeIndex.load(ordering: .acquiring)

            var didClear = false
            if target > read {
                read = min(target, write)
                didClear = true
            }

            let available = write >= read ? Int(write &- read) : 0
            let count = min(destination.count, available)

            guard count > 0,
                  let destBase = destination.baseAddress,
                  let storageBase = storage.baseAddress else {
                if didClear {
                    readIndex.store(read, ordering: .releasing)
                }
                return 0
            }

            let start = Int(read & mask)
            let firstPart = min(count, capacity - start)
            destBase.update(from: storageBase.advanced(by: start), count: firstPart)

            let secondPart = count - firstPart
            if secondPart > 0 {
                destBase.advanced(by: firstPart).update(from: storageBase, count: secondPart)
            }

            readIndex.store(read &+ UInt64(count), ordering: .releasing)
            return count
        }

        /// Reads available samples into `destination` and fills any remaining
        /// tail with silence (`0.0`).
        ///
        /// Ideal for real-time audio render callbacks where an underrun must
        /// produce silence instead of stale buffer contents. Must only be
        /// called from the single consumer thread.
        ///
        /// - Returns: The number of real audio samples read before zero-filling.
        @discardableResult
        public func readOrZeroFill(into destination: UnsafeMutableBufferPointer<Float>) -> Int {
            let samplesRead = read(into: destination)
            let remaining = destination.count - samplesRead
            if remaining > 0, let destBase = destination.baseAddress {
                destBase.advanced(by: samplesRead).update(repeating: 0, count: remaining)
            }
            return samplesRead
        }

        /// Requests that all samples written up to this point be discarded by
        /// the consumer on its next read.
        ///
        /// Safe to call from any thread—even while the producer and consumer
        /// are actively running—because `readIndex` is still only mutated by
        /// the consumer. Samples written *after* `requestClear()` are preserved.
        public func requestClear() {
            let target = writeIndex.load(ordering: .acquiring)
            var current = clearTarget.load(ordering: .relaxed)

            while target > current {
                let (exchanged, original) = clearTarget.compareExchange(
                    expected: current,
                    desired: target,
                    ordering: .acquiringAndReleasing
                )
                if exchanged { return }
                current = original
            }
        }

        /// Resets the buffer back to an empty initial state.
        ///
        /// - Precondition: Neither the producer nor the consumer may be
        ///   accessing the buffer concurrently. Use ``requestClear()`` instead
        ///   if the audio consumer may still be running.
        public func reset() {
            clearTarget.store(0, ordering: .releasing)
            readIndex.store(0, ordering: .releasing)
            writeIndex.store(0, ordering: .releasing)
        }

        private static func nextPowerOfTwo(atLeast minimum: Int) -> Int {
            let clamped = max(minimum, Self.minimumCapacity)
            if clamped & (clamped - 1) == 0 {
                return clamped
            }
            let shift = Int.bitWidth - (clamped - 1).leadingZeroBitCount
            precondition(shift < Int.bitWidth - 1, "Requested AudioBuffer capacity overflows Int")
            return 1 << shift
        }
    }
}
