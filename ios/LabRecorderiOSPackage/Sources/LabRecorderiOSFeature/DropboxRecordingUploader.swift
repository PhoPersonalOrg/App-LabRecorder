import Foundation
import UIKit
@preconcurrency import SwiftyDropbox

/// Result of uploading one local recording to Dropbox.
public struct DropboxFileUploadResult: Equatable, Sendable {
    public let localName: String
    public let remotePath: String?
    public let errorDescription: String?

    public var succeeded: Bool { errorDescription == nil }

    public init(localName: String, remotePath: String?, errorDescription: String?) {
        self.localName = localName
        self.remotePath = remotePath
        self.errorDescription = errorDescription
    }
}

/// Aggregated outcome for an Upload-all run.
public struct DropboxUploadAllSummary: Equatable, Sendable {
    public let uploaded: [DropboxFileUploadResult]
    public let failed: [DropboxFileUploadResult]
    public let skippedActiveCount: Int

    public var alertMessage: String {
        var lines: [String] = []
        lines.append("Uploaded \(uploaded.count) of \(uploaded.count + failed.count).")
        if skippedActiveCount > 0 {
            lines.append("Skipped \(skippedActiveCount) in-progress recording(s).")
        }
        if !failed.isEmpty {
            let detail = failed.prefix(3).map { item in
                "\(item.localName): \(item.errorDescription ?? "failed")"
            }.joined(separator: "\n")
            lines.append(detail)
            if failed.count > 3 {
                lines.append("…and \(failed.count - 3) more.")
            }
        }
        return lines.joined(separator: "\n")
    }
}

public enum DropboxRecordingUploaderError: Error, Equatable, Sendable {
    case notConfigured
    case notAuthorized
    case missingAppKey
}

/// OAuth + batch upload of local `.xdf` files. Never overwrites remote files (`mode: .add`, `autorename: true`).
@Observable
@MainActor
public final class DropboxRecordingUploader {
    public private(set) var isUploading = false
    public private(set) var lastSummary: DropboxUploadAllSummary?
    public private(set) var lastErrorMessage: String?

    /// When true, the next successful OAuth redirect will run the pending upload.
    private var pendingItems: [RecordingFileItem]?
    private var pendingActiveRecordingPath = ""

    /// Dropbox rejects single `files/upload` above this size; use upload sessions instead.
    private static let maxSimpleUploadBytes: Int64 = 150 * 1024 * 1024
    private static let sessionChunkBytes = 8 * 1024 * 1024

    public init() {}

    public var isAuthorized: Bool {
        DropboxClientsManager.authorizedClient != nil
    }

    private static var didSetup = false
    private static let placeholderAppKey = "YOUR_APP_KEY"
    /// Last Dropbox app key this install used for OAuth. Separate from the keychain token.
    private static let recordedAppKeyDefaultsKey = "DropboxAppKeyUsedForAuth"

    /// Drops a stored client when it was minted for a different Dropbox app.
    /// No recorded key plus an existing client is the Dev install that signed in
    /// while both builds still shared the Release app key.
    nonisolated static func shouldUnlinkStoredDropboxClient(
        recordedAppKey: String?,
        currentAppKey: String,
        hasAuthorizedClient: Bool
    ) -> Bool {
        if let recordedAppKey {
            return recordedAppKey != currentAppKey
        }
        return hasAuthorizedClient
    }

    /// App key from Info.plist (`Dropbox.xcconfig` → `DROPBOX_APP_KEY`).
    public static var configuredAppKey: String? {
        let key = (Bundle.main.object(forInfoDictionaryKey: "DropboxAppKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty, key != placeholderAppKey else { return nil }
        return key
    }

    /// Call once at app launch before any auth/upload. No-ops until a real Dropbox app key is set.
    public static func setupFromInfoPlist() {
        guard !didSetup else { return }
        guard let key = configuredAppKey else { return }
        let recorded = UserDefaults.standard.string(forKey: recordedAppKeyDefaultsKey)
        DropboxClientsManager.setupWithAppKey(key)
        if shouldUnlinkStoredDropboxClient(
            recordedAppKey: recorded,
            currentAppKey: key,
            hasAuthorizedClient: DropboxClientsManager.authorizedClient != nil
        ) {
            DropboxClientsManager.unlinkClients()
        }
        UserDefaults.standard.set(key, forKey: recordedAppKeyDefaultsKey)
        didSetup = true
    }

    /// Ensures the SDK is initialized; returns an error message if the app key is missing.
    @discardableResult
    public static func ensureConfigured() -> String? {
        setupFromInfoPlist()
        if configuredAppKey == nil {
            return "Set DROPBOX_APP_KEY in ios/Config/Dropbox.xcconfig (Dropbox App Console → App key)."
        }
        return nil
    }

    public func beginAuthorization() {
        lastErrorMessage = nil
        if let configError = Self.ensureConfigured() {
            lastErrorMessage = configError
            return
        }
        let scopes = ["files.content.write", "files.content.read", "account_info.read"]
        let scopeRequest = ScopeRequest(scopeType: .user, scopes: scopes, includeGrantedScopes: false)
        DropboxClientsManager.authorizeFromControllerV2(
            UIApplication.shared,
            controller: nil,
            loadingStatusDelegate: nil,
            openURL: { url in
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            },
            scopeRequest: scopeRequest
        )
    }

    /// Handles `db-<APP_KEY>://` redirects; resumes a pending Upload-all after success.
    @discardableResult
    public func handleRedirectURL(_ url: URL) -> Bool {
        guard Self.didSetup else { return false }
        return DropboxClientsManager.handleRedirectURL(url, includeBackgroundClient: false) { [weak self] oauthResult in
            Task { @MainActor in
                guard let self else { return }
                guard let oauthResult else { return }
                switch oauthResult {
                case .success:
                    if let items = self.pendingItems {
                        self.pendingItems = nil
                        let active = self.pendingActiveRecordingPath
                        self.pendingActiveRecordingPath = ""
                        await self.uploadAll(items: items, activeRecordingPath: active)
                    }
                case .cancel:
                    self.pendingItems = nil
                    self.pendingActiveRecordingPath = ""
                    self.lastErrorMessage = "Dropbox sign-in was cancelled."
                case .error(_, let description):
                    self.pendingItems = nil
                    self.pendingActiveRecordingPath = ""
                    self.lastErrorMessage = description ?? "Dropbox sign-in failed."
                }
            }
        }
    }

    /// Starts OAuth if needed, then uploads all listed recordings (skipping the active file).
    public func requestUploadAll(items: [RecordingFileItem], activeRecordingPath: String) {
        lastErrorMessage = nil
        lastSummary = nil
        guard !items.isEmpty else {
            lastErrorMessage = "No recordings to upload."
            return
        }
        if let configError = Self.ensureConfigured() {
            lastErrorMessage = configError
            return
        }
        if isAuthorized {
            Task { await uploadAll(items: items, activeRecordingPath: activeRecordingPath) }
            return
        }
        pendingItems = items
        pendingActiveRecordingPath = activeRecordingPath
        beginAuthorization()
    }

    /// Silent single-file upload after stop. Never starts OAuth; no-ops if not ready.
    public func tryAutoUpload(fileURL: URL) {
        let configured = Self.ensureConfigured() == nil
        guard DropboxUploadPlanning.shouldAttemptAutoUpload(
            enabled: true,
            finishedPath: fileURL.path,
            isConfigured: configured,
            isAuthorized: isAuthorized,
            isUploading: isUploading
        ) else {
            return
        }
        guard let item = try? RecordingFileItem.fromFileURL(fileURL) else { return }
        Task { await uploadAll(items: [item], activeRecordingPath: "") }
    }

    public func uploadAll(
        items: [RecordingFileItem],
        activeRecordingPath: String
    ) async {
        guard !isUploading else { return }
        guard let client = DropboxClientsManager.authorizedClient else {
            lastErrorMessage = "Not signed in to Dropbox."
            return
        }

        isUploading = true
        defer { isUploading = false }

        let partition = DropboxUploadPlanning.partition(
            items: items,
            activeRecordingPath: activeRecordingPath
        )
        var uploaded: [DropboxFileUploadResult] = []
        var failed: [DropboxFileUploadResult] = []

        for item in partition.toUpload {
            let remote = DropboxPaths.remotePath(forFileName: item.name)
            do {
                let metadata = try await uploadFile(client: client, localURL: item.url, remotePath: remote, sizeBytes: item.sizeBytes)
                uploaded.append(
                    DropboxFileUploadResult(
                        localName: item.name,
                        remotePath: metadata.pathDisplay ?? metadata.pathLower ?? remote,
                        errorDescription: nil
                    )
                )
            } catch {
                failed.append(
                    DropboxFileUploadResult(
                        localName: item.name,
                        remotePath: nil,
                        errorDescription: error.localizedDescription
                    )
                )
            }
        }

        let summary = DropboxUploadAllSummary(
            uploaded: uploaded,
            failed: failed,
            skippedActiveCount: partition.skippedActive.count
        )
        lastSummary = summary
    }

    private func uploadFile(
        client: DropboxClient,
        localURL: URL,
        remotePath: String,
        sizeBytes: Int64
    ) async throws -> Files.FileMetadata {
        if sizeBytes <= Self.maxSimpleUploadBytes {
            return try await client.files.upload(
                path: remotePath,
                mode: .add,
                autorename: true,
                input: localURL
            ).response()
        }
        return try await uploadViaSession(
            client: client,
            localURL: localURL,
            remotePath: remotePath,
            sizeBytes: sizeBytes
        )
    }

    private func uploadViaSession(
        client: DropboxClient,
        localURL: URL,
        remotePath: String,
        sizeBytes: Int64
    ) async throws -> Files.FileMetadata {
        let handle = try FileHandle(forReadingFrom: localURL)
        defer { try? handle.close() }

        let firstChunk = try readChunk(from: handle, maxLength: Self.sessionChunkBytes)
        let start = try await client.files.uploadSessionStart(input: firstChunk).response()
        var offset = UInt64(firstChunk.count)
        let sessionId = start.sessionId

        while offset < UInt64(sizeBytes) {
            let remaining = Int(UInt64(sizeBytes) - offset)
            let isLast = remaining <= Self.sessionChunkBytes
            let chunk = try readChunk(from: handle, maxLength: min(Self.sessionChunkBytes, remaining))
            if chunk.isEmpty { break }

            let cursor = Files.UploadSessionCursor(sessionId: sessionId, offset: offset)
            if isLast {
                let commit = Files.CommitInfo(path: remotePath, mode: .add, autorename: true)
                return try await client.files.uploadSessionFinish(
                    cursor: cursor,
                    commit: commit,
                    input: chunk
                ).response()
            } else {
                _ = try await client.files.uploadSessionAppendV2(
                    cursor: cursor,
                    close: false,
                    input: chunk
                ).response()
                offset += UInt64(chunk.count)
            }
        }

        // File exactly filled by start (or empty after start): finish with empty payload.
        let cursor = Files.UploadSessionCursor(sessionId: sessionId, offset: offset)
        let commit = Files.CommitInfo(path: remotePath, mode: .add, autorename: true)
        return try await client.files.uploadSessionFinish(
            cursor: cursor,
            commit: commit,
            input: Data()
        ).response()
    }

    private func readChunk(from handle: FileHandle, maxLength: Int) throws -> Data {
        guard let data = try handle.read(upToCount: maxLength) else { return Data() }
        return data
    }
}
