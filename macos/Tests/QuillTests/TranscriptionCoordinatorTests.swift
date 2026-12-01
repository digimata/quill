import XCTest

@testable import quill

/// Offset-preserving merge: each segment file's transcript shifts by its
/// session-clock offset, and recovery gaps stay visible as timestamp gaps.
final class TranscriptionCoordinatorTests: XCTestCase {
    func testShiftedPreservesSegmentOffsets() {
        let raw = [
            TranscriptSegment(start: 0.5, end: 2.0, text: "hello"),
            TranscriptSegment(start: 3.0, end: 4.5, text: "world"),
        ]
        let shifted = Transcript.shifted(raw, speaker: "me", offsetMs: 1_691_120)
        XCTAssertEqual(
            shifted,
            [
                Transcript.Segment(speaker: "me", start_ms: 1_691_620, end_ms: 1_693_120, text: "hello"),
                Transcript.Segment(speaker: "me", start_ms: 1_694_120, end_ms: 1_695_620, text: "world"),
            ])
    }

    func testShiftedLabelsDiarizedVoicesWithinTheTrack() {
        let raw = [
            TranscriptSegment(start: 0, end: 1, text: "hi", speaker: 0),
            TranscriptSegment(start: 1, end: 2, text: "hey", speaker: 1),
            TranscriptSegment(start: 2, end: 3, text: "so"),
        ]
        XCTAssertEqual(
            Transcript.shifted(raw, speaker: "room", offsetMs: 0).map(\.speaker),
            ["speaker 1", "speaker 2", "room"])
        XCTAssertEqual(
            Transcript.shifted(raw, speaker: "them", offsetMs: 0).map(\.speaker),
            ["them 1", "them 2", "them"])
    }

    func testRemoteResponseDecodesOneResultPerFile() throws {
        let body = Data(
            """
            {"engine": "nemo", "model": "m",
             "files": [{"duration": 3.5,
                        "segments": [{"start": 0.16, "end": 1.2, "text": "Alright.", "speaker": 1},
                                     {"start": 1.9, "end": 2.1, "text": "Okay.", "speaker": null}]},
                       {"duration": 1.0, "segments": []}]}
            """.utf8)
        let files = try RemoteEngine.segments(from: body, base: URL(string: "http://spark:8091")!)
        XCTAssertEqual(files.count, 2)
        XCTAssertEqual(files[0].map(\.text), ["Alright.", "Okay."])
        XCTAssertEqual(files[0].map(\.speaker), [1, nil])
        XCTAssertEqual(files[0][0].start, 0.16)
        XCTAssertTrue(files[1].isEmpty)
    }

    func testTracksGroupConsecutiveSegmentFiles() {
        let inputs = [
            SessionMeta.TrackInput(file: "mic.caf", speaker: "me", offsetMs: 0),
            SessionMeta.TrackInput(file: "mic-2.caf", speaker: "me", offsetMs: 25000),
            SessionMeta.TrackInput(file: "system.caf", speaker: "them", offsetMs: 0),
        ]
        XCTAssertEqual(
            TranscriptionCoordinator.tracks(inputs).map { $0.map(\.file) },
            [["mic.caf", "mic-2.caf"], ["system.caf"]])
    }

    func testMultipartCarriesEachFileInOrder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.caf")
        let b = dir.appendingPathComponent("b.caf")
        try Data("AAA".utf8).write(to: a)
        try Data("BBB".utf8).write(to: b)
        let body = String(decoding: try RemoteEngine.multipart([a, b], boundary: "x"), as: UTF8.self)
        XCTAssertEqual(
            body,
            "--x\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"a.caf\"\r\n"
                + "Content-Type: application/octet-stream\r\n\r\nAAA\r\n"
                + "--x\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"b.caf\"\r\n"
                + "Content-Type: application/octet-stream\r\n\r\nBBB\r\n--x--\r\n")
    }

    func testRemoteGarbageIsUnreachable() {
        XCTAssertThrowsError(try RemoteEngine.segments(from: Data("<html>".utf8), base: URL(string: "http://x")!)) {
            guard case RemoteEngine.EngineError.unreachable = $0 else { return XCTFail("\($0)") }
        }
    }

    func testMergeInterleavesSegmentsAndRetainsGap() {
        // First mic segment ends at 10 s; the second starts at 25 s after a
        // 15 s capture gap. The system track spans the whole session.
        var merged: [Transcript.Segment] = []
        merged += Transcript.shifted(
            [TranscriptSegment(start: 1, end: 9, text: "before the gap")],
            speaker: "me", offsetMs: 0
        )
        merged += Transcript.shifted(
            [TranscriptSegment(start: 0, end: 5, text: "after the gap")],
            speaker: "me", offsetMs: 25000
        )
        merged += Transcript.shifted(
            [
                TranscriptSegment(start: 12, end: 14, text: "they talk"),
                TranscriptSegment(start: 31, end: 33, text: "they answer"),
            ],
            speaker: "them", offsetMs: 0
        )
        merged.sort { $0.start_ms < $1.start_ms }

        XCTAssertEqual(
            merged.map(\.text),
            [
                "before the gap", "they talk", "after the gap", "they answer",
            ])
        // The gap survives the merge: nothing from "me" between 10 s and 25 s,
        // and the second segment is not collapsed against the first's end.
        XCTAssertEqual(merged[2].start_ms, 25000)
    }

    func testRenderedHeaderCarriesCaptureStatus() {
        let transcript = Transcript(
            engine: "parakeet", model: "test", created_at: "2026-08-03T20:09:35Z",
            segments: [
                Transcript.Segment(speaker: "me", start_ms: 0, end_ms: 1000, text: "hi")
            ]
        )
        XCTAssertTrue(
            transcript.rendered(title: "t", captureStatus: .recovered)
                .contains("capture: recovered")
        )
        XCTAssertTrue(
            transcript.rendered(title: "t", captureStatus: .incomplete)
                .contains("capture: incomplete")
        )
        XCTAssertFalse(
            transcript.rendered(title: "t", captureStatus: .complete).contains("capture:")
        )
        XCTAssertFalse(transcript.rendered(title: "t").contains("capture:"))
    }
}

/// `Transcript.regrouped`: one speaker's segments join into lines, even when
/// other speakers' words fall between them.
final class TranscriptRegroupTests: XCTestCase {
    private func seg(_ speaker: String, _ start: Int, _ end: Int, _ text: String) -> Transcript.Segment {
        Transcript.Segment(speaker: speaker, start_ms: start, end_ms: end, text: text)
    }

    func testInterleavedWordsJoinIntoOneLinePerSpeaker() {
        let words = [
            seg("speaker 1", 0, 300, "So"), seg("speaker 2", 200, 500, "Yes"), seg("speaker 1", 400, 700, "the"),
            seg("speaker 2", 600, 900, "I"), seg("speaker 1", 800, 1100, "plan."),
        ]
        XCTAssertEqual(
            Transcript.regrouped(words),
            [seg("speaker 1", 0, 1100, "So the plan."), seg("speaker 2", 200, 900, "Yes I")])
    }

    func testAGapLongerThanOneAndAHalfSecondsStartsALine() {
        let segments = [
            seg("me", 0, 1000, "one"), seg("me", 2500, 3000, "two"),  // gap 1500: joins
            seg("me", 4501, 5000, "three"),  // gap 1501: new line
        ]
        XCTAssertEqual(
            Transcript.regrouped(segments), [seg("me", 0, 3000, "one two"), seg("me", 4501, 5000, "three")])
    }

    func testOtherSpeakersDoNotCountTowardsTheGap() {
        // speaker 2 talks in between; speaker 1's own gap is 1 s.
        let segments = [seg("speaker 1", 0, 1000, "Well"), seg("speaker 2", 1000, 1900, "hm"), seg("speaker 1", 2000, 2500, "okay")]
        XCTAssertEqual(
            Transcript.regrouped(segments), [seg("speaker 1", 0, 2500, "Well okay"), seg("speaker 2", 1000, 1900, "hm")])
    }

    func testALongLineBreaksAtTheEndOfASentence() {
        // Contiguous 10 s segments: the line reaches 30 s after the third.
        let segments = [
            seg("them", 0, 10_000, "First."), seg("them", 10_000, 20_000, "Second"), seg("them", 20_000, 30_000, "third"),
            seg("them", 30_000, 40_000, "fourth."), seg("them", 40_000, 50_000, "Fifth?"), seg("them", 50_000, 55_000, "Sixth"),
        ]
        XCTAssertEqual(
            Transcript.regrouped(segments),
            [
                // At 30 s without a sentence end it keeps going, and breaks after "fourth.".
                seg("them", 0, 40_000, "First. Second third fourth."),
                seg("them", 40_000, 55_000, "Fifth? Sixth"),
            ])
        // Shorter than 30 s, a sentence end does not break the line.
        XCTAssertEqual(
            Transcript.regrouped([seg("me", 0, 29_999, "Done."), seg("me", 30_000, 31_000, "More")]),
            [seg("me", 0, 31_000, "Done. More")])
        // 30 s exactly and a "!" does.
        XCTAssertEqual(
            Transcript.regrouped([seg("me", 0, 30_000, "Done! "), seg("me", 30_000, 31_000, "More")]).count, 2)
    }

    func testOutputIsSortedByStartAndStable() {
        let segments = [
            seg("speaker 2", 5000, 6000, "later"), seg("speaker 1", 0, 1000, "first"), seg("speaker 3", 5000, 5500, "tie"),
        ]
        XCTAssertEqual(Transcript.regrouped(segments).map(\.text), ["first", "later", "tie"])
        XCTAssertEqual(Transcript.regrouped([]), [])
        XCTAssertEqual(Transcript.regrouped([seg("me", 0, 1, ""), seg("me", 1, 2, "hi")]).map(\.text), ["hi"])
    }

    func testRegroupingTwiceChangesNothing() {
        var segments: [Transcript.Segment] = []
        for i in 0..<400 {
            let speaker = "speaker \(i % 3 + 1)"
            let start = i * 700 + (i % 17 == 0 ? 2000 : 0) * (i / 17)
            segments.append(seg(speaker, start, start + 600, i % 9 == 0 ? "end." : "word"))
        }
        segments.sort { $0.start_ms < $1.start_ms }
        let once = Transcript.regrouped(segments)
        XCTAssertLessThan(once.count, segments.count)
        XCTAssertEqual(Transcript.regrouped(once), once)
    }

    func testTheReadableTranscriptUsesNames() {
        let transcript = Transcript(
            engine: "nemotron", model: "m", created_at: "",
            segments: [seg("speaker 1", 0, 1000, "Hi."), seg("speaker 2", 1000, 2000, "Hello."), seg("speaker 1", 62_000, 63_000, "Bye.")])
        XCTAssertEqual(transcript.labels, ["speaker 1", "speaker 2"])
        let md = transcript.rendered(title: "t", names: ["speaker 1": "Sam", "speaker 9": "Kim"])
        XCTAssertTrue(md.contains("**[0:00] Sam:** Hi."), md)
        XCTAssertTrue(md.contains("**[0:01] speaker 2:** Hello."), md)
        XCTAssertTrue(md.contains("**[1:02] Sam:** Bye."), md)
    }
}

/// `quill regroup` over a recordings root.
final class RegroupCommandTests: XCTestCase {
    func testRegroupRewritesOnlyUngroupedTranscriptsOnce() throws {
        let root = try makeTempDir(self)
        let fragmented = try makeSession(in: root, name: "2026.12.01-0930", files: ["mic.caf"], title: "Room")
        let words = Transcript(
            engine: "nemotron", model: "m", created_at: "2026-12-01T10:00:00Z",
            segments: [
                .init(speaker: "speaker 1", start_ms: 0, end_ms: 300, text: "So"),
                .init(speaker: "speaker 2", start_ms: 200, end_ms: 500, text: "Yes"),
                .init(speaker: "speaker 1", start_ms: 400, end_ms: 700, text: "the plan."),
            ])
        try words.write(to: fragmented)
        try SpeakerNames.write(["speaker 1": "Sam"], to: fragmented)
        let original = try Data(contentsOf: fragmented.appendingPathComponent("transcript.json"))
        let grouped = try makeSession(in: root, name: "2026.12.01-1100")
        try writeTranscript(in: grouped)
        let groupedJSON = try Data(contentsOf: grouped.appendingPathComponent("transcript.json"))
        try makeSession(in: root, name: "2026.12.01-1200")  // not transcribed

        let changes = try Regroup.regroup(root: root)
        XCTAssertEqual(changes, [.init(session: "2026.12.01-0930", before: 3, after: 2)])

        let regrouped = try XCTUnwrap(Transcript.read(in: fragmented))
        XCTAssertEqual(regrouped.segments.map(\.text), ["So the plan.", "Yes"])
        XCTAssertEqual(regrouped.created_at, words.created_at)
        XCTAssertEqual(try Data(contentsOf: fragmented.appendingPathComponent("transcript.json.bak")), original)
        let md = try String(contentsOf: fragmented.appendingPathComponent("transcript.md"), encoding: .utf8)
        XCTAssertTrue(md.hasPrefix("# Room\n"), md)
        XCTAssertTrue(md.contains("**[0:00] Sam:** So the plan."), md)
        XCTAssertTrue(md.contains("**[0:00] speaker 2:** Yes"), md)
        XCTAssertEqual(try Data(contentsOf: grouped.appendingPathComponent("transcript.json")), groupedJSON)
        XCTAssertFalse(FileManager.default.fileExists(atPath: grouped.appendingPathComponent("transcript.json.bak").path))

        // Twice changes nothing; an existing backup is never replaced.
        let after = try Data(contentsOf: fragmented.appendingPathComponent("transcript.json"))
        XCTAssertEqual(try Regroup.regroup(root: root), [])
        XCTAssertEqual(try Data(contentsOf: fragmented.appendingPathComponent("transcript.json")), after)
        try words.write(to: fragmented)
        try Data("older".utf8).write(to: fragmented.appendingPathComponent("transcript.json.bak"))
        XCTAssertEqual(try Regroup.regroup(root: root).count, 1)
        XCTAssertEqual(try Data(contentsOf: fragmented.appendingPathComponent("transcript.json.bak")), Data("older".utf8))
    }
}
