import XCTest
@testable import VirtualKeyboardCore

final class RepeatStudyTests: XCTestCase {
    private func results(sessionID: String, attempt: Int = 1) throws -> ExperimentPCResults {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/japanese_study.json")
        let fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var object = try XCTUnwrap(fixture["pc_results"] as? [String: Any])
        let catalog = try XCTUnwrap(ExperimentTaskCatalog.bundled())
        let assignment = try ExperimentAssignment(participant: ParticipantID("P001"), catalog: catalog)
        let index = sessionID == "session_1" ? 0 : 1
        object["session_id"] = sessionID; object["method"] = assignment.methods[index].rawValue
        object["task_id"] = assignment.taskIDs[index]
        if attempt > 1 { object["attempt_number"] = attempt }
        var rows = object["trials"] as! [[String: Any]]
        for position in rows.indices {
            let task = try XCTUnwrap(catalog.task(id: assignment.trialTaskIDs![index][position]))
            rows[position]["task_id"] = task.taskID; rows[position]["genre"] = task.genre
            rows[position]["expected_character_count"] = task.expectedCharacterCount
            rows[position]["response_character_count"] = task.expectedCharacterCount
            if index == 1 || attempt > 1 {
                rows[position]["duration_seconds"] = attempt > 1 ? 1 : 10
                rows[position]["substitutions"] = 0; rows[position]["deletions"] = 0; rows[position]["insertions"] = 0
            }
        }
        object["trials"] = rows
        return try JSONDecoder().decode(ExperimentPCResults.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @MainActor private func finish(_ store: ExperimentStore, sessionID: String) throws -> UUID {
        try store.startSession(participantID: "P001")
        try store.ensureSynchronizationID(participantID: "P001")
        let session = try XCTUnwrap(store.record(for: "P001")?.sessions.first { $0.sessionID == sessionID })
        let id = try XCTUnwrap(session.synchronizationID)
        try store.noteSynchronization(participantID: "P001", syncID: id, revision: 20)
        try store.acceptSynchronizedResults(participantID: "P001", syncID: id, results: results(sessionID: sessionID))
        try store.confirmSynchronization(participantID: "P001", syncID: id)
        try store.saveSessionQuestionnaire(participantID: "P001", fatigue: 1, usability: 8)
        return id
    }

    @MainActor func testRepeatRequestsAreRejectedAndHistoricalSchemaTwoRemainsReadable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P001", catalog: XCTUnwrap(ExperimentTaskCatalog.bundled()))
        _ = try finish(store, sessionID: "session_1")
        _ = try finish(store, sessionID: "session_2")
        try store.saveFinalQuestionnaire(participantID: "P001", preference: "no_preference", comments: nil)
        let original = try XCTUnwrap(store.record(for: "P001"))
        for sessionID in ["session_1", "session_2"] {
            XCTAssertThrowsError(try store.prepareRepeat(participantID: "P001", sessionID: sessionID, reason: .technicalRestart))
        }
        // Synthetic already-existing repeat history: not produced by the removed repeat action.
        var historical = original
        historical.schemaVersion = 2
        historical.previousAttempts = [historical.sessions[0]]
        historical.sessions[0].attemptNumber = 2
        historical.sessions[0].repeatReason = .additionalMeasurement
        historical.sessions[0].pcResults = try results(sessionID: "session_1", attempt: 2)
        historical.sessions[0].durationSeconds = historical.sessions[0].pcResults?.durationSeconds
        XCTAssertTrue(historical.isValid)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(historical).write(to: directory.appendingPathComponent("P001_experiment.json"))
        let restoredStore = ExperimentStore(directory: directory)
        let restored = try XCTUnwrap(restoredStore.record(for: "P001"))
        XCTAssertEqual(restored.schemaVersion, 2)
        XCTAssertEqual(restored.allSessionAttempts.count, 3)
        XCTAssertEqual(try encoder.encode(restored.primarySessions), try encoder.encode(historical.primarySessions))
        XCTAssertTrue(ExperimentExporter.trialCSV(restored).contains("additional_measurement"))
        XCTAssertTrue(ExperimentExporter.summary(for: restored).contains("Attempt 2"))
        XCTAssertThrowsError(try restoredStore.prepareRepeat(participantID: "P001", sessionID: "session_1", reason: .additionalMeasurement))
        XCTAssertEqual(restoredStore.record(for: "P001")?.allSessionAttempts.count, 3)
    }

    func testConventionalPhoneHasNoCompetingPrompt() {
        XCTAssertEqual(StudyPresentation.phonePrompt(method: .conventional, synchronizedPrompt: "別の文章"), "")
        XCTAssertEqual(StudyPresentation.phonePrompt(method: .assistiveInput, synchronizedPrompt: "同期された文章"), "同期された文章")
        XCTAssertTrue(StudyPresentation.pcGuidance.contains("PC画面を基準"))
    }

    @MainActor func testPreviouslyPreparedUnstartedRepeatCanReturnToStoredResults() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P001", catalog: XCTUnwrap(ExperimentTaskCatalog.bundled()))
        _ = try finish(store, sessionID: "session_1")
        _ = try finish(store, sessionID: "session_2")
        try store.saveFinalQuestionnaire(participantID: "P001", preference: "no_preference", comments: nil)
        var record = try XCTUnwrap(store.record(for: "P001"))
        let primary = record.primarySessions
        record.schemaVersion = 2; record.previousAttempts = [record.sessions[0]]
        record.repeatReturnState = .completed; record.state = .session1Ready
        record.sessions[0].attemptNumber = 2; record.sessions[0].repeatReason = .technicalRestart
        record.sessions[0].startedAt = nil; record.sessions[0].endedAt = nil
        record.sessions[0].startedUptime = nil; record.sessions[0].bootSessionEstimate = nil
        record.sessions[0].inputStoppedAt = nil; record.sessions[0].durationSeconds = nil
        record.sessions[0].outcome = nil; record.sessions[0].questionnaire = nil
        record.sessions[0].pcResults = nil; record.sessions[0].synchronizationID = nil
        record.sessions[0].synchronizationRevision = nil; record.sessions[0].synchronizationConfirmed = nil
        XCTAssertTrue(record.isValid)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(record).write(to: directory.appendingPathComponent("P001_experiment.json"))
        let restored = ExperimentStore(directory: directory)
        try restored.closePreparedLegacyRepeat(participantID: "P001")
        let finished = try XCTUnwrap(restored.record(for: "P001"))
        XCTAssertTrue(finished.isValid)
        XCTAssertEqual(finished.state, .completed)
        XCTAssertEqual(try encoder.encode(finished.primarySessions), try encoder.encode(primary))
        XCTAssertEqual(finished.allSessionAttempts.count, 3)
        XCTAssertNil(finished.sessions[0].startedAt)
        try restored.recordMailStatus(participantID: "P001", status: "mail_queued")
        XCTAssertThrowsError(try restored.prepareRepeat(participantID: "P001", sessionID: "session_1", reason: .technicalRestart))
    }
}
