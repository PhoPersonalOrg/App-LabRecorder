import Foundation
import os

/// Coordinates multi-stream LSL recording into a single XDF file: headers phase, streaming phase, boundary chunks, then footers.
public final class RecordingEngine: @unchecked Sendable {
    public static let boundaryInterval: TimeInterval = 10.0
    public static let chunkPollInterval: TimeInterval = 0.5
    /// How often a recovery checkpoint is published while that setting is on for this recording.
    public static let checkpointInterval: TimeInterval = 60.0

    private static let checkpointLogger = Logger(subsystem: "LabRecorder", category: "XDFRecovery")
    private static let placeholderFooter = "<?xml version=\"1.0\"?><info><first_timestamp>0</first_timestamp><last_timestamp>0</last_timestamp><sample_count>0</sample_count><clock_offsets></clock_offsets></info>"

    private let filePath: String
    private let streamInfos: [LSLStreamInfo]
    private let recoveryCheckpointing: Bool
    private var writer: XDFWriter?
    private var streamIds: [String: StreamId] = [:]
    /// Touched only on `writeQueue`.
    private var footerStats: [StreamId: XDFStreamFooterSnapshot] = [:]
    private let writeQueue = DispatchQueue(label: "RecordingEngine.write")
    private let checkpointQueue = DispatchQueue(label: "RecordingEngine.checkpoint")
    private var boundaryTask: Task<Void, Never>?
    private var streamTasks: [Task<Void, Never>] = []
    private var checkpointTask: Task<Void, Never>?
    private let lock = NSLock()
    private var _stopped = false
    private var _acceptsCheckpoints = false

    public init(filePath: String, streamInfos: [LSLStreamInfo], recoveryCheckpointing: Bool = false) {
        self.filePath = filePath
        self.streamInfos = streamInfos
        self.recoveryCheckpointing = recoveryCheckpointing
    }

    /// Start recording: create file, open inlets, write stream headers, then pull samples until stop.
    public func start() async throws {
        stopped = false
        let w = try XDFWriter(filePath: filePath)
        writer = w
        var nextStreamId: StreamId = 1
        for info in streamInfos {
            streamIds[Self.streamKey(for: info)] = nextStreamId
            nextStreamId += 1
        }

        // Open inlets first so we can write full stream headers (with extended description).
        var opened: [(info: LSLStreamInfo, inlet: LSLInlet)] = []
        for info in streamInfos {
            let inlet = LSLInlet(streamInfo: info)
            try await inlet.openStream()
            opened.append((inlet.streamInfo, inlet))
            let key = Self.streamKey(for: info)
            guard let streamId = streamIds[key] else { continue }
            w.writeStreamHeader(streamId: streamId, content: inlet.streamInfo.asXml)
        }

        streamTasks = opened.map { pair in
            Task {
                await self.recordOpenedStream(info: pair.info, inlet: pair.inlet)
            }
        }
        boundaryTask = Task {
            await runBoundaryLoop()
        }
        if recoveryCheckpointing {
            acceptsCheckpoints = true
            startRecoveryCheckpointLoop()
        }
    }

    /// Stop recording: signal stop, wait for stream tasks, write footers, close file.
    public func stop() async {
        endRecording()
        for t in streamTasks {
            t.cancel()
        }
        for t in streamTasks {
            _ = await t.result
        }
        streamTasks = []
        boundaryTask?.cancel()
        _ = await boundaryTask?.result
        boundaryTask = nil
        if recoveryCheckpointing {
            checkpointTask?.cancel()
            _ = await checkpointTask?.value
            checkpointTask = nil
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                checkpointQueue.async {
                    continuation.resume()
                }
            }
        }
        guard let w = writer else { return }
        if recoveryCheckpointing {
            let footers: [(StreamId, String)] = writeQueue.sync {
                self.streamInfos.compactMap { info in
                    let key = Self.streamKey(for: info)
                    guard let streamId = self.streamIds[key] else { return nil }
                    let snapshot = self.footerStats[streamId] ?? XDFStreamFooterSnapshot()
                    return (streamId, xdfStreamFooterXML(snapshot))
                }
            }
            for (streamId, xml) in footers {
                w.writeStreamFooter(streamId: streamId, content: xml)
            }
            do {
                try w.close()
                writer = nil
                XDFRecoveryCheckpoint.removePublishedCopy(forLiveFile: URL(fileURLWithPath: filePath))
            } catch {
                writer = nil
                Self.checkpointLogger.error("Closing the recording failed; recovery file kept: \(error.localizedDescription, privacy: .public)")
            }
        } else {
            for info in streamInfos {
                guard let streamId = streamIds[Self.streamKey(for: info)] else { continue }
                w.writeStreamFooter(streamId: streamId, content: Self.placeholderFooter)
            }
            try? w.close()
            writer = nil
        }
    }

    /// Queues one checkpoint and returns immediately. No-op when this recording was started with checkpointing off.
    func checkpointIfEnabled() {
        guard recoveryCheckpointing else { return }
        checkpointQueue.async { [weak self] in
            guard let self, self.acceptsCheckpoints, !self.stopped else { return }
            self.performCheckpointOnQueue()
        }
    }

    private func recordOpenedStream(info: LSLStreamInfo, inlet: LSLInlet) async {
        defer { inlet.close() }
        let key = Self.streamKey(for: info)
        guard let streamId = streamIds[key] else { return }
        let nChannels = info.channelCount
        while !stopped && !Task.isCancelled {
            guard let chunk = await inlet.pullChunk(maxSamples: 100, timeout: Self.chunkPollInterval) else {
                try? await Task.sleep(nanoseconds: 50_000_000)
                continue
            }
            writeQueue.sync {
                guard let writer = self.writer else { return }
                switch chunk {
                case .float32(let timestamps, let samples):
                    try? writer.writeDataChunk(streamId: streamId, timestamps: timestamps, samples: samples, nChannels: nChannels)
                    if self.recoveryCheckpointing {
                        self.noteWrittenChunk(streamId: streamId, timestamps: timestamps, sampleCount: samples.count, nChannels: nChannels)
                    }
                case .double64(let timestamps, let samples):
                    try? writer.writeDataChunk(streamId: streamId, timestamps: timestamps, samples: samples, nChannels: nChannels)
                    if self.recoveryCheckpointing {
                        self.noteWrittenChunk(streamId: streamId, timestamps: timestamps, sampleCount: samples.count, nChannels: nChannels)
                    }
                case .int32(let timestamps, let samples):
                    try? writer.writeDataChunk(streamId: streamId, timestamps: timestamps, samples: samples, nChannels: nChannels)
                    if self.recoveryCheckpointing {
                        self.noteWrittenChunk(streamId: streamId, timestamps: timestamps, sampleCount: samples.count, nChannels: nChannels)
                    }
                case .int16(let timestamps, let samples):
                    try? writer.writeDataChunk(streamId: streamId, timestamps: timestamps, samples: samples, nChannels: nChannels)
                    if self.recoveryCheckpointing {
                        self.noteWrittenChunk(streamId: streamId, timestamps: timestamps, sampleCount: samples.count, nChannels: nChannels)
                    }
                case .int8(let timestamps, let samples):
                    try? writer.writeDataChunk(streamId: streamId, timestamps: timestamps, samples: samples, nChannels: nChannels)
                    if self.recoveryCheckpointing {
                        self.noteWrittenChunk(streamId: streamId, timestamps: timestamps, sampleCount: samples.count, nChannels: nChannels)
                    }
                case .string:
                    break
                }
            }
        }
    }

    deinit {
        checkpointTask?.cancel()
    }

    private var stopped: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _stopped }
        set { lock.lock(); _stopped = newValue; lock.unlock() }
    }

    private var acceptsCheckpoints: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _acceptsCheckpoints }
        set { lock.lock(); _acceptsCheckpoints = newValue; lock.unlock() }
    }

    private func endRecording() {
        lock.lock()
        _stopped = true
        _acceptsCheckpoints = false
        lock.unlock()
    }

    private static func streamKey(for info: LSLStreamInfo) -> String {
        "\(info.name)|\(info.hostname)|\(info.sourceId)"
    }

    /// Caller must be on `writeQueue`.
    private func noteWrittenChunk(streamId: StreamId, timestamps: [Double], sampleCount: Int, nChannels: UInt32) {
        guard nChannels > 0, !timestamps.isEmpty, sampleCount == timestamps.count * Int(nChannels) else { return }
        var snapshot = footerStats[streamId] ?? XDFStreamFooterSnapshot()
        snapshot.observe(timestamps: timestamps)
        footerStats[streamId] = snapshot
    }

    private func startRecoveryCheckpointLoop() {
        let intervalNanos = UInt64(Self.checkpointInterval * 1_000_000_000)
        checkpointTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: intervalNanos)
                } catch {
                    break
                }
                guard let self, !Task.isCancelled else { break }
                await self.runCheckpoint()
            }
        }
    }

    private func runCheckpoint() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.checkpointQueue.async { [weak self] in
                self?.performCheckpointOnQueue()
                continuation.resume()
            }
        }
    }

    /// Runs on `checkpointQueue`. `fsync` and `clonefile` hold `writeQueue`; footer bytes are written on the clone only.
    private func performCheckpointOnQueue() {
        guard acceptsCheckpoints, !stopped else { return }
        let prepared: (XDFRecoverySnapshot, [StreamId: XDFStreamFooterSnapshot])? = writeQueue.sync {
            guard self.acceptsCheckpoints, !self.stopped, let writer = self.writer else { return nil }
            do {
                try writer.synchronize()
                var stats = self.footerStats
                for id in self.streamIds.values where stats[id] == nil {
                    stats[id] = XDFStreamFooterSnapshot()
                }
                let snapshot = try XDFRecoveryCheckpoint.beginSnapshot(
                    liveFileURL: URL(fileURLWithPath: self.filePath)
                )
                return (snapshot, stats)
            } catch {
                Self.checkpointLogger.error("Recovery checkpoint snapshot failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        guard let prepared else { return }
        do {
            try XDFRecoveryCheckpoint.finishSnapshot(prepared.0, footers: prepared.1)
        } catch {
            Self.checkpointLogger.error("Recovery checkpoint finalize failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func runBoundaryLoop() async {
        while !stopped && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(Self.boundaryInterval * 1_000_000_000))
            guard !stopped, !Task.isCancelled else { break }
            writeQueue.sync {
                self.writer?.writeBoundaryChunk()
            }
        }
    }
}
