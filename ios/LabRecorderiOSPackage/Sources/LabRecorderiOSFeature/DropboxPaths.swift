import Foundation

/// Remote Dropbox destinations for LabRecorder recordings.
public enum DropboxPaths: Sendable {
    /// Matches desktop `LabRecorder.cfg` StudyRoot under Dropbox (root, not App Folder).
    public static let defaultRemoteFolder = "/Databases/UnparsedData/LabRecorderStudies/sub-P001"

    /// Builds `/folder/filename.xdf` without duplicate slashes.
    public static func remotePath(
        forFileName fileName: String,
        folder: String = defaultRemoteFolder
    ) -> String {
        let trimmedFolder = folder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let trimmedName = fileName.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return "/\(trimmedFolder)/\(trimmedName)"
    }
}

/// Pure helpers for planning an upload batch (no network).
public enum DropboxUploadPlanning: Sendable {
    public struct Partition: Equatable, Sendable {
        public let toUpload: [RecordingFileItem]
        public let skippedActive: [RecordingFileItem]

        public init(toUpload: [RecordingFileItem], skippedActive: [RecordingFileItem]) {
            self.toUpload = toUpload
            self.skippedActive = skippedActive
        }
    }

    /// Splits items into uploadable vs currently-recording (must not upload mid-write).
    public static func partition(
        items: [RecordingFileItem],
        activeRecordingPath: String
    ) -> Partition {
        guard !activeRecordingPath.isEmpty else {
            return Partition(toUpload: items, skippedActive: [])
        }
        let active = (activeRecordingPath as NSString).standardizingPath
        var toUpload: [RecordingFileItem] = []
        var skipped: [RecordingFileItem] = []
        for item in items {
            if item.url.standardizedFileURL.path == active {
                skipped.append(item)
            } else {
                toUpload.append(item)
            }
        }
        return Partition(toUpload: toUpload, skippedActive: skipped)
    }

    /// Whether a post-stop auto-upload should attempt network work (no OAuth).
    public static func shouldAttemptAutoUpload(
        enabled: Bool,
        finishedPath: String,
        isConfigured: Bool,
        isAuthorized: Bool,
        isUploading: Bool
    ) -> Bool {
        guard enabled else { return false }
        guard !finishedPath.isEmpty else { return false }
        guard isConfigured, isAuthorized, !isUploading else { return false }
        return true
    }
}
