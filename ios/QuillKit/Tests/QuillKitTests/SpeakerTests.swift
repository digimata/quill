import XCTest

@testable import QuillKit

private func json(_ s: String) -> Data { Data(s.utf8) }

private let base = #"""
    "id":"A","name":"A","device":{"id":"D","name":"Mac","kind":"mac"},"started":"2026-11-21T14:30:00Z",
    "duration_seconds":60,"status":"transcribed","preview":"","revision":7
    """#

private func session(_ id: String, revision: Int, speakers: [String: String] = [:]) -> HubSession {
    HubSession(
        id: id, name: id, device: HubDevice(id: "D", name: "Mac", kind: "mac"), started: "2026-11-21T14:30:00Z",
        durationSeconds: 60, status: .transcribed, revision: revision, speakers: speakers)
}

private func segment(_ speaker: String, _ start: Int, _ end: Int, _ text: String) -> Transcript.Segment {
    .init(speaker: speaker, start_ms: start, end_ms: end, text: text)
}

final class SpeakerModelTests: XCTestCase {
    func testSessionCarriesItsSpeakerNames() throws {
        let s = try JSONDecoder().decode(
            HubSession.self, from: json(#"{\#(base),"speakers":{"speaker 1":"Sam","speaker 2":"Dr. Lee"}}"#))
        XCTAssertEqual(s.speakers, ["speaker 1": "Sam", "speaker 2": "Dr. Lee"])
    }

    func testSessionFromAnOlderHubHasNoNames() throws {
        for extra in ["", #","speakers":{}"#, #","speakers":null"#, #","speakers":["me","them"]"#] {
            let s = try JSONDecoder().decode(HubSession.self, from: json("{\(base)\(extra)}"))
            XCTAssertEqual(s.speakers, [:], extra)
            XCTAssertEqual(s.revision, 7)
        }
    }

    func testNamesRoundTripThroughTheCache() throws {
        let s = session("A", revision: 3, speakers: ["speaker 1": "Sam"])
        XCTAssertEqual(try JSONDecoder().decode(HubSession.self, from: JSONEncoder().encode(s)), s)
    }

    func testDecodesSpeakersAndPeople() throws {
        let speakers = try JSONDecoder().decode(
            HubSpeakers.self,
            from: json(#"{"labels":["speaker 1","speaker 2","speaker 3"],"names":{"speaker 1":"Sam"}}"#))
        XCTAssertEqual(speakers.labels, ["speaker 1", "speaker 2", "speaker 3"])
        XCTAssertEqual(speakers.names, ["speaker 1": "Sam"])
        XCTAssertEqual(try JSONDecoder().decode(HubSpeakers.self, from: json(#"{"labels":[]}"#)).names, [:])

        let people = try JSONDecoder().decode(
            HubPeople.self,
            from: json(
                #"{"people":[{"name":"Sam","sessions":3,"last_seen":"2026-12-01T13:29:50Z","x":1},{"name":"Lee"}]}"#))
        XCTAssertEqual(people.people.map(\.name), ["Sam", "Lee"])
        XCTAssertEqual(people.people[0].sessions, 3)
        XCTAssertEqual(people.people[0].lastSeen, "2026-12-01T13:29:50Z")
        XCTAssertEqual(people.people[1].sessions, 0)
        XCTAssertNil(people.people[1].lastSeen)
    }
}

final class SpeakerAPITests: XCTestCase {
    private let api = HubAPI(base: URL(string: "https://mac.tailnet.ts.net:8090")!)

    func testRequests() throws {
        let get = api.speakers(id: "ABC")
        XCTAssertEqual(get.url?.absoluteString, "https://mac.tailnet.ts.net:8090/v1/sessions/ABC/speakers")
        XCTAssertEqual(get.httpMethod, "GET")

        let people = api.people()
        XCTAssertEqual(people.url?.absoluteString, "https://mac.tailnet.ts.net:8090/v1/people")
        XCTAssertEqual(people.httpMethod, "GET")

        let put = api.setSpeakers(id: "ABC", names: ["speaker 6": "Sam", "speaker 1": "Sam"])
        XCTAssertEqual(put.url?.path, "/v1/sessions/ABC/speakers")
        XCTAssertEqual(put.httpMethod, "PUT")
        XCTAssertEqual(put.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(put.httpBody)
        XCTAssertEqual(String(decoding: body, as: UTF8.self), #"{"names":{"speaker 1":"Sam","speaker 6":"Sam"}}"#)

        let none = try XCTUnwrap(api.setSpeakers(id: "ABC", names: [:]).httpBody)
        XCTAssertEqual(String(decoding: none, as: UTF8.self), #"{"names":{}}"#)
    }

    func testSaveAnswers() {
        let saved = json(#"{\#(base),"speakers":{"speaker 1":"Sam"}}"#)
        XCTAssertEqual(
            HubResponse.speakerNames(status: 200, body: saved, sessionID: "a"),
            .saved(session("A", revision: 7, speakers: ["speaker 1": "Sam"])))
        XCTAssertEqual(HubResponse.speakerNames(status: 200, body: saved, sessionID: "B"), .failed(status: 200))
        XCTAssertEqual(HubResponse.speakerNames(status: 200, body: json("<html>"), sessionID: "A"), .failed(status: 200))

        XCTAssertEqual(
            HubResponse.speakerNames(
                status: 400, body: json(#"{"error":"unknown_speaker","message":"x","unknown":["speaker 9"]}"#),
                sessionID: "A"),
            .unknownSpeakers(["speaker 9"]))
        XCTAssertEqual(
            HubResponse.speakerNames(status: 400, body: json(#"{"error":"bad_name","message":"x"}"#), sessionID: "A"),
            .badName)
        XCTAssertEqual(
            HubResponse.speakerNames(status: 404, body: json(#"{"error":"not_ready","message":"x"}"#), sessionID: "A"),
            .notReady)
        XCTAssertEqual(
            HubResponse.speakerNames(
                status: 400, body: json(#"{"error":"bad_request","message":"body does not decode"}"#), sessionID: "A"),
            .rejected("body does not decode"))
        XCTAssertEqual(
            HubResponse.speakerNames(status: 404, body: json(#"{"error":"not_found"}"#), sessionID: "A"),
            .rejected("not_found"))
        XCTAssertEqual(HubResponse.speakerNames(status: 502, body: json("<html>"), sessionID: "A"), .failed(status: 502))
        XCTAssertEqual(HubResponse.speakerNames(status: 404, body: Data(), sessionID: "A"), .failed(status: 404))
    }
}

final class SpeakerNameTests: XCTestCase {
    func testShowsTheNameElseTheLabel() {
        let names = ["speaker 1": "Sam", "speaker 2": "  ", "room": "Team"]
        XCTAssertEqual(Transcript.displayName(for: "speaker 1", names: names), "Sam")
        XCTAssertEqual(Transcript.displayName(for: "speaker 2", names: names), "Speaker 2")
        XCTAssertEqual(Transcript.displayName(for: "speaker 3", names: names), "Speaker 3")
        XCTAssertEqual(Transcript.displayName(for: "room", names: names), "Team")
        XCTAssertNil(Transcript.displayName(for: "room", names: [:]))
        XCTAssertEqual(Transcript.displayName(for: "me", names: [:]), "You")
    }

    func testValidatesLikeTheHub() {
        XCTAssertNil(SpeakerName.problem("Sam"))
        XCTAssertNil(SpeakerName.problem(""))
        XCTAssertNil(SpeakerName.problem("Dr. Lée 🙂"))
        // A joined emoji has format characters, which are fine.
        XCTAssertNil(SpeakerName.problem("👩🏽\u{200D}⚕️"))
        XCTAssertNil(SpeakerName.problem(String(repeating: "a", count: 60)))
        XCTAssertNil(SpeakerName.problem("  " + String(repeating: "a", count: 60) + "  "))  // trimmed first
        XCTAssertEqual(SpeakerName.problem(String(repeating: "a", count: 61)), .tooLong)
        XCTAssertEqual(SpeakerName.problem("Sam\nLee"), .controlCharacter)
        XCTAssertEqual(SpeakerName.problem("Sam\n"), .controlCharacter)
        XCTAssertEqual(SpeakerName.problem("Sam\u{0007}"), .controlCharacter)
        XCTAssertEqual(SpeakerName.problem("Sam\u{2028}Lee"), .controlCharacter)
        XCTAssertEqual(SpeakerName.trimmed("  Sam  "), "Sam")
    }

    func testBodyNamesAreTrimmedAndEmptyOnesLeftOut() {
        XCTAssertEqual(
            SpeakerName.names(["speaker 1": " Sam ", "speaker 2": "", "speaker 3": "   ", "speaker 6": "Sam"]),
            ["speaker 1": "Sam", "speaker 6": "Sam"])
    }
}

final class SpeakerSummaryTests: XCTestCase {
    private let transcript = Transcript(
        engine: "", model: "", created_at: "",
        segments: [
            segment("speaker 2", 0, 1_000, "Hi all."),
            segment("speaker 1", 1_000, 4_000, "Morning."),
            segment("speaker 2", 4_000, 6_000, " "),
            segment("speaker 2", 6_000, 9_000, "First, the budget."),
            segment("speaker 2", 9_000, 10_000, "Then hiring."),
            segment("speaker 2", 10_000, 11_000, "And that's it."),
        ])

    func testLabelsInOrderOfFirstAppearance() {
        XCTAssertEqual(transcript.speakerLabels, ["speaker 2", "speaker 1"])
    }

    func testSummarizesWhatEachLabelSaid() {
        let summaries = transcript.speakerSummaries()
        XCTAssertEqual(summaries.map(\.label), ["speaker 2", "speaker 1"])
        XCTAssertEqual(summaries[0].segments, 5)
        XCTAssertEqual(summaries[0].spokenMs, 8_000)
        XCTAssertEqual(summaries[0].samples, ["Hi all.", "First, the budget.", "Then hiring."])  // blank line skipped
        XCTAssertEqual(summaries[1], SpeakerSummary(label: "speaker 1", segments: 1, spokenMs: 3_000, samples: ["Morning."]))
        XCTAssertEqual(transcript.speakerSummaries(samples: 2)[0].samples.count, 2)
    }

    func testFollowsTheHubsLabelsThenAnyOthers() {
        let summaries = transcript.speakerSummaries(labels: ["speaker 1", "speaker 3"])
        XCTAssertEqual(summaries.map(\.label), ["speaker 1", "speaker 3", "speaker 2"])
        XCTAssertEqual(summaries[1], SpeakerSummary(label: "speaker 3"))
    }
}

final class SpeakerSyncTests: XCTestCase {
    func testLaterListWithNewNamesReplacesTheCachedSession() {
        var state = HubSyncState(revision: 5, sessions: ["A": session("A", revision: 5)], catalog: "C")
        XCTAssertFalse(
            state.apply(
                HubSessionList(
                    sessions: [session("A", revision: 8, speakers: ["speaker 1": "Sam"])], revision: 8, catalog: "C"),
                after: 5))
        XCTAssertEqual(state.sessions["A"]?.speakers, ["speaker 1": "Sam"])

        // Names removed on another device come through too.
        _ = state.apply(HubSessionList(sessions: [session("A", revision: 9)], revision: 9, catalog: "C"), after: 8)
        XCTAssertEqual(state.sessions["A"]?.speakers, [:])
    }

    func testSavedSessionIsTakenUnlessOlder() {
        var state = HubSyncState(revision: 5, sessions: ["A": session("A", revision: 5)])
        XCTAssertTrue(state.update(session("A", revision: 6, speakers: ["speaker 1": "Sam"])))
        XCTAssertEqual(state.sessions["A"]?.speakers, ["speaker 1": "Sam"])
        XCTAssertFalse(state.update(session("A", revision: 4)))
        XCTAssertEqual(state.sessions["A"]?.revision, 6)
        XCTAssertEqual(state.revision, 5)  // the cursor moves only with a list
    }

    func testSummaryCarriesNamesAndSearchFindsThem() {
        let rows = RecordingSummary.merge(local: [], hub: [session("A", revision: 1, speakers: ["speaker 1": "Dr. Lee"])])
        XCTAssertEqual(rows[0].speakers, ["speaker 1": "Dr. Lee"])
        XCTAssertTrue(rows[0].searchText.contains("dr. lee"))
    }
}
