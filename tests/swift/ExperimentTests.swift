import XCTest
@testable import VirtualKeyboardCore

final class ExperimentTests: XCTestCase {
    private func legacyCatalog() -> ExperimentTaskCatalog? {
        guard let catalog = ExperimentTaskCatalog.bundled() else { return nil }
        return ExperimentTaskCatalog(configurationVersion: "sample-1",
            tasks: catalog.tasks.filter { ["task_a", "task_b"].contains($0.taskID) })
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ExperimentTests-\(UUID())")
    }

    private func exportedRows(_ record: ExperimentRecord) -> [[String: String]] {
        let rows = ExperimentExporter.sessionCSV(record).components(separatedBy: "\r\n")
            .filter { !$0.isEmpty }.map { String($0.dropFirst().dropLast()).components(separatedBy: "\",\"") }
        return rows.dropFirst().map { Dictionary(uniqueKeysWithValues: zip(rows[0], $0)) }
    }

    @MainActor func testFourGroupsBalanceTasksWithinEachMethodAndPeriod() throws {
        let catalog = try XCTUnwrap(legacyCatalog())
        var firstPeriod: [String: Int] = [:]
        var allSessions: [String: Int] = [:]
        for number in 1...8 {
            let assignment = try ExperimentAssignment(participant: ParticipantID(String(format: "P%03d", number)), catalog: catalog)
            XCTAssertEqual(assignment.designVersion, "counterbalanced_4_group_v1")
            firstPeriod[assignment.methods[0].rawValue + ":" + assignment.taskIDs[0], default: 0] += 1
            for index in 0..<2 {
                allSessions[assignment.methods[index].rawValue + ":" + assignment.taskIDs[index], default: 0] += 1
            }
        }
        XCTAssertEqual(firstPeriod.count, 4)
        XCTAssertTrue(firstPeriod.values.allSatisfy { $0 == 2 })
        XCTAssertEqual(allSessions.count, 4)
        XCTAssertTrue(allSessions.values.allSatisfy { $0 == 4 })
    }

    @MainActor func testStoppedTimerExcludesOutcomeEntryAndSurvivesRestart() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P002", catalog: XCTUnwrap(legacyCatalog()))
        XCTAssertThrowsError(try store.stopTaskTimer(participantID: "P002"))
        try store.startSession(participantID: "P002", now: Date(timeIntervalSince1970: 1000), uptime: 100)
        try store.stopTaskTimer(participantID: "P002", now: Date(timeIntervalSince1970: 1012), uptime: 112)
        try store.stopTaskTimer(participantID: "P002", uptime: 500)
        let restored = ExperimentStore(directory: directory)
        XCTAssertEqual(restored.record(for: "P002")?.sessions[0].durationSeconds, 12)
        // Even after a reboot, an already finalized interval must remain valid.
        try restored.resumeInterruptedSession(participantID: "P002", uptime: 5)
        try restored.completeTask(participantID: "P002", outcome: .completed, correctionCount: 2,
                                  now: Date(timeIntervalSince1970: 1200), uptime: 20)
        let session = try XCTUnwrap(restored.record(for: "P002")).sessions[0]
        XCTAssertEqual(session.durationSeconds, 12)
        XCTAssertEqual(session.endedAt, Date(timeIntervalSince1970: 1012))
        XCTAssertEqual(session.correctionCount, 2)
        XCTAssertFalse(session.timingInvalid)
    }

    @MainActor func testLegacyAssignmentLoadsUnchangedAndIsIdentifiedInExport() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P002", catalog: XCTUnwrap(legacyCatalog()))
        let file = directory.appendingPathComponent("P002_experiment.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var assignment = try XCTUnwrap(json["assignment"] as? [String: Any])
        assignment.removeValue(forKey: "designVersion")
        assignment["taskIDs"] = ["task_b", "task_a"]
        json["assignment"] = assignment
        var sessions = try XCTUnwrap(json["sessions"] as? [[String: Any]])
        sessions[0]["task_id"] = "task_b"; sessions[1]["task_id"] = "task_a"
        json["sessions"] = sessions
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let restored = ExperimentStore(directory: directory)
        let record = try XCTUnwrap(restored.record(for: "P002"))
        XCTAssertEqual(record.assignment.taskIDs, ["task_b", "task_a"])
        XCTAssertNil(record.assignment.designVersion)
        XCTAssertEqual(exportedRows(record)[0]["assignment_design"], "legacy_confounded_v1")
        XCTAssertTrue(ExperimentExporter.summary(for: record).contains("confounds task with method"))
    }

    @MainActor func testCSVExportsRatesMissingnessAndDescriptiveImprovement() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P001", catalog: XCTUnwrap(legacyCatalog()))
        try store.startSession(participantID: "P001", uptime: 100)
        try store.stopTaskTimer(participantID: "P001", uptime: 160)
        try store.completeTask(participantID: "P001", outcome: .completed, correctionCount: nil,
                               missingReason: "not_observed", uptime: 200)
        try store.saveSessionQuestionnaire(participantID: "P001", fatigue: 6, usability: 4)
        try store.startSession(participantID: "P001", uptime: 300)
        store.recordEvent(participantID: "P001", type: "shortcut", target: "command", uptime: 310)
        try store.stopTaskTimer(participantID: "P001", uptime: 330)
        // Late transport/UI callbacks during annotation must not change task metrics.
        store.recordEvent(participantID: "P001", type: "shortcut", target: "command", uptime: 340)
        store.recordEvent(participantID: "P001", type: "communication_error", target: "text", uptime: 350)
        try store.completeTask(participantID: "P001", outcome: .completed, correctionCount: 0, uptime: 400)
        let record = try XCTUnwrap(store.record(for: "P001"))
        let rows = exportedRows(record)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0]["duration_seconds"], "60.000")
        XCTAssertEqual(rows[0]["input_speed_cpm"], "27.000")
        XCTAssertEqual(rows[1]["input_speed_cpm"], "54.000")
        XCTAssertEqual(rows[0]["correction_count"], "")
        XCTAssertEqual(rows[0]["correction_missing_reason"], "not_observed")
        XCTAssertEqual(rows[0]["operation_count"], "")
        XCTAssertEqual(rows[0]["operation_missing_reason"], "not_observed")
        XCTAssertEqual(rows[0]["communication_error_count"], "")
        XCTAssertEqual(rows[1]["operation_count"], "1")
        XCTAssertEqual(rows[1]["communication_error_count"], "0")
        let summary = ExperimentExporter.summary(for: record)
        XCTAssertTrue(summary.contains("speed change (descriptive): +100.0%"))
        XCTAssertTrue(summary.contains("time reduction (descriptive): +50.0%"))
        XCTAssertEqual(record.events.filter { $0.eventType == "input_stopped" }.count, 2)
        store.flush()
    }

    @MainActor func testFailedAndClockInvalidTasksNeverExportMisleadingRates() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P001", catalog: XCTUnwrap(legacyCatalog()))
        try store.startSession(participantID: "P001", uptime: 100)
        try store.completeTask(participantID: "P001", outcome: .failed, correctionCount: 0, uptime: 110)
        var record = try XCTUnwrap(store.record(for: "P001"))
        XCTAssertEqual(exportedRows(record)[0]["input_speed_cpm"], "")
        XCTAssertEqual(exportedRows(record)[0]["input_speed_missing_reason"], "task_not_completed")
        record.sessions[0].outcome = .completed
        record.sessions[0].durationSeconds = nil; record.sessions[0].timingInvalid = true
        XCTAssertEqual(exportedRows(record)[0]["duration_missing_reason"], "clock_invalid")
        XCTAssertEqual(exportedRows(record)[0]["input_speed_cpm"], "")
        record.sessions[0].durationSeconds = 0
        XCTAssertEqual(exportedRows(record)[0]["input_speed_missing_reason"], "nonpositive_duration")
        XCTAssertFalse(ExperimentExporter.summary(for: record).contains("speed change (descriptive)"))
    }

    @MainActor func testParticipantValidationAndCounterbalancedAssignments() throws {
        let catalog = try XCTUnwrap(legacyCatalog())
        XCTAssertTrue(catalog.isValid)
        XCTAssertEqual(catalog.task(id: "task_a")?.expectedCharacterCount, 27)
        XCTAssertEqual(catalog.task(id: "task_b")?.expectedCharacterCount, 27)

        let p1 = try ParticipantID("P001")
        let p2 = try ParticipantID("P002")
        let p3 = try ParticipantID("p003")
        let p4 = try ParticipantID("P004")
        XCTAssertEqual(p3.value, "P003")
        XCTAssertEqual(try ExperimentAssignment(participant: p1, catalog: catalog).methods,
                       [.conventional, .assistiveInput])
        XCTAssertEqual(try ExperimentAssignment(participant: p1, catalog: catalog).taskIDs, ["task_a", "task_b"])
        XCTAssertEqual(try ExperimentAssignment(participant: p2, catalog: catalog).methods,
                       [.assistiveInput, .conventional])
        XCTAssertEqual(try ExperimentAssignment(participant: p2, catalog: catalog).taskIDs, ["task_a", "task_b"])
        XCTAssertEqual(try ExperimentAssignment(participant: p3, catalog: catalog).methods,
                       [.conventional, .assistiveInput])
        XCTAssertEqual(try ExperimentAssignment(participant: p4, catalog: catalog).methods,
                       [.assistiveInput, .conventional])

        for value in ["", "P000", "P1000", "001", "P01A"] {
            XCTAssertThrowsError(try ParticipantID(value), "\(value) must be rejected")
        }
        XCTAssertThrowsError(try JSONDecoder().decode(ParticipantID.self,
            from: Data(#"{"value":"P000"}"#.utf8)))
    }

    @MainActor func testWorkflowPersistsOutcomesQuestionnairesAndRejectsSkippedSteps() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let catalog = try XCTUnwrap(legacyCatalog())
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P001", catalog: catalog)
        XCTAssertEqual(store.nextParticipantID, "P002")
        XCTAssertThrowsError(try store.create(participantID: "P001", catalog: catalog))
        XCTAssertThrowsError(try store.saveSessionQuestionnaire(participantID: "P001", fatigue: 5, usability: 5))

        try store.startSession(participantID: "P001", uptime: 100)
        try store.completeTask(participantID: "P001", outcome: .completed, correctionCount: nil,
                               missingReason: "not_observed", uptime: 112)
        try store.completeTask(participantID: "P001", outcome: .completed, correctionCount: nil,
                               missingReason: "not_observed", uptime: 112)
        try store.saveSessionQuestionnaire(participantID: "P001", fatigue: 3, usability: 8)
        try store.startSession(participantID: "P001", uptime: 200)
        try store.completeTask(participantID: "P001", outcome: .aborted, correctionCount: 0, uptime: 207)
        try store.saveSessionQuestionnaire(participantID: "P001", fatigue: 4, usability: 6)
        try store.saveFinalQuestionnaire(participantID: "P001", preference: "assistive_input",
                                         comments: "入力しやすかった, \"助かった\"\nありがとう")

        let restored = ExperimentStore(directory: directory)
        let record = try XCTUnwrap(restored.record(for: "P001"))
        XCTAssertEqual(record.state, .completed)
        XCTAssertEqual(record.sessions[0].durationSeconds, 12)
        XCTAssertEqual(record.sessions[0].correctionMissingReason, "not_observed")
        XCTAssertEqual(record.sessions[1].outcome, .aborted)
        XCTAssertEqual(record.finalQuestionnaire?.comments, "入力しやすかった, \"助かった\"\nありがとう")
    }

    @MainActor func testInterruptedSessionRestoresWithoutDuplicateStart() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let catalog = try XCTUnwrap(legacyCatalog())
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P002", catalog: catalog)
        try store.startSession(participantID: "P002")
        store.flush()

        let restored = ExperimentStore(directory: directory)
        let record = try XCTUnwrap(restored.record(for: "P002"))
        XCTAssertTrue(record.sessions[0].interrupted)
        XCTAssertEqual(record.events.filter { $0.eventType == "session_started" }.count, 1)
        XCTAssertThrowsError(try restored.startSession(participantID: "P002"))
        try restored.resumeInterruptedSession(participantID: "P002")
        XCTAssertFalse(try XCTUnwrap(restored.record(for: "P002")).sessions[0].interrupted)
    }

    @MainActor func testRebootInvalidatesElapsedDuration() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let catalog = try XCTUnwrap(legacyCatalog())
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P005", catalog: catalog)
        // Simulate an earlier boot with uptime greater than the current process uptime.
        let previousUptime = ProcessInfo.processInfo.systemUptime + 3_600
        try store.startSession(participantID: "P005", now: Date(), uptime: previousUptime)

        let restored = ExperimentStore(directory: directory)
        let record = try XCTUnwrap(restored.record(for: "P005"))
        XCTAssertTrue(record.sessions[0].timingInvalid)
        XCTAssertNil(record.sessions[0].startedUptime)
        try restored.resumeInterruptedSession(participantID: "P005")
        try restored.completeTask(participantID: "P005", outcome: .aborted,
                                  correctionCount: nil, missingReason: "not_observed")
        XCTAssertNil(try XCTUnwrap(restored.record(for: "P005")).sessions[0].durationSeconds)
    }

    @MainActor func testUnreadableParticipantRecordIsPreservedAndIDNotReused() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let catalog = try XCTUnwrap(legacyCatalog())
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P007", catalog: catalog)
        let file = directory.appendingPathComponent("P007_experiment.json")
        try Data("unreadable".utf8).write(to: file)

        let restored = ExperimentStore(directory: directory)
        XCTAssertNotNil(restored.storageError)
        XCTAssertThrowsError(try restored.create(participantID: "P007", catalog: catalog))
        XCTAssertEqual(try Data(contentsOf: file), Data("unreadable".utf8))
    }

    func testCSVQuotesCommentsWithSpecialCharacters() {
        let csv = ExperimentExporter.csv([["header"], ["日本語, \"引用\"\nsecond line"]])
        XCTAssertTrue(csv.contains("\"日本語, \"\"引用\"\"\nsecond line\""))
    }

    @MainActor func testExportFailureDoesNotRemoveSavedCompletedRecord() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        let catalog = try XCTUnwrap(legacyCatalog())
        try store.create(participantID: "P006", catalog: catalog)
        try store.startSession(participantID: "P006")
        try store.completeTask(participantID: "P006", outcome: .aborted,
                               correctionCount: nil, missingReason: "not_observed")
        try store.saveSessionQuestionnaire(participantID: "P006", fatigue: 0, usability: 0)
        try store.startSession(participantID: "P006")
        try store.completeTask(participantID: "P006", outcome: .aborted,
                               correctionCount: nil, missingReason: "not_observed")
        try store.saveSessionQuestionnaire(participantID: "P006", fatigue: 0, usability: 0)
        try store.saveFinalQuestionnaire(participantID: "P006", preference: "no_preference", comments: nil)
        let blockedPath = directory.appendingPathComponent("not-a-directory")
        try Data("file".utf8).write(to: blockedPath)
        let saved = try XCTUnwrap(store.record(for: "P006"))
        XCTAssertThrowsError(try ExperimentExporter.makeArchive(for: saved, directory: blockedPath))
        XCTAssertEqual(store.record(for: "P006")?.state, .completed)
        XCTAssertEqual(store.record(for: "P006")?.exportStatus, "export_pending")
    }

    @MainActor func testExportArchiveUsesPseudonymousNameAndZipSignature() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        let catalog = try XCTUnwrap(legacyCatalog())
        try store.create(participantID: "P003", catalog: catalog)
        let record = try XCTUnwrap(store.record(for: "P003"))
        let archive = try ExperimentExporter.makeArchive(for: record, directory: directory,
                                                         exportDate: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(archive.lastPathComponent, "P003_experiment_v2.4_19700101.zip")
        XCTAssertEqual(Array(try Data(contentsOf: archive).prefix(4)), [0x50, 0x4b, 0x03, 0x04])
        XCTAssertTrue(ExperimentExporter.summary(for: record).contains("Participant: P003"))
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/unzip") {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-t", archive.path]
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let listing = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            XCTAssertTrue(listing.contains("session_summary.csv"))
            XCTAssertTrue(listing.contains("questionnaire.csv"))
            XCTAssertTrue(listing.contains("event_log.csv"))
        }
    }
}
