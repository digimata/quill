import Foundation

/// `transcript.json` as the Mac writes it: timed segments on the session
/// clock, each tagged with the track's speaker. Property names are the JSON
/// schema.
public struct Transcript: Codable, Equatable, Sendable {
    public struct Segment: Codable, Equatable, Sendable {
        public var speaker: String
        public var start_ms: Int
        public var end_ms: Int
        public var text: String

        public init(speaker: String, start_ms: Int, end_ms: Int, text: String) {
            self.speaker = speaker
            self.start_ms = start_ms
            self.end_ms = end_ms
            self.text = text
        }
    }

    public var engine: String
    public var model: String
    public var created_at: String
    public var segments: [Segment]

    /// The segment being spoken at `ms`: the last one that has started. A gap
    /// between segments keeps the previous one current, so the highlight
    /// doesn't flicker off during a pause.
    public func segmentIndex(at ms: Int) -> Int? {
        segments.lastIndex { $0.start_ms <= ms }
    }

    /// Whether segment `index` starts a new speaker turn and so shows the
    /// speaker's name.
    public func startsTurn(_ index: Int) -> Bool {
        index == 0 || segments[index - 1].speaker != segments[index].speaker
    }

    /// The text from the start, for a list preview.
    public var preview: String {
        segments.prefix(3).map(\.text).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Everything said, for search.
    public var fullText: String { segments.map(\.text).joined(separator: " ") }

    /// How a speaker tag reads on screen. The iPhone's `room` track holds
    /// everyone, so it has no name to show.
    public static func displayName(for speaker: String) -> String? {
        switch speaker {
        case "me": return "You"
        case "them": return "Them"
        case "room": return nil
        default: return speaker.capitalized
        }
    }
}

extension Transcript {
    /// The hub serves transcript.json as the transcribing Mac wrote it; an
    /// older or newer writer may leave out the header fields, which nothing
    /// here depends on.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engine = try c.decodeIfPresent(String.self, forKey: .engine) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        created_at = try c.decodeIfPresent(String.self, forKey: .created_at) ?? ""
        segments = try c.decode([Segment].self, forKey: .segments)
    }
}

extension Transcript {
    /// How a segment's speaker reads on screen: the name the session gives
    /// its label, else the label as `displayName(for:)` shows it.
    public static func displayName(for speaker: String, names: [String: String]) -> String? {
        if let name = names[speaker].map(SpeakerName.trimmed), !name.isEmpty { return name }
        return displayName(for: speaker)
    }

    /// The labels in order of first appearance.
    public var speakerLabels: [String] {
        var seen = Set<String>()
        return segments.map(\.speaker).filter { seen.insert($0).inserted }
    }

    /// What each label said, to help tell who is who: `labels` in their
    /// order (the hub's list), then any other label in the transcript.
    public func speakerSummaries(labels: [String] = [], samples: Int = 3) -> [SpeakerSummary] {
        var order: [String] = []
        var seen = Set<String>()
        for label in labels + speakerLabels where seen.insert(label).inserted { order.append(label) }
        var byLabel = Dictionary(uniqueKeysWithValues: order.map { ($0, SpeakerSummary(label: $0)) })
        for s in segments {
            byLabel[s.speaker]?.segments += 1
            byLabel[s.speaker]?.spokenMs += max(0, s.end_ms - s.start_ms)
            let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, let count = byLabel[s.speaker]?.samples.count, count < samples {
                byLabel[s.speaker]?.samples.append(text)
            }
        }
        return order.compactMap { byLabel[$0] }
    }
}

/// One speaker label's share of a transcript.
public struct SpeakerSummary: Equatable, Sendable {
    public var label: String
    public var segments = 0
    public var spokenMs = 0
    /// The first few lines the label said.
    public var samples: [String] = []

    public init(label: String, segments: Int = 0, spokenMs: Int = 0, samples: [String] = []) {
        self.label = label
        self.segments = segments
        self.spokenMs = spokenMs
        self.samples = samples
    }
}

/// A speaker's name as the hub takes it (docs/hub-api.md, `PUT
/// /v1/sessions/{id}/speakers`), checked here first so a mistake shows
/// while typing rather than after a round trip.
public enum SpeakerName {
    public static let maxLength = 60

    public enum Problem: Equatable, Sendable {
        case tooLong
        /// A line break or other control character.
        case controlCharacter
    }

    /// The hub trims spaces; line breaks are not trimmed but refused.
    public static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces)
    }

    /// Why the hub would refuse `text`, or nil. An empty name is fine: it
    /// removes the label's name.
    public static func problem(_ text: String) -> Problem? {
        let name = trimmed(text)
        if name.unicodeScalars.contains(where: isRefused) { return .controlCharacter }
        if name.count > maxLength { return .tooLong }
        return nil
    }

    /// The body's `names` from what the user typed: trimmed, with empty
    /// names left out, since a label without a name is not sent.
    public static func names(_ typed: [String: String]) -> [String: String] {
        typed.compactMapValues { text in
            let name = trimmed(text)
            return name.isEmpty ? nil : name
        }
    }

    /// The hub's rule: control characters (category Cc) and line breaks.
    /// Format characters such as the zero-width joiner in an emoji are fine.
    private static func isRefused(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control || CharacterSet.newlines.contains(scalar)
    }
}
