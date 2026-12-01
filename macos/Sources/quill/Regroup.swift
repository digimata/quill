import ArgumentParser
import Foundation

/// `quill regroup`: join the one- and two-word segments of transcripts made
/// before `Transcript.regrouped` into readable lines. New transcripts are
/// written regrouped already; running it twice changes nothing.
struct Regroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Join short transcript segments into readable lines, in every session folder.",
        discussion: """
            Rewrites transcript.json and transcript.md of each session whose transcript is not \
            grouped yet. The first rewrite keeps the old file as transcript.json.bak. On the hub, \
            restart quill afterwards so the catalog's previews follow.
            """
    )

    @Option(name: .long, help: "Recordings root directory (overrides the config file).")
    var out: String?

    func run() throws {
        let changes = try Self.regroup(root: Config.resolveRoot(cliOverride: out))
        for change in changes {
            print("\(change.session): \(change.before) → \(change.after) lines")
        }
        print(changes.isEmpty ? "every transcript is grouped already" : "regrouped \(changes.count) transcript(s)")
    }

    struct Change: Equatable {
        var session: String
        var before: Int
        var after: Int
    }

    /// Regroup every session folder in `root` that has a transcript.json.
    /// Folders whose transcript is already grouped are left alone.
    static func regroup(root: URL) throws -> [Change] {
        let fm = FileManager.default
        let folders = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        var changes: [Change] = []
        for dir in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let transcript = Transcript.read(in: dir) else { continue }
            let lines = Transcript.regrouped(transcript.segments)
            guard lines != transcript.segments else { continue }
            let json = dir.appendingPathComponent("transcript.json")
            let backup = dir.appendingPathComponent("transcript.json.bak")
            if !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: json, to: backup) }
            try Transcript(
                engine: transcript.engine, model: transcript.model, created_at: transcript.created_at, segments: lines
            ).write(session: dir)
            changes.append(Change(session: dir.lastPathComponent, before: transcript.segments.count, after: lines.count))
        }
        return changes
    }
}
