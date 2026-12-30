import Foundation

struct PlaybackHistory {
    private let defaults: UserDefaults
    private let key = "playbackPositions.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // Same volume and inode survive a rename. Reject replaced or edited media.
    static func identity(_ url: URL) -> String? {
        guard url.isFileURL,
              let info = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path),
              let volume = info[.systemNumber] as? NSNumber,
              let inode = info[.systemFileNumber] as? NSNumber,
              let size = info[.size] as? NSNumber,
              let date = info[.modificationDate] as? Date else { return nil }
        let uuid = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        return "\(uuid ?? volume.stringValue)-\(inode)-\(size)-\(date.timeIntervalSince1970)"
    }

    private var entries: [String: Double] {
        defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
    }

    func position(for id: String) -> Double? { entries[id] }

    func save(_ id: String, position: Double, duration: Double, ended: Bool) {
        guard duration.isFinite, duration > 0, position.isFinite else { return }
        let keep = !ended && position >= 30 && position < duration * 0.95 && duration - position >= 180
        var data = entries
        let value = keep ? position : nil
        guard data[id] != value else { return }
        data[id] = value
        defaults.set(data, forKey: key)
    }

    func clear() { defaults.removeObject(forKey: key) }
}
