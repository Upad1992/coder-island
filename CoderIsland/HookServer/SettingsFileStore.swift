import Foundation

/// Writes JSON settings files with the three guards this project requires:
/// back up the previous contents, validate what actually landed on disk, and
/// restore the backup when validation fails.
///
/// Motivation: a previous version of this app truncated `~/.claude/settings.json`
/// on uninstall, which silently disabled every hook the user had configured.
/// Any write to a user settings file must be recoverable.
enum SettingsFileStore {

    enum WriteError: Error {
        /// The bytes were written but could not be parsed back as JSON.
        /// The previous contents have already been restored.
        case validationFailed(String)
        /// The write itself failed; the file is untouched.
        case writeFailed(String)
    }

    /// How many timestamped backups to keep next to the file.
    static let maxBackups = 10

    /// Writes `data` to `url` as a JSON document.
    ///
    /// - Skips the write entirely when the bytes are unchanged, so a
    ///   launch-time reinstall does not churn backups.
    /// - Otherwise backs up the previous contents first.
    /// - Re-reads and parses the file after writing; on failure restores the
    ///   previous contents (or removes the file if it did not exist) and throws.
    ///
    /// - Returns: `true` when the file was written, `false` when it was skipped.
    @discardableResult
    static func writeValidatedJSON(_ data: Data, to url: URL, now: Date = Date()) throws -> Bool {
        let previous = try? Data(contentsOf: url)
        if previous == data { return false }

        if let previous = previous {
            backUp(previous, for: url, now: now)
        }

        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw WriteError.writeFailed(error.localizedDescription)
        }

        do {
            let landed = try Data(contentsOf: url)
            _ = try JSONSerialization.jsonObject(with: landed, options: [.fragmentsAllowed])
        } catch {
            if let previous = previous {
                try? previous.write(to: url, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
            throw WriteError.validationFailed(error.localizedDescription)
        }

        return true
    }

    /// Timestamped copies kept next to the original, e.g.
    /// `settings.json.bak-20261020-190351`.
    static func backupURLs(for url: URL) -> [URL] {
        let dir = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + ".bak-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names
            .filter { $0.hasPrefix(prefix) }
            .sorted(by: >)
            .map { dir.appendingPathComponent($0) }
    }

    private static func backUp(_ data: Data, for url: URL, now: Date) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let dir = url.deletingLastPathComponent()
        let name = "\(url.lastPathComponent).bak-\(formatter.string(from: now))"
        try? data.write(to: dir.appendingPathComponent(name), options: .atomic)
        pruneBackups(for: url)
    }

    private static func pruneBackups(for url: URL) {
        for stale in backupURLs(for: url).dropFirst(maxBackups) {
            try? FileManager.default.removeItem(at: stale)
        }
    }
}
