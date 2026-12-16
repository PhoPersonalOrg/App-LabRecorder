import Foundation

/// Timestamps and sample count for one stream, used to build a StreamFooter chunk.
struct XDFStreamFooterSnapshot: Equatable, Sendable {
    var firstTimestamp: Double
    var lastTimestamp: Double
    var sampleCount: UInt64

    init(firstTimestamp: Double = 0, lastTimestamp: Double = 0, sampleCount: UInt64 = 0) {
        self.firstTimestamp = firstTimestamp
        self.lastTimestamp = lastTimestamp
        self.sampleCount = sampleCount
    }

    /// Records a chunk that was actually written. A timestamp of 0 is a deduced stamp and does not move `lastTimestamp`.
    mutating func observe(timestamps: [Double]) {
        guard !timestamps.isEmpty else { return }
        if sampleCount == 0 {
            firstTimestamp = timestamps[0]
        }
        sampleCount += UInt64(timestamps.count)
        if let lastNonZero = timestamps.last(where: { $0 != 0 }) {
            lastTimestamp = lastNonZero
        }
    }
}

/// Desktop LabRecorder footer shape: 16 significant digits, empty clock-offset list.
func xdfStreamFooterXML(_ snapshot: XDFStreamFooterSnapshot) -> String {
    let first = xdfFooterTimestamp(snapshot.firstTimestamp)
    let last = xdfFooterTimestamp(snapshot.lastTimestamp)
    return "<?xml version=\"1.0\"?><info><first_timestamp>\(first)</first_timestamp><last_timestamp>\(last)</last_timestamp><sample_count>\(snapshot.sampleCount)</sample_count><clock_offsets></clock_offsets></info>"
}

/// `iostream` defaultfloat with `precision(16)`, independent of the device locale.
func xdfFooterTimestamp(_ value: Double) -> String {
    String(format: "%.16g", locale: Locale(identifier: "en_US_POSIX"), value)
}
