import QuillKit
import SwiftUI

/// Names for a transcript's speaker labels. Each label shows what it said
/// first and how much it spoke, to tell who is who; tapping one opens its
/// name. Save sends every name at once, as the hub replaces them all.
struct SpeakersView: View {
    let recording: RecordingSummary
    let transcript: Transcript
    let library: Library

    @State private var path: [String]
    @State private var labels: [String]
    /// What the user typed, by label.
    @State private var names: [String: String]
    /// What the hub has, to tell whether there is anything to save.
    @State private var saved: [String: String]
    @State private var people: [HubPerson] = []
    @State private var offline = false
    @State private var saving = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    /// `label` opens straight to that speaker's name.
    init(recording: RecordingSummary, transcript: Transcript, library: Library, label: String? = nil) {
        self.recording = recording
        self.transcript = transcript
        self.library = library
        _path = State(initialValue: label.map { [$0] } ?? [])
        _labels = State(initialValue: transcript.speakerLabels)
        _names = State(initialValue: recording.speakers)
        _saved = State(initialValue: recording.speakers)
    }

    private var summaries: [SpeakerSummary] { transcript.speakerSummaries(labels: labels) }
    private var spokenMs: Int { summaries.reduce(0) { $0 + $1.spokenMs } }
    private var hasChanges: Bool { SpeakerName.names(names) != SpeakerName.names(saved) }
    private var isValid: Bool { names.values.allSatisfy { SpeakerName.problem($0) == nil } }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                failureSection
                Section {
                    ForEach(summaries, id: \.label) { summary in
                        NavigationLink(value: summary.label) {
                            SpeakerRow(summary: summary, name: name(of: summary.label), totalMs: spokenMs)
                        }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(
                            "Tap a speaker to name them. Several speakers can have the same name: the transcript sometimes splits one voice in two."
                        )
                        if offline {
                            Text("Can't reach your hub right now. Names can be saved once it can be reached.")
                        }
                    }
                }
            }
            .navigationTitle("Speakers")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { label in
                SpeakerNameEditor(
                    summary: summaries.first { $0.label == label } ?? SpeakerSummary(label: label),
                    name: binding(for: label),
                    suggestions: suggestions(for: label),
                    failure: failure
                )
                .toolbar { saveButton }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                saveButton
            }
            .interactiveDismissDisabled(hasChanges || saving)
            .task { await load() }
        }
    }

    @ViewBuilder private var failureSection: some View {
        if let failure {
            Section {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
        }
    }

    private var saveButton: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            if saving {
                ProgressView()
            } else {
                Button("Save") { Task { await save() } }
                    .disabled(!hasChanges || !isValid)
            }
        }
    }

    private func name(of label: String) -> String? {
        names[label].map(SpeakerName.trimmed).flatMap { $0.isEmpty ? nil : $0 }
    }

    private func binding(for label: String) -> Binding<String> {
        Binding(get: { names[label] ?? "" }, set: { names[label] = $0 })
    }

    /// Names already given in this recording first (one voice split in
    /// two), then every name on the hub, newest first; one entry per name
    /// whatever its letter case.
    private func suggestions(for label: String) -> [String] {
        let here = summaries.filter { $0.label != label }.compactMap { name(of: $0.label) }
        var seen = Set<String>()
        return (here + people.map(\.name)).filter { seen.insert($0.lowercased()).inserted }
    }

    private func load() async {
        async let fetched = try? library.speakers(for: recording)
        async let everyone = library.people()
        if let fetched = await fetched {
            if !fetched.labels.isEmpty { labels = fetched.labels }
            // Another device may have named speakers since the list was
            // fetched; take its names unless the user has started typing.
            if !hasChanges { names = fetched.names }
            saved = fetched.names
            offline = false
        } else {
            offline = true
        }
        people = await everyone
    }

    private func save() async {
        saving = true
        failure = nil
        defer { saving = false }
        do {
            switch try await library.saveSpeakerNames(SpeakerName.names(names), for: recording) {
            case .saved:
                dismiss()
            case .unknownSpeakers(let unknown):
                failure =
                    "Your hub's transcript has no speaker called \(unknown.joined(separator: ", ")). Close this and open the recording again to see its current speakers."
            case .badName:
                failure = "Your hub refused a name. A name can have up to \(SpeakerName.maxLength) characters and no line breaks."
            case .notReady:
                failure = "Your hub hasn't finished this transcript. Try again when it has."
            case .rejected(let message):
                failure = "Your hub refused the names: \(message)"
            case .failed(let status):
                failure =
                    status == 200
                    ? "Your hub's answer couldn't be read. Check that the hub Mac runs the latest Quill, then try again."
                    : "Your hub couldn't save the names (HTTP \(status)). Check that Quill is running on the hub Mac, then try again."
            }
        } catch {
            failure = "Can't reach your hub, so the names weren't saved. Check that Tailscale is connected, then try again."
        }
    }
}

private struct SpeakerRow: View {
    let summary: SpeakerSummary
    let name: String?
    let totalMs: Int

    private var label: String { Transcript.displayName(for: summary.label) ?? summary.label }

    private var share: String {
        let time = Format.duration(seconds: summary.spokenMs / 1000)
        guard totalMs > 0 else { return time }
        return "\(time) · \(Int((Double(summary.spokenMs) / Double(totalMs) * 100).rounded()))%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name ?? label)
                    .font(.headline)
                if name != nil {
                    Text(label)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(share)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(summary.samples.prefix(2).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// One label's name: typed, or picked from names given before.
private struct SpeakerNameEditor: View {
    let summary: SpeakerSummary
    @Binding var name: String
    let suggestions: [String]
    let failure: String?

    @FocusState private var focused: Bool

    private var label: String { Transcript.displayName(for: summary.label) ?? summary.label }
    private var trimmed: String { SpeakerName.trimmed(name) }

    /// Suggestions matching what's typed so far; all of them before that.
    private var matching: [String] {
        guard !trimmed.isEmpty else { return suggestions }
        return suggestions.filter { $0.localizedCaseInsensitiveContains(trimmed) }
    }

    private var problem: String? {
        switch SpeakerName.problem(name) {
        case .tooLong?: "A name can have up to \(SpeakerName.maxLength) characters."
        case .controlCharacter?: "A name can't have line breaks or invisible characters."
        case nil: nil
        }
    }

    var body: some View {
        Form {
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }

            Section {
                TextField("Name", text: $name)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($focused)
                    .accessibilityLabel("Name for \(label)")
            } footer: {
                if let problem {
                    Text(problem).foregroundStyle(.red)
                } else {
                    Text("Leave empty to show “\(label)”.")
                }
            }

            if !matching.isEmpty {
                Section("Suggestions") {
                    ForEach(matching, id: \.self) { suggestion in
                        Button {
                            name = suggestion
                            focused = false
                        } label: {
                            HStack {
                                Text(suggestion).foregroundStyle(.primary)
                                Spacer()
                                if suggestion == trimmed {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                        }
                        .accessibilityAddTraits(suggestion == trimmed ? .isSelected : [])
                    }
                }
            }

            if !summary.samples.isEmpty {
                Section("What \(label) said first") {
                    ForEach(Array(summary.samples.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.subheadline)
                    }
                }
            }
        }
        .navigationTitle(label)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if trimmed.isEmpty { focused = true } }
    }
}
