import Foundation
import Testing
@testable import LabRecorderiOSFeature

@Test func xdfWriterWritesMagicAndStreamHeader() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("test_\(UUID().uuidString).xdf")
    defer { try? FileManager.default.removeItem(at: url) }

    let writer = try XDFWriter(fileURL: url)
    writer.writeStreamHeader(streamId: 1, content: "<?xml version=\"1.0\"?><info><name>Test</name><type>EEG</type></info>")
    let timestamps: [Double] = [1.0, 1.01]
    let samples: [Float] = [0.1, 0.2, 0.3, 0.4]
    try writer.writeDataChunk(streamId: 1, timestamps: timestamps, samples: samples, nChannels: 2)
    writer.writeBoundaryChunk()
    writer.writeStreamFooter(streamId: 1, content: "<?xml version=\"1.0\"?><info><sample_count>2</sample_count></info>")
    try writer.close()

    let data = try Data(contentsOf: url)
    #expect(data.starts(with: Data("XDF:".utf8)))
    #expect(data.range(of: Data("Test".utf8)) != nil)
    #expect(data.count > 64)
}

@Test func filenameTemplateTokensReplace() {
    let template = "LabRecorder_%date_%time_%hostname.xdf"
    let date = "2026-01-02"
    let time = "03-04-05"
    let host = "test-host"
    let replaced = template
        .replacingOccurrences(of: "%date", with: date)
        .replacingOccurrences(of: "%time", with: time)
        .replacingOccurrences(of: "%hostname", with: host)
    #expect(replaced == "LabRecorder_2026-01-02_03-04-05_test-host.xdf")
}

@Test func recordingFileNameExpandsDatetimeBeforeDate() {
    var components = DateComponents()
    components.calendar = Calendar(identifier: .gregorian)
    components.timeZone = TimeZone(secondsFromGMT: 0)
    components.year = 2026
    components.month = 1
    components.day = 2
    components.hour = 3
    components.minute = 4
    components.second = 5
    let date = components.date!

    let name = RecordingFileName.fileName(
        template: "%hostname_%date_%time_%datetime.xdf",
        at: date,
        hostName: "Lab Host"
    )
    #expect(name.hasPrefix("Lab_Host_2026-01-02_03-04-05_2026-01-02T03-04-05"))
    #expect(name.hasSuffix("Z.xdf"))
    #expect(!name.contains("%"))
}

@Test func recordingFileNameResolvesUnderStudyRoot() {
    var components = DateComponents()
    components.calendar = Calendar(identifier: .gregorian)
    components.timeZone = TimeZone(secondsFromGMT: 0)
    components.year = 2026
    components.month = 1
    components.day = 2
    let date = components.date!

    let path = RecordingFileName.resolvedPath(
        studyRoot: "/studies",
        template: "%date/run.xdf",
        at: date,
        hostName: "host"
    )
    #expect(path == "/studies/2026-01-02/run.xdf")
}

@Test func recordingFileNameUniquePathSuffixesReservedFile() {
    let preferred = "/tmp/LabRecorder_eeg.xdf"
    let unique = RecordingFileName.uniquePath(preferred: preferred, reserved: preferred) { _ in false }
    #expect(unique == "/tmp/LabRecorder_eeg_2.xdf")
}

@Test func recordingFileNameUniquePathSkipsExistingSuffixes() {
    let preferred = "/tmp/run.xdf"
    let taken = Set([preferred, "/tmp/run_2.xdf"])
    let unique = RecordingFileName.uniquePath(preferred: preferred, reserved: "") { taken.contains($0) }
    #expect(unique == "/tmp/run_3.xdf")
}

@Test func recordingFileStoreListsAndDeletesXDF() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lr_store_\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let nested = root.appendingPathComponent("sub", isDirectory: true)
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    let older = nested.appendingPathComponent("older.xdf")
    let newer = root.appendingPathComponent("newer.xdf")
    try Data("old".utf8).write(to: older)
    try Data("new".utf8).write(to: newer)
    try Data("skip".utf8).write(to: root.appendingPathComponent("notes.txt"))
    try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: older.path)
    try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000)], ofItemAtPath: newer.path)

    let store = RecordingFileStore(rootURL: root)
    let listed = try store.listXDFFiles()
    #expect(listed.map(\.name) == ["newer.xdf", "older.xdf"])
    #expect(listed[1].relativePath == "sub/older.xdf")

    try store.delete(listed[0])
    #expect(try store.listXDFFiles().map(\.name) == ["older.xdf"])
}

@Test func recordingFileStoreRefusesDeleteWhileRecording() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lr_store_busy_\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let fileURL = root.appendingPathComponent("live.xdf")
    try Data("xdf".utf8).write(to: fileURL)
    let store = RecordingFileStore(rootURL: root)
    let item = try store.listXDFFiles()[0]

    #expect(throws: RecordingFileStoreError.fileInUse) {
        try store.delete(item, activeRecordingPath: fileURL.path)
    }
    #expect(fm.fileExists(atPath: fileURL.path))
}

@Test func dropboxUnlinksStoredClientWhenAppKeyChangesOrLegacyTokenExists() {
    #expect(
        DropboxRecordingUploader.shouldUnlinkStoredDropboxClient(
            recordedAppKey: "release-key",
            currentAppKey: "dev-key",
            hasAuthorizedClient: true
        )
    )
    #expect(
        DropboxRecordingUploader.shouldUnlinkStoredDropboxClient(
            recordedAppKey: "release-key",
            currentAppKey: "dev-key",
            hasAuthorizedClient: false
        )
    )
    #expect(
        DropboxRecordingUploader.shouldUnlinkStoredDropboxClient(
            recordedAppKey: nil,
            currentAppKey: "dev-key",
            hasAuthorizedClient: true
        )
    )
    #expect(
        !DropboxRecordingUploader.shouldUnlinkStoredDropboxClient(
            recordedAppKey: nil,
            currentAppKey: "release-key",
            hasAuthorizedClient: false
        )
    )
    #expect(
        !DropboxRecordingUploader.shouldUnlinkStoredDropboxClient(
            recordedAppKey: "release-key",
            currentAppKey: "release-key",
            hasAuthorizedClient: true
        )
    )
}

@Test func dropboxRemotePathJoinsFolderAndFileName() {
    #expect(
        DropboxPaths.remotePath(forFileName: "run.xdf")
            == "/Databases/UnparsedData/LabRecorderStudies/sub-P001/run.xdf"
    )
    #expect(
        DropboxPaths.remotePath(forFileName: "/run.xdf", folder: "/Databases/UnparsedData/LabRecorderStudies/sub-P001/")
            == "/Databases/UnparsedData/LabRecorderStudies/sub-P001/run.xdf"
    )
}

@Test func dropboxUploadPlanningSkipsActiveRecording() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lr_dropbox_\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let live = root.appendingPathComponent("live.xdf")
    let done = root.appendingPathComponent("done.xdf")
    try Data("live".utf8).write(to: live)
    try Data("done".utf8).write(to: done)
    try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: live.path)
    try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000)], ofItemAtPath: done.path)

    let store = RecordingFileStore(rootURL: root)
    let items = try store.listXDFFiles()
    let partition = DropboxUploadPlanning.partition(items: items, activeRecordingPath: live.path)

    #expect(partition.skippedActive.map(\.name) == ["live.xdf"])
    #expect(partition.toUpload.map(\.name) == ["done.xdf"])
}

@Test func dropboxUploadPlanningUploadsAllWhenNoActivePath() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lr_dropbox_all_\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    try Data("a".utf8).write(to: root.appendingPathComponent("a.xdf"))
    let items = try RecordingFileStore(rootURL: root).listXDFFiles()
    let partition = DropboxUploadPlanning.partition(items: items, activeRecordingPath: "")
    #expect(partition.skippedActive.isEmpty)
    #expect(partition.toUpload.count == 1)
}

@Test func dropboxShouldAttemptAutoUploadGatesOnFlagAndAuth() {
    #expect(
        DropboxUploadPlanning.shouldAttemptAutoUpload(
            enabled: true,
            finishedPath: "/tmp/run.xdf",
            isConfigured: true,
            isAuthorized: true,
            isUploading: false
        )
    )
    #expect(
        !DropboxUploadPlanning.shouldAttemptAutoUpload(
            enabled: false,
            finishedPath: "/tmp/run.xdf",
            isConfigured: true,
            isAuthorized: true,
            isUploading: false
        )
    )
    #expect(
        !DropboxUploadPlanning.shouldAttemptAutoUpload(
            enabled: true,
            finishedPath: "",
            isConfigured: true,
            isAuthorized: true,
            isUploading: false
        )
    )
    #expect(
        !DropboxUploadPlanning.shouldAttemptAutoUpload(
            enabled: true,
            finishedPath: "/tmp/run.xdf",
            isConfigured: true,
            isAuthorized: false,
            isUploading: false
        )
    )
    #expect(
        !DropboxUploadPlanning.shouldAttemptAutoUpload(
            enabled: true,
            finishedPath: "/tmp/run.xdf",
            isConfigured: true,
            isAuthorized: true,
            isUploading: true
        )
    )
}

@Test func recordingFileItemFromFileURLReadsSize() throws {
    let fm = FileManager.default
    let url = fm.temporaryDirectory.appendingPathComponent("lr_item_\(UUID().uuidString).xdf")
    let payload = Data("xdf-bytes".utf8)
    try payload.write(to: url)
    defer { try? fm.removeItem(at: url) }

    let item = try RecordingFileItem.fromFileURL(url)
    #expect(item.name == url.lastPathComponent)
    #expect(item.sizeBytes == Int64(payload.count))
}

@Test func xdfStreamFooterXMLMatchesDesktopShape() {
    var snapshot = XDFStreamFooterSnapshot()
    snapshot.observe(timestamps: [])
    #expect(snapshot == XDFStreamFooterSnapshot())

    snapshot.observe(timestamps: [1.5, 0, 2.25])
    snapshot.observe(timestamps: [3])
    #expect(snapshot.firstTimestamp == 1.5)
    #expect(snapshot.lastTimestamp == 3)
    #expect(snapshot.sampleCount == 4)
    #expect(
        xdfStreamFooterXML(snapshot)
            == "<?xml version=\"1.0\"?><info><first_timestamp>1.5</first_timestamp><last_timestamp>3</last_timestamp><sample_count>4</sample_count><clock_offsets></clock_offsets></info>"
    )
}

@Test func recoveryCheckpointPublishesFinalizedCopy() throws {
    let fixture = try RecoveryCheckpointFixture()
    defer { fixture.cleanup() }

    let published = XDFRecoveryCheckpoint.publish(
        liveFileURL: fixture.liveURL,
        footers: [1: XDFStreamFooterSnapshot(firstTimestamp: 1.5, lastTimestamp: 2.25, sampleCount: 2)]
    )
    #expect(published)

    let live = try Data(contentsOf: fixture.liveURL)
    let recovery = try Data(contentsOf: fixture.recoveryURL)
    #expect(live.starts(with: Data("XDF:".utf8)))
    #expect(recovery.starts(with: live))
    #expect(live.range(of: Data("<sample_count>".utf8)) == nil)
    #expect(recovery.range(of: Data("<sample_count>2</sample_count>".utf8)) != nil)
    #expect(recovery.range(of: Data("RecoveryProbe".utf8)) != nil)

    let partials = try FileManager.default.contentsOfDirectory(
        at: fixture.recoveryURL.deletingLastPathComponent(),
        includingPropertiesForKeys: nil
    ).filter { $0.lastPathComponent.hasSuffix(".partial") }
    #expect(partials.isEmpty)
}

@Test func recoveryCheckpointFailureLeavesLiveFile() throws {
    let fixture = try RecoveryCheckpointFixture()
    defer { fixture.cleanup() }
    let before = try Data(contentsOf: fixture.liveURL)
    try Data("not-a-directory".utf8).write(to: fixture.liveURL.deletingLastPathComponent().appendingPathComponent("Recovery"))

    let published = XDFRecoveryCheckpoint.publish(
        liveFileURL: fixture.liveURL,
        footers: [1: XDFStreamFooterSnapshot(sampleCount: 2)]
    )

    #expect(!published)
    #expect(try Data(contentsOf: fixture.liveURL) == before)
}

@Test func recoveryCheckpointRemovalLeavesLiveFile() throws {
    let fixture = try RecoveryCheckpointFixture()
    defer { fixture.cleanup() }
    #expect(
        XDFRecoveryCheckpoint.publish(
            liveFileURL: fixture.liveURL,
            footers: [1: XDFStreamFooterSnapshot(firstTimestamp: 1, lastTimestamp: 2, sampleCount: 2)]
        )
    )

    XDFRecoveryCheckpoint.removePublishedCopy(forLiveFile: fixture.liveURL)

    #expect(!FileManager.default.fileExists(atPath: fixture.recoveryURL.path))
    #expect(FileManager.default.fileExists(atPath: fixture.liveURL.path))
    #expect(try Data(contentsOf: fixture.liveURL).starts(with: Data("XDF:".utf8)))
}

private struct RecoveryCheckpointFixture {
    let directory: URL
    let liveURL: URL
    let writer: XDFWriter

    var recoveryURL: URL {
        XDFRecoveryCheckpoint.publishedURL(forLiveFile: liveURL)
    }

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lr_recovery_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        liveURL = directory.appendingPathComponent("run.xdf")
        let opened = try XDFWriter(fileURL: liveURL)
        opened.writeStreamHeader(
            streamId: 1,
            content: "<?xml version=\"1.0\"?><info><name>RecoveryProbe</name></info>"
        )
        try opened.writeDataChunk(
            streamId: 1,
            timestamps: [1.5, 2.25],
            samples: [Float(0.1), Float(0.2)],
            nChannels: 1
        )
        try opened.synchronize()
        writer = opened
    }

    func cleanup() {
        try? writer.close()
        try? FileManager.default.removeItem(at: directory)
    }
}
