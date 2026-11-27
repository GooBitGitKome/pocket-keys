import Foundation

enum ExperimentExporter {
    static func makeArchive(for record: ExperimentRecord, directory: URL,
                            exportDate: Date = Date()) throws -> URL {
        let files: [(String, Data)] = [
            ("session_summary.csv", Data(sessionCSV(record).utf8)),
            ("questionnaire.csv", Data(questionnaireCSV(record).utf8)),
            ("event_log.csv", Data(eventCSV(record).utf8)),
            ("trial_summary.csv", Data(trialCSV(record).utf8))
        ]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd"
        let name = "\(record.participantID.value)_experiment_v\(record.experimentVersion)_\(formatter.string(from: exportDate)).zip"
        let url = directory.appendingPathComponent(name)
        #if os(iOS)
        try zip(files).write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try zip(files).write(to: url, options: .atomic)
        #endif
        return url
    }

    static func summary(for record: ExperimentRecord) -> String {
        let completed = record.primarySessions.filter { $0.outcome == .completed }.count
        var lines = ["Participant: \(record.participantID.value)",
                     "Experiment Version: \(record.experimentVersion)",
                     "Configuration: \(record.configurationVersion)", "", "Order:"]
        if record.isIndependent { lines.append("One unscored practice phrase per method; one measured block per method. Initial-use performance only.") }
        for session in record.primarySessions {
            lines.append("\(session.period). \(session.method.displayName) (\(session.taskID))")
        }
        lines += ["", "Task Completion Rate: \(completed)/2"]
        if record.assignment.designVersion == "ja_4genre_v1" {
            let trials = record.primarySessions.flatMap { $0.pcResults?.trials ?? [] }
            lines.append("Japanese trial completion: \(trials.filter { $0.outcome == "completed" }.count)/8")
            lines.append("Time = sum of PC start-to-finish intervals; reading, practice and annotation excluded.")
            lines.append("Accuracy = NFC Unicode scalar edits; width, punctuation and spaces are significant.")
            lines.append("Genre differences are exploratory. Original prompts require pilot validation.")
        }
        for session in record.allSessionAttempts {
            let speed = session.outcome == .completed && (session.durationSeconds ?? 0) > 0
                ? Double(session.expectedCharacterCount) / session.durationSeconds! * 60 : nil
            lines += ["", "Session \(session.period) / Attempt \(session.effectiveAttemptNumber) — \(session.method.displayName)",
                      "Attempt role: \(session.isPrimaryAttempt ? "primary" : (session.repeatReason?.rawValue ?? "repeat"))",
                      "Task: \(session.taskID)",
                      "Outcome: \(session.outcome?.rawValue ?? "Not available")",
                      "Completion Time: \(session.durationSeconds.map { String(format: "%.1f sec", $0) } ?? "Not available")",
                      "Characters: \(session.startedAt == nil ? "Not available" : String(session.expectedCharacterCount))",
                      "Input Speed: \(speed.map { String(format: "%.1f characters/min", $0) } ?? "Not available")",
                      "Corrections: \(session.correctionCount.map(String.init) ?? "Not available (\(session.correctionMissingReason ?? "not recorded"))")",
                      "Fatigue: \(session.questionnaire?.fatigue.map(String.init) ?? "Not available")/10",
                      "Usability: \(session.questionnaire?.usability.map(String.init) ?? "Not available")/10"]
        }
        if let preferred = record.finalQuestionnaire?.preferredMethod {
            let label = ExperimentMethod(rawValue: preferred)?.displayName ?? "No preference"
            lines += ["", "Preferred Method: \(label)"]
        }
        if let comments = record.finalQuestionnaire?.comments, !comments.isEmpty {
            lines += ["", "Comments:", comments]
        }
        lines += ["", "Assignment Design: \(record.assignment.designVersion ?? "legacy_confounded_v1")",
                  "Rates use expected task characters, not verified correct output.",
                  "Method comparison uses first attempts only; repeats are separate and may show learning effects."]
        if record.assignment.designVersion == nil {
            lines.append("Legacy assignment confounds task with method; do not attribute differences to method alone.")
        }
        if let conventional = record.primarySessions.first(where: { $0.method == .conventional }),
           let assistive = record.primarySessions.first(where: { $0.method == .assistiveInput }),
           conventional.outcome == .completed, assistive.outcome == .completed,
           let baseline = conventional.durationSeconds, let assisted = assistive.durationSeconds,
           baseline > 0, assisted > 0 {
            let baselineRate = Double(conventional.expectedCharacterCount) / baseline * 60
            let assistedRate = Double(assistive.expectedCharacterCount) / assisted * 60
            lines.append(String(format: "Task-normalized speed change (descriptive): %+.1f%%", (assistedRate / baselineRate - 1) * 100))
            if conventional.expectedCharacterCount == assistive.expectedCharacterCount {
                lines.append(String(format: "Completion time reduction (descriptive): %+.1f%%", (1 - assisted / baseline) * 100))
            }
        }
        for session in record.allSessionAttempts {
            if let results = session.pcResults {
                let errors = results.errorCount.map(String.init) ?? "Not available"
                let cer = results.characterErrorRate.map { String(format: "%.1f%%", $0 * 100) } ?? "Not available"
                lines.append("Session \(session.period) / Attempt \(session.effectiveAttemptNumber) / \(session.method.displayName): final edit errors = \(errors) (scored \(results.scoredTrialCount)/4); CER = \(cer)")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func sessionCSV(_ record: ExperimentRecord) -> String {
        var rows = [["schema_version", "experiment_version", "configuration_version", "participant_id",
                     "session_id", "period", "method", "task_id", "task_outcome", "start_timestamp_utc",
                     "end_timestamp_utc", "duration_seconds", "expected_character_count", "input_speed_cpm",
                     "correction_count", "correction_missing_reason", "fatigue_0_10", "usability_0_10",
                     "operation_count", "communication_error_count", "receiver_execution_duration_ms",
                     "latency_clock_basis", "assignment_design", "operation_missing_reason",
                     "communication_error_missing_reason", "duration_missing_reason", "input_speed_missing_reason", "measurement_clock_basis", "trial_results_missing_reason", "attempt_number", "is_primary_attempt", "repeat_reason"]]
        for session in record.allSessionAttempts {
            let duration = session.durationSeconds
            let expectedCount: Int? = session.startedAt == nil ? nil : session.expectedCharacterCount
            let speed = session.outcome == .completed && (duration ?? 0) > 0
                ? expectedCount.map { Double($0) / duration! * 60 } : nil
            let observed = session.method == .assistiveInput && session.startedAt != nil &&
                (!record.isIndependent || !record.events(for: session).isEmpty)
            let durationReason = duration == nil ? (session.timingInvalid ? "clock_invalid" : "not_available") : ""
            let speedReason = speed != nil ? "" : (session.outcome != .completed ? "task_not_completed" :
                (duration == nil ? durationReason : "nonpositive_duration"))
            rows.append([String(record.schemaVersion), record.experimentVersion, record.configurationVersion,
                record.participantID.value, session.sessionID, String(session.period), session.method.rawValue,
                session.taskID, session.outcome?.rawValue ?? "", iso(session.startedAt), iso(session.endedAt),
                duration.map { String(format: "%.3f", $0) } ?? "", expectedCount.map(String.init) ?? "",
                speed.map { String(format: "%.3f", $0) } ?? "", session.correctionCount.map(String.init) ?? "",
                session.correctionMissingReason ?? "", session.questionnaire?.fatigue.map(String.init) ?? "",
                session.questionnaire?.usability.map(String.init) ?? "",
                observed ? String(record.events(for: session).filter { $0.eventType == "shortcut" }.count) : "",
                observed ? String(record.events(for: session).filter { $0.eventType == "communication_error" }.count) : "",
                "", "wall_clock_unsynchronized", record.assignment.designVersion ?? "legacy_confounded_v1",
                observed ? "" : "not_observed", observed ? "" : "not_observed", durationReason, speedReason,
                session.pcResults == nil ? (record.assignment.designVersion == "ja_4genre_v1" ? "" : "iphone_monotonic") : "pc_monotonic",
                record.assignment.designVersion == "ja_4genre_v1" && session.pcResults == nil ? "pc_results_not_imported" : "", String(session.effectiveAttemptNumber),
                session.isPrimaryAttempt ? "true" : "false", session.repeatReason?.rawValue ?? ""])
        }
        return csv(rows)
    }

    static func trialCSV(_ record: ExperimentRecord) -> String {
        var rows = [["schema_version", "experiment_version", "configuration_version", "participant_id",
            "session_id", "period", "method", "set_id", "task_id", "position", "genre", "outcome",
            "duration_seconds", "expected_character_count", "response_character_count", "substitutions",
            "deletions", "insertions", "edit_error_count", "character_error_rate", "correction_count",
            "correction_missing_reason", "clock_basis", "normalization", "measurement_missing_reason", "input_speed_cpm", "attempt_number", "is_primary_attempt", "repeat_reason"]]
        for session in record.allSessionAttempts {
            guard let results = session.pcResults else {
                if let ids = record.assignment.trialTaskIDs?[session.period - 1] {
                    for (position, id) in ids.enumerated() {
                        rows.append([String(record.schemaVersion), record.experimentVersion, record.configurationVersion,
                            record.participantID.value, session.sessionID, String(session.period), session.method.rawValue,
                            session.taskID, id, String(position + 1), "", "", "", "", "", "", "", "", "", "", "", "", "", "", "pc_results_not_imported", "", String(session.effectiveAttemptNumber),
                            session.isPrimaryAttempt ? "true" : "false", session.repeatReason?.rawValue ?? ""])
                    }
                }
                continue
            }
            for trial in results.trials {
                let errorRate = trial.characterErrorRate
                rows.append([String(record.schemaVersion), record.experimentVersion, record.configurationVersion,
                    record.participantID.value, session.sessionID, String(session.period), session.method.rawValue,
                    session.taskID, trial.taskID, String(trial.position), trial.genre, trial.outcome,
                    trial.durationSeconds.map { String(format: "%.3f", $0) } ?? "", String(trial.expectedCharacterCount),
                    trial.responseCharacterCount.map(String.init) ?? "", trial.substitutions.map(String.init) ?? "",
                    trial.deletions.map(String.init) ?? "", trial.insertions.map(String.init) ?? "",
                    trial.errorCount.map(String.init) ?? "", errorRate.map { String(format: "%.6f", $0) } ?? "",
                    trial.correctionCount.map(String.init) ?? "", trial.correctionMissingReason ?? "",
                    results.clockBasis, results.normalization, trial.measurementMissingReason ?? (trial.outcome == "not_started" ? "not_started" : ""),
                    trial.inputSpeedCPM.map { String(format: "%.3f", $0) } ?? "", String(session.effectiveAttemptNumber),
                    session.isPrimaryAttempt ? "true" : "false", session.repeatReason?.rawValue ?? ""])
            }
        }
        return csv(rows)
    }

    private static func questionnaireCSV(_ record: ExperimentRecord) -> String {
        var rows = [["schema_version", "experiment_version", "configuration_version", "participant_id",
                     "questionnaire_type", "session_id", "method", "fatigue_0_10", "usability_0_10",
                     "preferred_method", "comments", "attempt_number", "is_primary_attempt", "repeat_reason"]]
        for session in record.allSessionAttempts {
            guard let form = session.questionnaire else { continue }
            rows.append([String(record.schemaVersion), record.experimentVersion, record.configurationVersion,
                record.participantID.value, "post_task", session.sessionID, session.method.rawValue,
                form.fatigue.map(String.init) ?? "", form.usability.map(String.init) ?? "", "", "", String(session.effectiveAttemptNumber),
                session.isPrimaryAttempt ? "true" : "false", session.repeatReason?.rawValue ?? ""])
        }
        if let form = record.finalQuestionnaire {
            rows.append([String(record.schemaVersion), record.experimentVersion, record.configurationVersion,
                record.participantID.value, "final", "", "", "", "", form.preferredMethod ?? "",
                form.comments ?? "", "", "true", ""])
        }
        return csv(rows)
    }

    private static func eventCSV(_ record: ExperimentRecord) -> String {
        var rows = [["schema_version", "experiment_version", "configuration_version", "participant_id",
                     "event_sequence", "event_id", "timestamp_utc", "elapsed_ms", "session_id", "task_id",
                     "method", "event_type", "event_target", "correlation_id", "metadata_json", "attempt_number"]]
        for event in record.events.sorted(by: { $0.sequence < $1.sequence }) {
            let metadata = (try? JSONSerialization.data(withJSONObject: event.metadata, options: [.sortedKeys]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            rows.append([String(record.schemaVersion), record.experimentVersion, record.configurationVersion,
                record.participantID.value, String(event.sequence), event.eventID.uuidString, iso(event.timestamp),
                event.elapsedMilliseconds.map(String.init) ?? "", event.sessionID ?? "", event.taskID ?? "",
                event.method?.rawValue ?? "", event.eventType, event.eventTarget,
                event.correlationID?.uuidString ?? "", metadata, event.sessionID == nil ? "" : (event.metadata["attempt_number"] ?? "1")])
        }
        return csv(rows)
    }

    static func csv(_ rows: [[String]]) -> String {
        rows.map { row in row.map { value in
            "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
        }.joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    private static func iso(_ date: Date?) -> String {
        guard let date else { return "" }
        return ISO8601DateFormatter().string(from: date)
    }

    // A small ZIP writer using stored entries avoids adding a runtime dependency.
    private static func zip(_ files: [(String, Data)]) -> Data {
        var output = Data()
        var central = Data()
        for (name, data) in files {
            let filename = Data(name.utf8)
            let crc = crc32(data)
            let offset = UInt32(output.count)
            output.appendLE(UInt32(0x04034b50)); output.appendLE(UInt16(20)); output.appendLE(UInt16(0))
            output.appendLE(UInt16(0)); output.appendLE(UInt16(0)); output.appendLE(UInt16(0))
            output.appendLE(crc); output.appendLE(UInt32(data.count)); output.appendLE(UInt32(data.count))
            output.appendLE(UInt16(filename.count)); output.appendLE(UInt16(0))
            output.append(filename); output.append(data)

            central.appendLE(UInt32(0x02014b50)); central.appendLE(UInt16(20)); central.appendLE(UInt16(20))
            central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0))
            central.appendLE(crc); central.appendLE(UInt32(data.count)); central.appendLE(UInt32(data.count))
            central.appendLE(UInt16(filename.count)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0))
            central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt32(0)); central.appendLE(offset)
            central.append(filename)
        }
        let centralOffset = UInt32(output.count)
        output.append(central)
        output.appendLE(UInt32(0x06054b50)); output.appendLE(UInt16(0)); output.appendLE(UInt16(0))
        output.appendLE(UInt16(files.count)); output.appendLE(UInt16(files.count))
        output.appendLE(UInt32(central.count)); output.appendLE(centralOffset); output.appendLE(UInt16(0))
        return output
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xedb88320 : crc >> 1 }
        }
        return crc ^ 0xffffffff
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
