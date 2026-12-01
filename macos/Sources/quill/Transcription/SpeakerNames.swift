import Foundation

/// `speakers.json` in a session folder: names a person gave to the
/// transcript's speaker labels (docs/decisions/005-speaker-names.md).
/// transcript.json keeps its labels; names apply only when rendering and in
/// the hub's session object. An absent file means no names.
struct SpeakerNames: Codable, Equatable, Sendable {
    static let fileName = "speakers.json"
    static let maxLength = 60

    var schema_version = 1
    /// Label → name.
    var names: [String: String]

    /// The names in `dir`, or `[:]` when there is no readable file. Empty
    /// names are left out.
    static func read(in dir: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)),
            let file = try? JSONDecoder().decode(SpeakerNames.self, from: data)
        else { return [:] }
        return file.names.filter { !$0.value.isEmpty }
    }

    static func write(_ names: [String: String], to dir: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(SpeakerNames(names: names))
            .write(to: dir.appendingPathComponent(fileName), options: .atomic)
    }

    /// The names of labels that `transcript` still has. A new transcription
    /// can drop a label; its name stays in the file but applies to nothing.
    static func applicable(_ names: [String: String], to transcript: Transcript?) -> [String: String] {
        guard let transcript else { return [:] }
        let labels = Set(transcript.labels)
        return names.filter { labels.contains($0.key) }
    }

    /// A name as stored, or nil when it breaks the rule of
    /// `PUT /v1/sessions/{id}/speakers`: trimmed of white space at both
    /// ends, at most 60 characters (grapheme clusters), and no control
    /// character (Unicode category Cc, which holds the line feed and the
    /// carriage return) or line/paragraph separator (U+2028, U+2029). Format
    /// characters (Cf) pass: emoji with a zero-width joiner need them. An
    /// empty result means "no name".
    static func cleaned(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let forbidden = trimmed.unicodeScalars.contains {
            $0.properties.generalCategory == .control || $0.value == 0x2028 || $0.value == 0x2029
        }
        guard trimmed.count <= maxLength, !forbidden else { return nil }
        return trimmed
    }
}

extension Transcript {
    /// Distinct speaker labels in order of first appearance.
    var labels: [String] {
        var seen = Set<String>()
        return segments.map(\.speaker).filter { seen.insert($0).inserted }
    }

    static func read(in dir: URL) -> Transcript? {
        (try? Data(contentsOf: dir.appendingPathComponent("transcript.json")))
            .flatMap { try? JSONDecoder().decode(Transcript.self, from: $0) }
    }

    /// Write transcript.json and transcript.md for the session in `dir`,
    /// taking the title, capture status, and speaker names from the files
    /// beside it.
    func write(session dir: URL) throws {
        try write(
            to: dir, captureStatus: (try? SessionMeta.readInputs(from: dir))?.captureStatus,
            meeting: SessionMeta.meeting(in: dir), names: SpeakerNames.read(in: dir))
    }

    /// Write transcript.md again from transcript.json, for new names.
    static func rerender(in dir: URL) throws {
        guard let transcript = read(in: dir) else { return }
        try transcript.writeReadable(
            to: dir, captureStatus: (try? SessionMeta.readInputs(from: dir))?.captureStatus,
            meeting: SessionMeta.meeting(in: dir), names: SpeakerNames.read(in: dir))
    }
}
