import Foundation

@main struct PlaybackHistoryTests {
    static func main() throws {
        let suite = "ares.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = PlaybackHistory(defaults: defaults)
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(suite)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source")
        let renamed = dir.appendingPathComponent("renamed")
        try Data([1]).write(to: source)
        let id = PlaybackHistory.identity(source)!
        try fm.moveItem(at: source, to: renamed)
        precondition(PlaybackHistory.identity(renamed) == id)
        try Data([1, 2]).write(to: source)
        precondition(PlaybackHistory.identity(source) != id)

        for (seconds, duration, keep) in [(29.9,600.0,false), (30,600,true),
                                         (420,600,true), (421,600,false),
                                         (3800,4000,false), (3799,4000,true)] {
            history.save(id, position: seconds, duration: duration, ended: false)
            let saved = PlaybackHistory(defaults: defaults).position(for: id)
            precondition(saved == (keep ? seconds : nil))
        }
        history.save(id, position: 100, duration: 600, ended: true)
        precondition(history.position(for: id) == nil)
        history.save(id, position: 100, duration: 600, ended: false)
        history.clear()
        precondition(history.position(for: id) == nil)
    }
}
