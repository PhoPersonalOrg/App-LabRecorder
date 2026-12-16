import Darwin
import Foundation
import os

struct XDFRecoveryCheckpointError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// A clone of the live file, not yet finalized. Footers are appended after the write lock is released.
struct XDFRecoverySnapshot: Sendable {
    let tempURL: URL
    let destinationURL: URL
}

/// Publishes a closed XDF by cloning the live file on the same APFS volume and appending stream footers to the clone.
enum XDFRecoveryCheckpoint {
    private static let logger = Logger(subsystem: "LabRecorder", category: "XDFRecovery")

    static func publishedURL(forLiveFile liveFileURL: URL) -> URL {
        liveFileURL
            .deletingLastPathComponent()
            .appendingPathComponent("Recovery", isDirectory: true)
            .appendingPathComponent(liveFileURL.lastPathComponent)
    }

    /// Clones `liveFileURL` to a `.partial` file in `Recovery`. Call only at a chunk boundary, after the live file is synchronized.
    static func beginSnapshot(liveFileURL: URL) throws -> XDFRecoverySnapshot {
        let destination = publishedURL(forLiveFile: liveFileURL)
        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temp = directory.appendingPathComponent(liveFileURL.lastPathComponent + ".partial")
        if FileManager.default.fileExists(atPath: temp.path) {
            try FileManager.default.removeItem(at: temp)
        }
        if let reason = cloneFile(from: liveFileURL, to: temp) {
            throw XDFRecoveryCheckpointError(message: reason)
        }
        return XDFRecoverySnapshot(tempURL: temp, destinationURL: destination)
    }

    /// Appends footers to the clone and atomically replaces any previous recovery file. Discards the temp on failure.
    static func finishSnapshot(_ snapshot: XDFRecoverySnapshot, footers: [StreamId: XDFStreamFooterSnapshot]) throws {
        let writer: XDFWriter
        do {
            writer = try XDFWriter(appendingTo: snapshot.tempURL)
        } catch {
            discardSnapshot(snapshot)
            throw error
        }
        do {
            for streamId in footers.keys.sorted() {
                guard let footer = footers[streamId] else { continue }
                writer.writeStreamFooter(streamId: streamId, content: xdfStreamFooterXML(footer))
            }
            try writer.synchronize()
            try writer.close()
            let fileManager = FileManager.default
            if fileManager.fileExists(atPath: snapshot.destinationURL.path) {
                _ = try fileManager.replaceItemAt(snapshot.destinationURL, withItemAt: snapshot.tempURL)
            } else {
                try fileManager.moveItem(at: snapshot.tempURL, to: snapshot.destinationURL)
            }
        } catch {
            try? writer.close()
            discardSnapshot(snapshot)
            throw error
        }
    }

    static func discardSnapshot(_ snapshot: XDFRecoverySnapshot) {
        try? FileManager.default.removeItem(at: snapshot.tempURL)
    }

    /// Clones, finalizes, and publishes. Returns false on failure and leaves the live file in place. Never copies the file byte-for-byte.
    static func publish(liveFileURL: URL, footers: [StreamId: XDFStreamFooterSnapshot]) -> Bool {
        do {
            let snapshot = try beginSnapshot(liveFileURL: liveFileURL)
            try finishSnapshot(snapshot, footers: footers)
            return true
        } catch {
            logger.error("Recovery checkpoint failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    static func removePublishedCopy(forLiveFile liveFileURL: URL) {
        let url = publishedURL(forLiveFile: liveFileURL)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            logger.error("Could not remove recovery file: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// `nil` on success. A string reason when `clonefile` fails. No byte-copy fallback.
    private static func cloneFile(from source: URL, to destination: URL) -> String? {
        source.withUnsafeFileSystemRepresentation { sourcePath in
            guard let sourcePath else { return "bad source path" }
            return destination.withUnsafeFileSystemRepresentation { destinationPath in
                guard let destinationPath else { return "bad destination path" }
                if clonefile(sourcePath, destinationPath, 0) == 0 { return nil }
                return Self.cloneErrorDescription(errno)
            }
        }
    }

    private static func cloneErrorDescription(_ errorNumber: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        let result = strerror_r(errorNumber, &buffer, buffer.count)
        if result == 0 {
            let end = buffer.firstIndex(of: 0) ?? buffer.endIndex
            let bytes = buffer[..<end].map { UInt8(bitPattern: $0) }
            return String(decoding: bytes, as: UTF8.self)
        }
        return "clonefile failed (\(errorNumber))"
    }
}
