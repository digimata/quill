import QuillKit
import SwiftUI

/// One recording: its transcript, and — when the audio is on this iPhone — a
/// player. Tapping a line plays from there; while playing, the line being
/// spoken is highlighted and kept in view. Speakers show by the names the hub
/// has for them; tapping a name, or Speakers, names them.
struct RecordingDetailView: View {
    /// The row as it was tapped; `recording` follows the library's updates,
    /// so a transcript that lands while this is open shows up.
    let opened: RecordingSummary
    let library: Library

    @State private var transcript: Transcript?
    @State private var loading = true
    @State private var player = Player()
    @State private var naming: Naming?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(recording: RecordingSummary, library: Library) {
        opened = recording
        self.library = library
    }

    private var recording: RecordingSummary {
        library.recordings.first { $0.id == opened.id } ?? opened
    }

    /// Names can be given once the hub has the transcript.
    private var canName: Bool {
        recording.hubID != nil && recording.stage == .transcribed && !(transcript?.segments.isEmpty ?? true)
    }

    private var activeIndex: Int? {
        guard player.canPlay, player.positionMs > 0 || player.isPlaying else { return nil }
        return transcript?.segmentIndex(at: player.positionMs)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    content
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            .onChange(of: activeIndex) { _, index in
                guard let index, player.isPlaying else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                    proxy.scrollTo(index, anchor: .center)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if player.canPlay { PlayerBar(player: player) }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if canName {
                Button {
                    naming = Naming(label: nil)
                } label: {
                    Label("Speakers", systemImage: "person.2")
                }
            }
            if let transcript {
                ShareLink(item: Self.plainText(transcript, title: title, names: recording.speakers)) {
                    Label("Share transcript", systemImage: "square.and.arrow.up")
                }
            }
        }
        .sheet(item: $naming) { naming in
            if let transcript {
                SpeakersView(recording: recording, transcript: transcript, library: library, label: naming.label)
            }
        }
        .task(id: TranscriptKey(stage: recording.stage, revision: recording.revision)) {
            if let fresh = await library.transcript(for: recording) { transcript = fresh }
            loading = false
        }
        .task {
            if let folder = library.audioFolder(for: opened), let manifest = library.manifest(for: opened) {
                await player.load(folder: folder, manifest: manifest)
            }
        }
        .onDisappear { player.stop() }
    }

    private var title: String {
        recording.title ?? recording.startedAt.formatted(date: .omitted, time: .shortened)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            // An untitled recording's title is already its time.
            Text(recording.startedAt.formatted(date: .complete, time: recording.title == nil ? .omitted : .shortened))
                .font(.subheadline.weight(.medium))
            Text("\(Format.duration(seconds: recording.durationSeconds)), recorded on \(recording.deviceDescription)")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var content: some View {
        if let transcript {
            if transcript.segments.isEmpty {
                ContentUnavailableView(
                    "No speech", systemImage: "waveform.slash",
                    description: Text("The transcript is empty. The recording may be silent."))
            } else {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(transcript.segments.indices, id: \.self) { i in
                        let segment = transcript.segments[i]
                        SegmentRow(
                            segment: segment,
                            speaker: transcript.startsTurn(i)
                                ? Transcript.displayName(for: segment.speaker, names: recording.speakers) : nil,
                            isActive: i == activeIndex,
                            canSeek: player.canPlay,
                            seek: { player.seek(toMs: segment.start_ms, play: true) },
                            name: canName ? { naming = Naming(label: segment.speaker) } : nil
                        )
                        .id(i)
                    }
                }
                // Rows pad their highlight; pull them out so the text itself
                // lines up with the header.
                .padding(.horizontal, -12)
            }
        } else if loading {
            ProgressView().frame(maxWidth: .infinity)
        } else {
            switch recording.stage {
            case .waiting:
                waiting
            case .transcribing:
                ContentUnavailableView(
                    "Transcribing on your hub", systemImage: "waveform",
                    description: Text("The transcript appears here when your hub finishes. The hub Mac needs to be on."))
            case .transcribed:
                ContentUnavailableView(
                    "Can't load the transcript", systemImage: "wifi.slash",
                    description: Text("Your hub has it, but it can't be reached right now. Check that Tailscale is connected."))
            case .failed:
                ContentUnavailableView(
                    "Transcription failed", systemImage: "exclamationmark.triangle",
                    description: Text(recording.failure.map { "Your hub said: \($0)" } ?? "Your hub couldn't transcribe this recording."))
            }
        }
    }

    @ViewBuilder private var waiting: some View {
        switch library.hubState {
        case .notSet:
            ContentUnavailableView(
                "Not sent yet", systemImage: "tray.and.arrow.up",
                description: Text("Add your hub's address in Settings to send this recording for transcription."))
        case .unreachable:
            ContentUnavailableView(
                "Waiting for your hub", systemImage: "tray.and.arrow.up",
                description: Text("This recording sends when your hub can be reached. Check that Tailscale is connected."))
        case .unknown, .reachable:
            ContentUnavailableView(
                "Sending to your hub", systemImage: "arrow.up.circle",
                description: Text("The transcript appears here after your hub transcribes it."))
        }
    }

    /// "[0:07] Sam: …" lines, for sharing.
    static func plainText(_ transcript: Transcript, title: String, names: [String: String]) -> String {
        let lines = transcript.segments.map { s in
            let name = Transcript.displayName(for: s.speaker, names: names).map { "\($0): " } ?? ""
            return "[\(Format.clock(ms: s.start_ms))] \(name)\(s.text)"
        }
        return ([title, ""] + lines).joined(separator: "\n")
    }
}

/// The speakers sheet; `label` opens straight to that speaker's name.
private struct Naming: Identifiable {
    var label: String?
    var id: String { label ?? "" }
}

/// Reloads the transcript when the hub moves the session on.
private struct TranscriptKey: Hashable {
    var stage: RecordingSummary.Stage
    var revision: Int?
}

private struct SegmentRow: View {
    let segment: Transcript.Segment
    /// The speaker's name when this line starts a turn.
    let speaker: String?
    let isActive: Bool
    let canSeek: Bool
    let seek: () -> Void
    /// Opens the name of this line's speaker; nil when names can't be given.
    let name: (() -> Void)?

    var body: some View {
        // The row is one tap target for playing, with the speaker's name a
        // button of its own inside it: a tap gesture rather than a Button,
        // since a button nested in a button doesn't get its taps. Without
        // audio the row is plain text: a disabled button would grey out
        // exactly what the reader is here to read.
        label
            .padding(.top, speaker != nil ? 8 : 0)
            .onTapGesture { if canSeek { seek() } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                [speaker, Format.clock(ms: segment.start_ms), segment.text].compactMap { $0 }.joined(separator: ", ")
            )
            .accessibilityAddTraits(canSeek ? .isButton : [])
            .accessibilityHint(canSeek ? "Plays from here" : "")
            .accessibilityAction { if canSeek { seek() } }
            .accessibilityActions {
                if speaker != nil, let name {
                    Button("Name Speaker", action: name)
                }
            }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let speaker {
                    if let name {
                        Button(action: name) {
                            Text(speaker)
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(speaker)
                            .font(.subheadline.weight(.semibold))
                    }
                }
                Text(Format.clock(ms: segment.start_ms))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(segment.text)
                .font(.body)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            isActive ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.clear),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Play/pause, scrubbing, and speed, pinned above the home indicator. Tapping
/// a transcript line is the precise way to jump; the bar stays minimal.
private struct PlayerBar: View {
    let player: Player
    @State private var scrubMs: Double?

    private var shownMs: Int { scrubMs.map(Int.init) ?? player.positionMs }

    var body: some View {
        VStack(spacing: 10) {
            Slider(
                value: Binding(
                    get: { scrubMs ?? Double(player.positionMs) },
                    set: { scrubMs = $0 }),
                in: 0...Double(max(player.durationMs, 1))
            ) { editing in
                if !editing, let ms = scrubMs {
                    player.seek(toMs: Int(ms))
                    scrubMs = nil
                }
            }
            .tint(.primary)
            .accessibilityLabel("Position")
            .accessibilityValue("\(Format.clock(ms: shownMs)) of \(Format.clock(ms: player.durationMs))")

            HStack {
                Text(Format.clock(ms: shownMs))
                Spacer()
                Text("-" + Format.clock(ms: player.durationMs - shownMs))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)

            HStack {
                Button {
                    player.cycleRate()
                } label: {
                    Text(Self.rateLabel(player.rate))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Playback speed \(Self.rateLabel(player.rate))")

                Spacer()
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 60, height: 60)
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Spacer()

                // Balances the speed button so the transport stays centered.
                Color.clear.frame(width: 44, height: 44)
            }
            .foregroundStyle(.primary)
            .disabled(Recorder.shared.isRecording)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .background(.bar)
    }

    static func rateLabel(_ rate: Float) -> String {
        rate == 1 ? "1×" : rate == 2 ? "2×" : "\(rate.formatted())×"
    }
}
