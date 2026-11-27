import XCTest
@testable import VirtualKeyboardCore

final class JapaneseStudyTests: XCTestCase {
    private func fixture() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/japanese_study.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }
    private func resultsData(_ mutate: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var results = try XCTUnwrap(fixture()["pc_results"] as? [String: Any])
        mutate(&results)
        return try JSONSerialization.data(withJSONObject: results)
    }

    func testCrossLanguageDisplayedMetricsAndZeroOrMissingDurations() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/study_metrics.json")
        let cases = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        for item in cases {
            let expected = try XCTUnwrap(item["expected"] as? [String: Any])
            let results = try JSONDecoder().decode(ExperimentPCResults.self,
                from: JSONSerialization.data(withJSONObject: try XCTUnwrap(item["payload"])))
            let values: [String: Double?] = [
                "completed_trial_count": Double(results.completedTrialCount),
                "scored_trial_count": Double(results.scoredTrialCount),
                "duration_seconds": results.durationSeconds,
                "input_speed_cpm": results.inputSpeedCPM,
                "edit_error_count": results.errorCount.map(Double.init),
                "character_error_rate": results.characterErrorRate]
            for (key, value) in values {
                if expected[key] is NSNull { XCTAssertNil(value, key) }
                else { XCTAssertEqual(try XCTUnwrap(value), try XCTUnwrap(expected[key] as? Double), accuracy: 0.000001, key) }
            }
            for trial in results.trials where trial.durationSeconds == 0 || trial.outcome != "completed" {
                XCTAssertNil(trial.inputSpeedCPM)
            }
        }
    }

    @MainActor func testJapaneseCatalogAndCrossLanguageAssignments() throws {
        let catalog = try XCTUnwrap(ExperimentTaskCatalog.bundled())
        XCTAssertTrue(catalog.isValid)
        XCTAssertEqual(catalog.configurationVersion, "ja-short-v1")
        XCTAssertEqual(catalog.tasks.filter { $0.setID != nil }.count, 8)
        XCTAssertEqual(catalog.practiceTasks?.count, 2)
        let rows = try XCTUnwrap(fixture()["assignments"] as? [[String: Any]])
        for row in rows {
            let id = try ParticipantID(XCTUnwrap(row["participant_id"] as? String))
            let index = try XCTUnwrap(row["period"] as? Int) - 1
            let assignment = try ExperimentAssignment(participant: id, catalog: catalog)
            XCTAssertEqual(assignment.designVersion, "ja_4genre_v1")
            XCTAssertEqual(assignment.methods[index].rawValue, row["method"] as? String)
            XCTAssertEqual(assignment.taskIDs[index], row["task_id"] as? String)
            XCTAssertEqual(assignment.trialTaskIDs?[index], row["trial_task_ids"] as? [String])
            XCTAssertEqual(assignment.expectedCharacterCounts[index],
                assignment.trialTaskIDs?[index].reduce(0) { $0 + (catalog.task(id: $1)?.expectedCharacterCount ?? 0) })
        }
    }

    @MainActor func testPCImportPersistsPerTrialMetricsAndExcludesPhoneAndAnnotationTime() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P001", catalog: XCTUnwrap(ExperimentTaskCatalog.bundled()))
        try store.startSession(participantID: "P001", uptime: 10)
        XCTAssertThrowsError(try store.completeTask(participantID: "P001", outcome: .completed, correctionCount: 0))
        try store.importPCResults(participantID: "P001", data: resultsData())
        XCTAssertThrowsError(try store.importPCResults(participantID: "P001", data: resultsData()))
        let record = try XCTUnwrap(store.record(for: "P001"))
        XCTAssertTrue(record.isValid)
        XCTAssertEqual(record.state, .session1Questionnaire)
        XCTAssertEqual(record.sessions[0].durationSeconds, 100)
        XCTAssertEqual(record.sessions[0].pcResults?.trials[0].substitutions, 1)
        XCTAssertNil(record.sessions[0].correctionCount)
        XCTAssertEqual(record.sessions[0].correctionMissingReason, "not_observed")
        let restored = ExperimentStore(directory: directory)
        XCTAssertEqual(restored.record(for: "P001")?.sessions[0].pcResults?.trials.count, 4)
        let csv = ExperimentExporter.trialCSV(record)
        XCTAssertEqual(csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }.count, 9) // header + 8, pending included
        let fields = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
            .map { String($0.dropFirst().dropLast()).components(separatedBy: "\",\"") }
        XCTAssertTrue(fields.allSatisfy { $0.count == fields[0].count })
        XCTAssertTrue(csv.contains("pc_monotonic"))
        XCTAssertTrue(csv.contains("pc_results_not_imported"))
        XCTAssertFalse(csv.contains("明日は"))
        let archive = try ExperimentExporter.makeArchive(for: record, directory: directory)
        XCTAssertTrue(try Data(contentsOf: archive).range(of: Data("trial_summary.csv".utf8)) != nil)
        try store.saveSessionQuestionnaire(participantID: "P001", fatigue: 3, usability: 7)
        XCTAssertEqual(store.record(for: "P001")?.state, .session2Ready)
    }

    @MainActor func testMismatchedOrMalformedPCImportDoesNotAdvanceOrOverwrite() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P001", catalog: XCTUnwrap(ExperimentTaskCatalog.bundled()))
        try store.startSession(participantID: "P001")
        for (key, value) in [("participant_id", "P002"), ("session_id", "session_2"),
                             ("configuration_version", "sample-1"), ("method", "assistive_input"),
                             ("normalization", "NFKC"), ("clock_basis", "wall_clock")] {
            XCTAssertThrowsError(try store.importPCResults(participantID: "P001", data: resultsData { $0[key] = value }))
        }
        for invalid in ["reverse", "duplicate", "negative", "wrong_count", "partial"] {
            let data = try resultsData { result in
                var trials = result["trials"] as! [[String: Any]]
                switch invalid {
                case "reverse": trials.reverse()
                case "duplicate": trials[1] = trials[0]
                case "negative": trials[0]["duration_seconds"] = -1
                case "wrong_count": trials[0]["expected_character_count"] = Int.max
                default: trials.removeLast()
                }
                result["trials"] = trials
            }
            XCTAssertThrowsError(try store.importPCResults(participantID: "P001", data: data), invalid)
        }
        XCTAssertThrowsError(try store.importPCResults(participantID: "P001", data: Data(repeating: 0, count: 65537)))
        XCTAssertEqual(store.record(for: "P001")?.state, .session1Running)
        XCTAssertNil(store.record(for: "P001")?.sessions[0].pcResults)
        XCTAssertTrue(store.record(for: "P001")?.isValid == true)
    }

    @MainActor func testAbortedPCBlockKeepsUnstartedTrialsMissingAndCERIsExplicit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P001", catalog: XCTUnwrap(ExperimentTaskCatalog.bundled()))
        try store.startSession(participantID: "P001")
        let payload = try XCTUnwrap(fixture()["aborted_pc_results"] as? [String: Any])
        try store.importPCResults(participantID: "P001", data: JSONSerialization.data(withJSONObject: payload))
        let record = try XCTUnwrap(store.record(for: "P001"))
        XCTAssertTrue(record.isValid)
        XCTAssertEqual(record.sessions[0].outcome, .aborted)
        XCTAssertNil(record.sessions[0].durationSeconds)
        XCTAssertNil(record.sessions[0].pcResults?.trials[1].errorCount)
        let csv = ExperimentExporter.trialCSV(record)
        XCTAssertTrue(csv.contains("1.000000")) // Empty attempted answer deletes every target character.
        XCTAssertTrue(csv.contains("not_started"))
        XCTAssertFalse(ExperimentExporter.summary(for: record).contains("speed change (descriptive)"))
    }

    @MainActor func testInterruptedPCBlockCanImportAndAbortWithoutPhoneTiming() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P001", catalog: XCTUnwrap(ExperimentTaskCatalog.bundled()))
        try store.startSession(participantID: "P001")
        let restored = ExperimentStore(directory: directory)
        XCTAssertTrue(restored.record(for: "P001")?.sessions[0].interrupted == true)
        try restored.importPCResults(participantID: "P001", data: resultsData())
        try restored.saveSessionQuestionnaire(participantID: "P001", fatigue: 2, usability: 8)
        try restored.startSession(participantID: "P001")
        try restored.completeTask(participantID: "P001", outcome: .aborted,
                                  correctionCount: nil, missingReason: "not_observed")
        let record = try XCTUnwrap(restored.record(for: "P001"))
        XCTAssertNil(record.sessions[1].durationSeconds)
        XCTAssertTrue(ExperimentExporter.sessionCSV(record).contains("pc_results_not_imported"))
    }
}
