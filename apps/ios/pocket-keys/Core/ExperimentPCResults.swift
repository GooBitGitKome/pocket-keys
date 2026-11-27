import Foundation

/// PC measurements contain aggregates only. Prompt and response text are never persisted here.
struct ExperimentTrialResult: Codable, Equatable {
    let taskID: String
    let position: Int
    let genre: String
    let outcome: String
    let durationSeconds: Double?
    let expectedCharacterCount: Int
    let responseCharacterCount: Int?
    let substitutions: Int?
    let deletions: Int?
    let insertions: Int?
    let correctionCount: Int?
    let correctionMissingReason: String?
    var measurementMissingReason: String? = nil

    var errorCount: Int? {
        guard let substitutions, let deletions, let insertions else { return nil }
        return substitutions + deletions + insertions
    }

    var inputSpeedCPM: Double? {
        guard outcome == "completed", let durationSeconds, durationSeconds > 0 else { return nil }
        return Double(expectedCharacterCount) / durationSeconds * 60
    }

    var characterErrorRate: Double? {
        errorCount.map { Double($0) / Double(expectedCharacterCount) }
    }

    var isValid: Bool {
        guard measurementMissingReason == nil ||
            (outcome == "not_started" && measurementMissingReason == "not_started") ||
            (outcome == "aborted" && measurementMissingReason == "interrupted_state_lost") else { return false }
        guard (1...4).contains(position), (1...1000).contains(expectedCharacterCount),
              ["completed", "failed", "aborted", "not_started"].contains(outcome),
              durationSeconds.map({ $0.isFinite && $0 >= 0 && $0 <= 86400 }) ?? (outcome == "not_started" || (outcome == "aborted" && measurementMissingReason == "interrupted_state_lost")),
              correctionCount.map({ (0...1_000_000).contains($0) }) ?? (correctionMissingReason == "not_observed"),
              correctionCount == nil || correctionMissingReason == nil else { return false }
        if outcome == "not_started" || (outcome == "aborted" && measurementMissingReason == "interrupted_state_lost") {
            return durationSeconds == nil && responseCharacterCount == nil &&
                substitutions == nil && deletions == nil && insertions == nil && correctionCount == nil
        }
        guard let responseCharacterCount, (0...10000).contains(responseCharacterCount),
              let substitutions, let deletions, let insertions,
              (0...expectedCharacterCount).contains(substitutions),
              (0...(expectedCharacterCount - substitutions)).contains(deletions),
              (0...responseCharacterCount).contains(insertions) else { return false }
        return responseCharacterCount == expectedCharacterCount - deletions + insertions
    }

    enum CodingKeys: String, CodingKey {
        case taskID = "task_id", position, genre, outcome
        case durationSeconds = "duration_seconds", expectedCharacterCount = "expected_character_count"
        case responseCharacterCount = "response_character_count", substitutions, deletions, insertions
        case correctionCount = "correction_count", correctionMissingReason = "correction_missing_reason"
        case measurementMissingReason = "measurement_missing_reason"
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(taskID, forKey: .taskID)
        try values.encode(position, forKey: .position)
        try values.encode(genre, forKey: .genre)
        try values.encode(outcome, forKey: .outcome)
        try values.encode(expectedCharacterCount, forKey: .expectedCharacterCount)
        // PC aggregate schema requires explicit nulls. Synthesized Codable would omit them.
        try values.encode(durationSeconds, forKey: .durationSeconds)
        try values.encode(responseCharacterCount, forKey: .responseCharacterCount)
        try values.encode(substitutions, forKey: .substitutions)
        try values.encode(deletions, forKey: .deletions)
        try values.encode(insertions, forKey: .insertions)
        try values.encode(correctionCount, forKey: .correctionCount)
        try values.encode(correctionMissingReason, forKey: .correctionMissingReason)
        try values.encodeIfPresent(measurementMissingReason, forKey: .measurementMissingReason)
    }
}

struct ExperimentPCResults: Codable, Equatable {
    let resultSchemaVersion: Int
    let configurationVersion: String
    let participantID: String
    let sessionID: String
    let method: ExperimentMethod
    let taskID: String
    let clockBasis: String
    let normalization: String
    let trials: [ExperimentTrialResult]
    var attemptNumber: Int? = nil
    var measurementID: UUID? = nil
    var startTimestampUTC: String? = nil
    var endTimestampUTC: String? = nil

    var durationSeconds: Double? {
        guard trials.allSatisfy({ $0.durationSeconds != nil }) else { return nil }
        return trials.reduce(0) { $0 + ($1.durationSeconds ?? 0) }
    }
    var completedTrialCount: Int { trials.filter { $0.outcome == "completed" }.count }
    var scoredTrialCount: Int { trials.filter { $0.errorCount != nil }.count }
    var errorCount: Int? {
        let counts = trials.compactMap(\.errorCount)
        return counts.isEmpty ? nil : counts.reduce(0, +)
    }
    var characterErrorRate: Double? {
        let scored = trials.filter { $0.errorCount != nil }
        guard let errorCount, !scored.isEmpty else { return nil }
        return Double(errorCount) / Double(scored.reduce(0) { $0 + $1.expectedCharacterCount })
    }
    var inputSpeedCPM: Double? {
        guard trials.count == 4, completedTrialCount == 4,
              let durationSeconds, durationSeconds > 0 else { return nil }
        return Double(trials.reduce(0) { $0 + $1.expectedCharacterCount }) / durationSeconds * 60
    }

    var outcome: ExperimentTaskOutcome {
        if trials.allSatisfy({ $0.outcome == "completed" }) { return .completed }
        return trials.contains(where: { $0.outcome == "aborted" || $0.outcome == "not_started" }) ? .aborted : .failed
    }
    var correctionCount: Int? {
        guard trials.allSatisfy({ $0.correctionCount != nil }) else { return nil }
        return trials.reduce(0) { $0 + ($1.correctionCount ?? 0) }
    }

    func matches(record: ExperimentRecord, index: Int, session suppliedSession: ExperimentSessionRecord? = nil) -> Bool {
        guard record.sessions.indices.contains(index) else { return false }
        let session = suppliedSession ?? record.sessions[index]
        guard record.assignment.designVersion == "ja_4genre_v1", (0..<2).contains(index),
              resultSchemaVersion == (record.isIndependent ? 2 : 1), configurationVersion == record.configurationVersion,
              participantID == record.participantID.value,
              sessionID == session.sessionID, method == session.method,
              (attemptNumber ?? 1) == session.effectiveAttemptNumber,
              taskID == session.taskID, clockBasis == "pc_monotonic",
              normalization == "NFC_unicode_scalars_exact", trials.count == 4,
              trials.map(\.taskID) == record.assignment.trialTaskIDs?[index],
              trials.enumerated().allSatisfy({ $0.element.position == $0.offset + 1 && $0.element.isValid }),
              trials.reduce(0, { $0 + $1.expectedCharacterCount }) == session.expectedCharacterCount,
              let catalog = ExperimentTaskCatalog.bundled(configurationVersion: record.configurationVersion) else { return false }
        if record.isIndependent {
            guard measurementID != nil, let endTimestampUTC, let end = ISO8601DateFormatter().date(from: endTimestampUTC),
                  session.synchronizationID == nil || session.synchronizationID == measurementID,
                  startTimestampUTC.map({ ISO8601DateFormatter().date(from: $0) != nil }) ?? true else { return false }
            if let startTimestampUTC, let start = ISO8601DateFormatter().date(from: startTimestampUTC), start > end { return false }
            if trials.contains(where: { $0.outcome != "not_started" }), startTimestampUTC == nil { return false }
        } else if trials.contains(where: { $0.measurementMissingReason != nil }) { return false }
        return trials.allSatisfy { trial in
            guard let task = catalog.task(id: trial.taskID) else { return false }
            return trial.genre == task.genre && trial.expectedCharacterCount == task.expectedCharacterCount
        }
    }

    enum CodingKeys: String, CodingKey {
        case resultSchemaVersion = "result_schema_version", configurationVersion = "configuration_version"
        case participantID = "participant_id", sessionID = "session_id", method, taskID = "task_id"
        case clockBasis = "clock_basis", normalization, trials, attemptNumber = "attempt_number"
        case measurementID = "measurement_id", startTimestampUTC = "start_timestamp_utc", endTimestampUTC = "end_timestamp_utc"
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(resultSchemaVersion, forKey: .resultSchemaVersion)
        try values.encode(configurationVersion, forKey: .configurationVersion)
        try values.encode(participantID, forKey: .participantID)
        try values.encode(sessionID, forKey: .sessionID)
        try values.encode(method, forKey: .method)
        try values.encode(taskID, forKey: .taskID)
        try values.encode(clockBasis, forKey: .clockBasis)
        try values.encode(normalization, forKey: .normalization)
        try values.encode(trials, forKey: .trials)
        try values.encodeIfPresent(attemptNumber, forKey: .attemptNumber)
        if resultSchemaVersion == 2 {
            try values.encode(measurementID?.uuidString.lowercased(), forKey: .measurementID)
            try values.encode(startTimestampUTC, forKey: .startTimestampUTC)
            try values.encode(endTimestampUTC, forKey: .endTimestampUTC)
        }
    }
}
