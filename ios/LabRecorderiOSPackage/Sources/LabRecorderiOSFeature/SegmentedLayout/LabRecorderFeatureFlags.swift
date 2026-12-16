import Foundation

/// Gates UI for features that exist in the desktop LabRecorder / Stitch mock
/// but are not yet wired on iOS. Flip to `true` when the feature ships.
enum LabRecorderFeatureFlags {
    /// BIDS template, participant/session/task/modality, run counter.
    static let bidsMetadata = false
    /// TCP/LSL remote control server (RCS) and port badges.
    static let rcsRemote = false
    /// Document picker / browse for study root.
    static let browseStudyRoot = false
    /// Header Settings and Help actions.
    static let settingsAndHelp = false
    /// Disk free-space chip on the study root row.
    static let freeSpaceLabel = false
    /// Cumulative "logged" duration next to the status pill.
    static let loggedDuration = false
}
