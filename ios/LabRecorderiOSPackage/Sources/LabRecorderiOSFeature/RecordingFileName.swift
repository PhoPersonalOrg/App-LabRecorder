import Foundation

/// Expands LabRecorder file-name templates and avoids clobbering an existing or just-closed file.
enum RecordingFileName {
    static func resolvedPath(
        studyRoot: String,
        template: String,
        at date: Date,
        hostName: String
    ) -> String {
        let name = fileName(template: template, at: date, hostName: hostName)
        return (studyRoot as NSString).appendingPathComponent(name)
    }

    /// Replaces `%datetime`, then `%date`, `%time`, and `%hostname`.
    /// `%datetime` must be expanded first so it is not partially rewritten by `%date`.
    static func fileName(template: String, at date: Date, hostName: String) -> String {
        template
            .replacingOccurrences(of: "%datetime", with: iso8601FilenameSafe(date))
            .replacingOccurrences(of: "%date", with: dateToken(date))
            .replacingOccurrences(of: "%time", with: timeToken(date))
            .replacingOccurrences(of: "%hostname", with: sanitizedHostName(hostName))
    }

    /// Returns `preferred` unless it is reserved or already on disk.
    /// Collisions become `name_2.ext`, `name_3.ext`, and so on.
    static func uniquePath(
        preferred: String,
        reserved: String = "",
        exists: (String) -> Bool
    ) -> String {
        func taken(_ path: String) -> Bool {
            if !reserved.isEmpty, path == reserved { return true }
            return exists(path)
        }
        if !taken(preferred) { return preferred }

        let ext = (preferred as NSString).pathExtension
        let base = (preferred as NSString).deletingPathExtension
        var suffix = 2
        while suffix < 10_000 {
            let candidate = ext.isEmpty ? "\(base)_\(suffix)" : "\(base)_\(suffix).\(ext)"
            if !taken(candidate) { return candidate }
            suffix += 1
        }
        return ext.isEmpty ? "\(base)_9999" : "\(base)_9999.\(ext)"
    }

    static func sanitizedHostName(_ hostName: String) -> String {
        let invalid = CharacterSet(charactersIn: "<>:\"/\\|?* \n\r")
        return hostName
            .unicodeScalars
            .map { invalid.contains($0) ? "_" : String($0) }
            .joined()
    }

    private static func iso8601FilenameSafe(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date).replacingOccurrences(of: ":", with: "-")
    }

    private static func dateToken(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    private static func timeToken(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH-mm-ss"
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}
