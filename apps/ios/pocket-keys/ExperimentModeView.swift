import SwiftUI
import UIKit
import UniformTypeIdentifiers
import MessageUI

@MainActor struct ExperimentModeView: View {
    @ObservedObject var store: ExperimentStore
    @ObservedObject var model: KeyboardModel
    @Environment(\.dismiss) private var dismiss
    @State private var participantInput = ""
    @State private var errorMessage: String?
    @State private var fatigue = 0.0
    @State private var usability = 5.0
    @State private var corrections = ""
    @State private var correctionNotRecorded = false
    @State private var outcome: ExperimentTaskOutcome = .completed
    @State private var preference = "no_preference"
    @State private var comments = ""
    @State private var showStartConfirmation = false
    @State private var showOutcomeConfirmation = false
    @State private var showPCImport = false
    @State private var showBlockAbort = false
    @State private var showShare = false
    @State private var showMail = false
    @State private var mailAttachment: Data?
    @State private var mailStatus = ""
    @State private var exportParticipantID = ""
    @State private var questionnaireSessionID: String?
    @State private var archiveURL: URL?
    @State private var shareSummary = ""

    private var selectedRecord: ExperimentRecord? {
        guard let id = store.selectedParticipantID else { return nil }
        return store.record(for: id)
    }
    private var catalog: ExperimentTaskCatalog? { ExperimentTaskCatalog.bundled(configurationVersion: "ja-short-v2") }
    private var runningSession: ExperimentSessionRecord? {
        selectedRecord?.sessions.first(where: { $0.startedAt != nil && $0.endedAt == nil })
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(PocketAppearance.onError).font(.body)
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(PocketAppearance.error).clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    if let record = selectedRecord {
                        recordFlow(record)
                    } else {
                        participantPicker
                    }
                }
                .padding(20)
                .frame(maxWidth: 620, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(PocketAppearance.canvas)
            .navigationTitle("Experiment Mode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("戻る") { dismiss() }.frame(minHeight: 44)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if selectedRecord != nil {
                        Button("参加者一覧") { store.select(nil); errorMessage = nil }.frame(minHeight: 44)
                    }
                }
            }
            .fileImporter(isPresented: $showPCImport, allowedContentTypes: [.json]) { result in
                importPCFile(result)
            }
            .confirmationDialog("PC結果を取り込まずに、この4問を中止しますか？", isPresented: $showBlockAbort, titleVisibility: .visible) {
                Button("中止して質問票へ", role: .destructive) {
                    if let record = selectedRecord, let session = runningSession {
                        corrections = ""; correctionNotRecorded = true; outcome = .aborted
                        finishTask(record, session: session)
                    }
                }
                Button("戻る", role: .cancel) { }
            }
            .sheet(isPresented: $showMail) {
                if let archiveURL, let mailAttachment {
                    ExperimentMailSheet(participantID: exportParticipantID, summary: shareSummary,
                        attachment: mailAttachment, filename: archiveURL.lastPathComponent) { result in
                        let status: String
                        switch result {
                        case .sent: status = "mail_queued"; mailStatus = "メール送信キューへ登録しました。到達はメールアプリで確認してください。"
                        case .saved: status = "mail_draft"; mailStatus = "メールを下書きに保存しました。"
                        case .cancelled: status = "mail_cancelled"; mailStatus = "メール作成をキャンセルしました。結果は保存されています。"
                        default: status = "mail_failed"; mailStatus = "メール作成に失敗しました。保存済み結果から再度送付できます。"
                        }
                        do { try store.recordMailStatus(participantID: exportParticipantID, status: status) }
                        catch { show(error) }
                        showMail = false
                    }
                }
            }
            .sheet(isPresented: $showShare) {
                if let archiveURL {
                    ExperimentShareSheet(items: [ExperimentSummaryShareItem(summary: shareSummary,
                        participantID: exportParticipantID), archiveURL]) { completed in
                        if completed {
                            do { try store.setExported(participantID: exportParticipantID) } catch { show(error) }
                        }
                        showShare = false
                    }
                    .ignoresSafeArea()
                }
            }
            .alert("入力欄を消去して開始しますか？", isPresented: $showStartConfirmation) {
                Button("キャンセル", role: .cancel) { }
                Button("消去して開始") { startSelectedSession(clearDraft: true) }
            } message: {
                Text("通常利用で入力中の文章が残っています。実験データへ混ざらないよう、入力欄を消去してから開始します。")
            }
            .confirmationDialog("この課題を\(outcome == .failed ? "失敗" : "中止")として記録しますか？",
                                isPresented: $showOutcomeConfirmation, titleVisibility: .visible) {
                Button("記録して終了", role: .destructive) {
                    if let record = selectedRecord, let session = runningSession {
                        finishTask(record, session: session)
                    }
                }
                Button("戻る", role: .cancel) { }
            }
            .onChange(of: store.selectedParticipantID) { _ in questionnaireSessionID = nil; mailStatus = ""; syncModelWithSelectedRecord() }
        }
        .onAppear { store.independentStudyEnabled = true; syncModelWithSelectedRecord() }
    }

    private func syncModelWithSelectedRecord() {
        guard let record = selectedRecord, !record.isIndependent,
              (record.state == .session1Running || record.state == .session2Running) else { return }
        if runningSession?.interrupted == true {
            model.experimentTextMode = false
            model.experimentInputBlocked = true
            model.experimentEventHandler = nil
        } else {
            configureModel(for: record, enabled: runningSession?.method == .assistiveInput)
        }
    }

    private var participantPicker: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let storageError = store.storageError {
                Text(storageError).foregroundStyle(PocketAppearance.onError)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(PocketAppearance.error).clipShape(RoundedRectangle(cornerRadius: 12))
            }
            participantPickerContents
        }
    }

    @ViewBuilder private var participantPickerContents: some View {
        Text("実験参加者").font(.title2.bold()).accessibilityAddTraits(.isHeader)
        Text("氏名などの直接識別情報は入力しません。参加者 ID の数字部分で順序と課題を自動割当します。")
            .font(.body).foregroundStyle(PocketAppearance.secondary)
        HStack(spacing: 10) {
            PocketTextField("P001", text: $participantInput)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                .textFieldStyle(.roundedBorder).font(.title3.monospaced())
                .accessibilityLabel("参加者 ID")
            Button("次の ID") { participantInput = store.nextParticipantID ?? "" }
                .buttonStyle(PocketButtonStyle()).frame(minHeight: 48)
        }
        Button("実験を作成") { createRecord() }
            .buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity, minHeight: 54)
            .disabled(catalog == nil)

        if !store.records.isEmpty {
            Text("保存済み実験").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(store.records.reversed(), id: \.participantID.value) { record in
                Button {
                    store.select(record.participantID.value)
                    errorMessage = nil
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.participantID.value).font(.headline)
                            Text(record.isIndependent ? "測定終了 \(record.sessions.filter { $0.endedAt != nil }.count)/2方式" : stateLabel(record.state)).font(.subheadline).foregroundStyle(PocketAppearance.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(PocketAppearance.secondary)
                    }
                    .padding(14).frame(maxWidth: .infinity, minHeight: 60)
                    .background(PocketAppearance.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(PocketButtonStyle(kind: .row, padding: 0))
            }
        }
        if catalog == nil {
            Text("課題設定を読み込めません。設定ファイルを確認してください。")
                .foregroundStyle(PocketAppearance.onError)
        }
    }

    @ViewBuilder private func recordFlow(_ record: ExperimentRecord) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Participant: \(record.participantID.value)").font(.title2.bold())
                Text("Experiment Version: \(record.experimentVersion)").font(.subheadline)
            }
            Spacer()
            Text(record.isIndependent ? "測定終了 \(record.sessions.filter { $0.endedAt != nil }.count)/2方式" : stateLabel(record.state)).font(.caption.weight(.semibold))
                .padding(8).background(PocketAppearance.selection).clipShape(Capsule())
        }

        if record.isIndependent {
            independentFlow(record)
        } else if record.repeatReturnState != nil && record.sessions.contains(where: {
            !$0.isPrimaryAttempt && $0.startedAt == nil && $0.endedAt == nil
        }) {
            Text("旧版で準備されていた再測定は開始しません。保存済みの初回結果と履歴を保持して結果画面へ戻れます。")
            Button("保存済みの初回結果へ戻る") {
                do { try store.closePreparedLegacyRepeat(participantID: record.participantID.value) }
                catch { show(error) }
            }.buttonStyle(PocketButtonStyle(kind: .primary))
        } else {
        switch record.state {
        case .session1Ready, .session2Ready:
            sessionReady(record)
        case .session1Running, .session2Running:
            if let session = runningSession {
                if session.interrupted { interruptedSession(record, session: session) }
                else if record.assignment.designVersion == "ja_4genre_v1" { runningBlock(record, session: session) }
                else { runningTask(record, session: session) }
            } else {
                Text("セッション状態を復元できません。実験担当者が記録を確認してください。")
                    .foregroundStyle(PocketAppearance.onError)
            }
        case .session1Questionnaire, .session2Questionnaire:
            sessionQuestionnaire(record)
        case .finalQuestionnaire:
            finalQuestionnaire(record)
        case .completed, .exportPending, .exported:
            resultPreview(record)
        }
        }
        if let storageError = store.storageError {
            Text(storageError).foregroundStyle(PocketAppearance.onError).accessibilityAddTraits(.updatesFrequently)
        }
    }

    @ViewBuilder private func independentFlow(_ record: ExperimentRecord) -> some View {
        Text("各方式：練習1問・本試験4問を1回のみ。入力先・計時・採点はPCです。失敗・中止も1回に含めます。")
            .font(.footnote).foregroundStyle(PocketAppearance.secondary)
        Text(model.studySyncStatus).font(.footnote).accessibilityAddTraits(.updatesFrequently)
        if record.finalQuestionnaire != nil {
            resultPreview(record)
        } else {
            Button("PC結果JSONを取り込む") { showPCImport = true }
                .buttonStyle(PocketButtonStyle()).disabled(model.isTextSending || model.session.isSending)
            ForEach(record.sessions) { session in
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(session.period). \(session.method == .conventional ? "PCの従来入力" : "PocketKeys入力")")
                        .font(.title3.bold())
                    if let results = session.pcResults {
                        Text("実施済み — 再試験はできません").font(.headline)
                        pcResultsCard(results)
                        if session.questionnaire == nil {
                            if questionnaireSessionID == session.sessionID {
                                rating(title: "疲労感", value: $fatigue, low: "なし", high: "非常に強い")
                                rating(title: "使いやすさ", value: $usability, low: "使いにくい", high: "使いやすい")
                                Button("この方式の回答を保存") {
                                    do {
                                        try store.saveIndependentQuestionnaire(participantID: record.participantID.value,
                                            sessionID: session.sessionID, fatigue: Int(fatigue), usability: Int(usability))
                                        questionnaireSessionID = nil
                                    } catch { show(error) }
                                }.buttonStyle(PocketButtonStyle(kind: .primary))
                            } else {
                                Button("この方式の質問票に回答") {
                                    questionnaireSessionID = session.sessionID; fatigue = 0; usability = 5
                                }.buttonStyle(PocketButtonStyle())
                            }
                        } else { Text("質問票回答済み").font(.footnote) }
                    } else if session.method == .conventional {
                        Text("PCの「入力性能評価」で同じ参加者IDとSession \(session.period)を選んで実施してください。初回照合後はiPhone未接続でも実施でき、接続時に結果を取得します。")
                    } else if session.startedAt != nil {
                        Text("PCの評価画面で練習・各問の開始と完了を操作してください。結果が保存されるまで同じ測定を継続します。")
                        Button("iPhoneの入力画面へ") { dismiss() }.buttonStyle(PocketButtonStyle(kind: .primary))
                    } else {
                        Text("PC受信を開始して接続してください。割り当て順序はPCで確認します。前の方式の質問票・結果転送を待たずに開始できます。")
                        Button("PocketKeys入力試験を開始") {
                            if model.text.isEmpty { startIndependent(record, session: session) }
                            else { showStartConfirmation = true }
                        }.buttonStyle(PocketButtonStyle(kind: .primary))
                            .disabled(!model.session.supportsIndependentStudy || model.session.connectionState != .connected || model.isTextSending)
                    }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(PocketAppearance.surface).clipShape(RoundedRectangle(cornerRadius: 12))
            }
            if record.state == .finalQuestionnaire { finalQuestionnaire(record) }
        }
    }

    private func startIndependent(_ record: ExperimentRecord, session: ExperimentSessionRecord) {
        do {
            try store.startIndependentSession(participantID: record.participantID.value, sessionID: session.sessionID)
            model.prepareForExperiment()
            model.experimentTextMode = true; model.experimentInputBlocked = true
            model.synchronizeStudy(store: store)
            errorMessage = nil
        } catch { show(error) }
    }

    private func sessionReady(_ record: ExperimentRecord) -> some View {
        let index = record.state == .session1Ready ? 0 : 1
        let session = record.sessions[index]
        let task = catalog?.task(id: session.taskID)
        return VStack(alignment: .leading, spacing: 14) {
            Text("Session \(session.period) / 2 — 第\(session.effectiveAttemptNumber)回").font(.title3.bold())
            HStack { Text("Method"); Spacer(); Text(session.method.displayName).foregroundStyle(PocketAppearance.secondary) }
            HStack { Text("Task"); Spacer(); Text(record.assignment.designVersion == "ja_4genre_v1" ? "日本語4ジャンル・4問（\(session.taskID)）" : (task?.title ?? session.taskID)).foregroundStyle(PocketAppearance.secondary) }
            if record.assignment.designVersion == "ja_4genre_v1" {
                Text("PCのPocketKeysを起動して受信を開始してください。このiPhoneでSessionを開始すると、同じ参加者・方式・課題のPC評価画面が自動で開きます。各問の開始・完了はPCで操作し、進行と結果をBLEで同期します。")
                Text("PCで練習2問の後、測定4問を行います。計時はPC側の各問の「開始」から「完了」までです。音声入力・定型文は使いません。予測変換などの設定を研究担当者が記録してください。")
                Text("課題順: " + (record.assignment.trialTaskIDs?[index].joined(separator: " → ") ?? ""))
                    .font(.footnote.monospaced())
                Text("独自作成の課題案です。正式測定の前に、負担と難易度の偏りを予備実験で確認してください。")
                    .font(.footnote).foregroundStyle(PocketAppearance.secondary)
            } else if let task {
                if session.method == .assistiveInput {
                    Text("旧形式の記録です。iPhoneの固定サンプルではなく、PCの旧形式（sample-1）課題画面を確認してください。現在の4問同期評価には新規の実験を作成してください。")
                } else {
                    Label("PC Receiverを起動し、課題画面を開いてください。参加者にはPC画面を見るよう案内します。",
                          systemImage: "desktopcomputer")
                        .font(.body).padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PocketAppearance.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                if task.researcherNotes?.contains("Sample only") == true {
                    Label("サンプル課題です。正式な研究用課題として検証されていません。",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(PocketAppearance.onWarning)
                }
            }
            Label(model.session.connectionState == .connected ? "PC Receiverに接続済み" : "PC Receiverに接続してください",
                  systemImage: model.session.connectionState == .connected ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(model.session.connectionState == .connected ? PocketAppearance.onSuccess : PocketAppearance.onWarning)
            if record.assignment.designVersion == "ja_4genre_v1" && !model.session.supportsStudySync {
                Text("同期評価に対応したPC GUIへ接続してください。PCとiOSの両方を更新してください。").foregroundStyle(PocketAppearance.onWarning)
            }
            Button("Session \(session.period) を開始") {
                if !model.text.isEmpty {
                    showStartConfirmation = true
                } else { startSelectedSession(clearDraft: false) }
            }
            .buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity, minHeight: 58)
            .disabled(task == nil || model.session.connectionState != .connected ||
                      (record.assignment.designVersion == "ja_4genre_v1" && !model.session.supportsStudySync))
        }
    }

    private func runningBlock(_ record: ExperimentRecord, session: ExperimentSessionRecord) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Session \(session.period) / 2 — 第\(session.effectiveAttemptNumber)回 — \(session.method.displayName)").font(.title3.bold())
            Text("PC課題画面で練習2問・測定4問を行います。問題ごとの開始・完了はPCで操作し、このiPhoneへ同期します。")
            Text(model.studySyncStatus).font(.headline)
            if session.method == .assistiveInput {
                if !model.studyPrompt.isEmpty {
                    Text(model.studyPrompt).font(.title3).padding(12).background(PocketAppearance.surface)
                }
                Button("入力画面へ") { dismiss() }.buttonStyle(PocketButtonStyle(kind: .primary))
                Text("問題ごとにPCへの送信・確認を終えてから、PC側の「完了」を押します。音声入力・定型文は使いません。")
            } else {
                Label(StudyPresentation.pcGuidance, systemImage: "desktopcomputer")
                    .font(.title3).padding(14).background(PocketAppearance.surface)
                Text("PCの仮想キーボードからPCの評価欄へ入力してください。iPhoneからの入力は無効です。")
            }
            Text("4問終了後、PCの集計結果を自動で受け取り、このiPhoneに保存して質問票へ進みます。回答本文は転送しません。同期が失敗した場合もPCの結果は確認が取れるまで保持されます。")
            Button("結果を取り込まず中止") { showBlockAbort = true }
                .buttonStyle(PocketButtonStyle()).frame(minHeight: 48)
                .disabled(model.isTextSending || model.session.isSending)
        }
    }

    private func importPCFile(_ result: Result<URL, Error>) {
        guard let record = selectedRecord, !model.isTextSending, !model.session.isSending else { return }
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size <= 65536 else { throw ExperimentError.invalidPCResults }
            let usedPocketKeys = runningSession?.method == .assistiveInput
            try store.importPCResults(participantID: record.participantID.value, data: Data(contentsOf: url))
            if usedPocketKeys { model.prepareForExperiment() }
            model.experimentTextMode = false
            model.experimentInputBlocked = false
            model.experimentEventHandler = nil
            model.session.experimentEventHandler = nil
            errorMessage = nil
        } catch { show(error) }
    }

    private func runningTask(_ record: ExperimentRecord, session: ExperimentSessionRecord) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Session \(session.period) / 2 — \(session.method.displayName)")
                .font(.title3.bold())
            Label(StudyPresentation.pcGuidance, systemImage: "desktopcomputer")
            Text("この記録は旧形式です。PC側も旧形式（sample-1）の課題画面を使用してください。練習2問＋測定4問の評価とは混用せず、新しい同期評価は新規実験として作成してください。").font(.footnote).foregroundStyle(PocketAppearance.onWarning)
            if session.inputStoppedAt == nil {
                if session.method == .assistiveInput {
                    Label(model.session.connectionState == .connected ? "PC接続中" : "PCとの接続が切れています。接続を確認してください。",
                          systemImage: model.session.connectionState == .connected ? "checkmark.circle.fill" : "wifi.exclamationmark")
                        .foregroundStyle(model.session.connectionState == .connected ? PocketAppearance.onSuccess : PocketAppearance.onWarning)
                    Button("通常の入力画面へ") { dismiss() }
                        .buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity, minHeight: 54)
                        .accessibilityHint("入力画面へ移動します。実験タイマーは継続します")
                } else {
                    Text("参加者にはPC画面を見るよう案内してください。PCの実験課題画面にある入力欄へ、従来のPC仮想キーボードで入力します。課題完了後、この画面へ戻ってください。")
                        .font(.body)
                }
                Button("課題入力を終了（計時を停止）") {
                    guard !model.session.isSending, !model.isTextSending else {
                        errorMessage = "送信処理が終わってから計時を停止してください。"; return
                    }
                    do {
                        try store.stopTaskTimer(participantID: record.participantID.value)
                        model.experimentInputBlocked = true
                        errorMessage = nil
                    } catch { show(error) }
                }.buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity, minHeight: 56)
            } else {
                Text("計時は停止しています。訂正回数と結果の記録時間は入力時間に含みません。")
                    .font(.body).foregroundStyle(PocketAppearance.secondary)
                Text("完了時の訂正回数（観察できない場合は未記録）")
                    .font(.headline)
                HStack {
                    PocketTextField("回数", text: $corrections).keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 120)
                        .accessibilityLabel("訂正回数")
                    Toggle("未記録", isOn: $correctionNotRecorded).labelsHidden()
                        .accessibilityLabel("訂正回数を未記録にする")
                    Text("未記録").font(.body)
                }
                Picker("課題結果", selection: $outcome) {
                    Text("完了").tag(ExperimentTaskOutcome.completed)
                    Text("失敗").tag(ExperimentTaskOutcome.failed)
                    Text("中止").tag(ExperimentTaskOutcome.aborted)
                }.pickerStyle(.segmented)
                Button("課題を記録して終了") {
                    if outcome == .completed { finishTask(record, session: session) }
                    else { showOutcomeConfirmation = true }
                }
                .buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity, minHeight: 56)
            }
        }
    }

    private func interruptedSession(_ record: ExperimentRecord, session: ExperimentSessionRecord) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("アプリ終了後の未完了セッション", systemImage: "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(PocketAppearance.onWarning)
            Text(record.assignment.designVersion == "ja_4genre_v1" ? "PC側で保持している集計結果がある場合は、再開後にJSONを読み込んでください。PC課題画面を閉じて未保存の結果が失われた場合は、中止として記録してください。" : (session.inputStoppedAt == nil
                 ? "セッションは完了扱いにしていません。続行すると中断時間を含む経過時間で記録します。端末再起動後は時間を未取得として扱います。"
                 : "入力終了時点の計測時間は保存済みです。結果の記録を再開してください。"))
            Button(session.inputStoppedAt == nil ? "タイマーを続ける" : "結果の記録を再開") {
                do {
                    try store.resumeInterruptedSession(participantID: record.participantID.value)
                    configureModel(for: record, enabled: session.method == .assistiveInput)
                } catch { show(error) }
            }.buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity, minHeight: 54)
            Button("未完了として中止") {
                corrections = ""; correctionNotRecorded = true; outcome = .aborted
                finishTask(record, session: session)
            }.buttonStyle(PocketButtonStyle()).frame(maxWidth: .infinity, minHeight: 54)
        }
    }

    private func sessionQuestionnaire(_ record: ExperimentRecord) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Session 後の評価").font(.title3.bold())
            if !model.studySyncStatus.isEmpty { Text(model.studySyncStatus).font(.footnote) }
            if let results = record.sessions.first(where: { $0.sessionID == (record.state == .session1Questionnaire ? "session_1" : "session_2") })?.pcResults {
                pcResultsCard(results)
            }
            rating(title: "疲労度", value: $fatigue,
                   low: "0: 全く疲れない", high: "10: 非常に疲れた")
            rating(title: "使いやすさ", value: $usability,
                   low: "0: 非常に使いにくい", high: "10: 非常に使いやすい")
            Button("評価を保存して続ける") {
                do {
                    try store.saveSessionQuestionnaire(participantID: record.participantID.value,
                                                       fatigue: Int(fatigue), usability: Int(usability))
                    fatigue = 0; usability = 5; corrections = ""; correctionNotRecorded = false
                } catch { show(error) }
            }.buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity, minHeight: 56)
        }
    }

    private func finalQuestionnaire(_ record: ExperimentRecord) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("最後の質問").font(.title3.bold())
            Picker("希望する方式", selection: $preference) {
                Text("従来方式").tag("conventional")
                Text("Assistive Input").tag("assistive_input")
                Text("どちらでもない").tag("no_preference")
            }.pickerStyle(.inline)
            Text("コメント（任意。氏名などは書かないでください）").font(.headline)
            TextEditor(text: $comments).frame(minHeight: 120)
                .padding(6).background(PocketAppearance.surface)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("任意コメント")
            Button("実験結果を保存") {
                do {
                    try store.saveFinalQuestionnaire(participantID: record.participantID.value,
                        preference: preference, comments: comments.isEmpty ? nil : comments)
                } catch { show(error) }
            }.buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity, minHeight: 56)
        }
    }

    private func resultPreview(_ record: ExperimentRecord) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("結果プレビュー").font(.title3.bold())
            Text("入力速度は課題文字数を使った参考値です。PCと同じ計測時間・採点結果から表示します。文字誤り率は低いほど誤りが少なく、100%を超える場合もあります。")
                .font(.footnote).foregroundStyle(PocketAppearance.secondary)
            Text("各方式の試験は1回だけです。旧記録の追加測定は履歴として保持し、比較は初回同士で行います。").font(.footnote)
            ForEach(record.allSessionAttempts.indices, id: \.self) { index in
                if let results = record.allSessionAttempts[index].pcResults { pcResultsCard(results) }
            }
            Text(ExperimentExporter.summary(for: record))
                .font(.body.monospaced()).textSelection(.enabled)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(PocketAppearance.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            Button("統合結果をメールで送付") { createMail(record) }
                .buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity, minHeight: 58)
            if !mailStatus.isEmpty { Text(mailStatus).font(.footnote).accessibilityAddTraits(.updatesFrequently) }
            Button("ZIPを保存・共有") { createAndShare(record) }
                .buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity, minHeight: 58)
            Text("概要とCSV入りZIPをメールへ添付します。宛先はメール画面で入力し、内容を確認して送信してください。保存済み結果は何度でも出力・送付できます。")
                .font(.footnote).foregroundStyle(PocketAppearance.secondary)
            Text("含まれる CSV: session_summary.csv、questionnaire.csv、event_log.csv、trial_summary.csv")
                .font(.footnote.monospaced()).foregroundStyle(PocketAppearance.secondary)
        }
    }

    private func measuredValue(_ value: Double?, unit: String) -> String {
        value.map { String(format: "%.1f", $0) + unit } ?? "未計測"
    }

    private func pcResultsCard(_ results: ExperimentPCResults) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Session \(results.sessionID == "session_1" ? "1" : "2") — 第\(results.attemptNumber ?? 1)回 — \(results.method.displayName)").font(.headline)
            Text("完了 \(results.completedTrialCount)/4問 ／ 採点 \(results.scoredTrialCount)/4問")
            Text("合計時間：" + measuredValue(results.durationSeconds, unit: " 秒"))
            Text("入力速度：" + measuredValue(results.inputSpeedCPM, unit: " 文字/分")).font(.title3.bold())
            Text("誤り数：" + (results.errorCount.map(String.init) ?? "未計測") + " ／ 文字誤り率：" +
                 measuredValue(results.characterErrorRate.map { $0 * 100 }, unit: "%"))
            ForEach(results.trials.indices, id: \.self) { index in
                let trial = results.trials[index]
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(index + 1). \(trial.taskID) — \(trial.outcome)").font(.subheadline.bold())
                    Text(measuredValue(trial.durationSeconds, unit: " 秒") + " ／ " + measuredValue(trial.inputSpeedCPM, unit: " 文字/分"))
                    Text("誤り \(trial.errorCount.map(String.init) ?? "未計測") ／ CER " +
                         measuredValue(trial.characterErrorRate.map { $0 * 100 }, unit: "%") +
                         " ／ 修正 \(trial.correctionCount.map(String.init) ?? "未観測")")
                }.font(.footnote)
            }
            Text("速度＝課題文字数÷秒×60。全体速度は4問すべて完了・合計時間が正の場合のみ。誤り率＝採点済み問題の誤り数合計÷課題文字数合計。未実施・0秒の速度は未計測です。")
                .font(.footnote).foregroundStyle(PocketAppearance.secondary)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(PocketAppearance.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func rating(title: String, value: Binding<Double>, low: String, high: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(title).font(.headline); Spacer(); Text("\(Int(value.wrappedValue))/10").font(.title3.bold()) }
            Slider(value: value, in: 0...10, step: 1).accessibilityLabel(title)
                .accessibilityValue("\(Int(value.wrappedValue)) / 10")
            HStack { Text(low); Spacer(); Text(high).multilineTextAlignment(.trailing) }
                .font(.caption).foregroundStyle(PocketAppearance.secondary)
        }
    }

    private func createRecord() {
        guard let catalog else { show(ExperimentError.invalidTaskCatalog); return }
        do { _ = try store.create(participantID: participantInput, catalog: catalog); errorMessage = nil }
        catch { show(error) }
    }

    private func startSelectedSession(clearDraft: Bool) {
        if let record = selectedRecord, record.isIndependent,
           let session = record.sessions.first(where: { $0.method == .assistiveInput && $0.endedAt == nil && $0.startedAt == nil }) {
            startIndependent(record, session: session)
            return
        }
        guard let record = selectedRecord, let session = record.sessions.first(where: { $0.startedAt == nil }) else {
            show(ExperimentError.invalidTransition); return
        }
        guard model.session.connectionState == .connected else {
            errorMessage = "PC Receiverに接続してからセッションを開始してください。"
            return
        }
        guard !model.isTextSending else {
            errorMessage = "送信処理が終わってから実験を開始してください。"
            return
        }
        do {
            if session.effectiveAttemptNumber > 1 && !model.session.supportsStudyRepeat {
                errorMessage = "再測定に対応したPC版へ更新してください。"
                return
            }
            if record.assignment.designVersion == "ja_4genre_v1" && !model.session.supportsStudySync {
                errorMessage = "同期対応のPC GUIへ接続してください。"
                return
            }
            if record.sessions.contains(where: { $0.synchronizationID != nil && $0.endedAt != nil && $0.synchronizationConfirmed != true }) {
                errorMessage = "前のセッションの保存確認が完了するまでお待ちください。"
                return
            }
            try store.startSession(participantID: record.participantID.value)
            if clearDraft || session.method == .assistiveInput { model.prepareForExperiment() }
            configureModel(for: record, enabled: session.method == .assistiveInput)
            corrections = ""; correctionNotRecorded = false; outcome = .completed
            errorMessage = nil
        } catch { show(error) }
    }

    private func finishTask(_ record: ExperimentRecord, session: ExperimentSessionRecord) {
        let count: Int? = correctionNotRecorded ? nil : Int(corrections)
        let reason = correctionNotRecorded ? "not_observed" : nil
        guard correctionNotRecorded || (count.map { $0 >= 0 } ?? false) else {
            errorMessage = "訂正回数は0以上の整数を入力するか、未記録を選んでください。"; return
        }
        do {
            try store.completeTask(participantID: record.participantID.value, outcome: outcome,
                                   correctionCount: count, missingReason: reason)
            if record.assignment.designVersion == "ja_4genre_v1" && session.method == .assistiveInput {
                model.prepareForExperiment()
            }
            model.experimentTextMode = false
            model.experimentInputBlocked = false
            model.experimentEventHandler = nil
            model.session.experimentEventHandler = nil
            if record.assignment.designVersion == "ja_4genre_v1" { model.synchronizeStudy(store: store) }
            errorMessage = nil
        } catch { show(error) }
    }

    private func configureModel(for record: ExperimentRecord, enabled: Bool) {
        let synchronized = record.assignment.designVersion == "ja_4genre_v1"
        model.experimentTextMode = enabled || synchronized
        model.experimentInputBlocked = synchronized || runningSession?.inputStoppedAt != nil || (!enabled && runningSession?.method == .conventional)
        if synchronized { model.synchronizeStudy(store: store) }
        guard enabled else {
            model.experimentEventHandler = nil
            model.session.experimentEventHandler = nil
            return
        }
        let id = record.participantID.value
        let handler: (String, String?, UUID?, [String: String]) -> Void = { [weak store] type, target, correlationID, metadata in
            store?.recordEvent(participantID: id, type: type, target: target ?? "event",
                               correlationID: correlationID, metadata: metadata)
        }
        model.experimentEventHandler = handler
        model.session.experimentEventHandler = handler
    }

    private func createAndShare(_ record: ExperimentRecord) {
        store.flush()
        do {
            guard let current = store.record(for: record.participantID.value) else {
                throw ExperimentError.recordNotFound
            }
            let url = try ExperimentExporter.makeArchive(for: current,
                directory: FileManager.default.temporaryDirectory.appendingPathComponent("VirtualKeyboardExperimentExport"))
            archiveURL = url
            exportParticipantID = current.participantID.value
            shareSummary = ExperimentExporter.summary(for: current)
            showShare = true
            errorMessage = nil
        } catch { show(error) }
    }

    private func createMail(_ record: ExperimentRecord) {
        guard MFMailComposeViewController.canSendMail() else {
            mailStatus = "標準メールを利用できません。共有先のメールアプリを選ぶか、ZIPを保存してください。"
            createAndShare(record)
            return
        }
        store.flush()
        do {
            guard let current = store.record(for: record.participantID.value) else { throw ExperimentError.recordNotFound }
            let url = try ExperimentExporter.makeArchive(for: current,
                directory: FileManager.default.temporaryDirectory.appendingPathComponent("VirtualKeyboardExperimentExport"))
            mailAttachment = try Data(contentsOf: url)
            archiveURL = url; exportParticipantID = current.participantID.value
            shareSummary = ExperimentExporter.summary(for: current)
            showMail = true; errorMessage = nil
        } catch { show(error) }
    }

    private func show(_ error: Error) {
        switch error as? ExperimentError {
        case .invalidParticipantID: errorMessage = "参加者 ID は P001〜P999 で入力してください。"
        case .duplicateParticipantID: errorMessage = "この参加者 ID は既に登録されています。保存済み実験から選んでください。"
        case .invalidPCResults: errorMessage = "PC結果の形式・参加者・セッション・方式・課題順・設定版が一致しません。対応する集計結果JSONを選んでください。"
        case .invalidTaskCatalog: errorMessage = "課題設定が不正か、課題 A/B がありません。"
        case .invalidQuestionnaire: errorMessage = "回答内容を確認してください。"
        case .invalidTransition: errorMessage = "この操作は現在のセッション状態では実行できません。"
        case .storageUnavailable: errorMessage = "実験データを保存できませんでした。空き容量とアクセス状態を確認してください。"
        case .recordNotFound: errorMessage = "実験記録が見つかりません。"
        case nil: errorMessage = "処理できませんでした。もう一度お試しください。"
        }
    }

    private func stateLabel(_ state: ExperimentRecordState) -> String {
        switch state {
        case .session1Ready: return "Session 1 の準備"
        case .session1Running: return "Session 1 実施中"
        case .session1Questionnaire: return "Session 1 評価"
        case .session2Ready: return "Session 2 の準備"
        case .session2Running: return "Session 2 実施中"
        case .session2Questionnaire: return "Session 2 評価"
        case .finalQuestionnaire: return "最後の質問"
        case .completed, .exportPending: return "結果保存済み・共有待ち"
        case .exported: return "結果保存済み・出力済み"
        }
    }
}

private struct ExperimentMailSheet: UIViewControllerRepresentable {
    let participantID: String
    let summary: String
    let attachment: Data
    let filename: String
    let completion: (MFMailComposeResult) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let controller = MFMailComposeViewController()
        controller.mailComposeDelegate = context.coordinator
        controller.setSubject("PocketKeys 入力評価結果 — \(participantID)")
        controller.setMessageBody(summary, isHTML: false)
        controller.addAttachmentData(attachment, mimeType: "application/zip", fileName: filename)
        return controller
    }
    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) { }
    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let completion: (MFMailComposeResult) -> Void
        init(completion: @escaping (MFMailComposeResult) -> Void) { self.completion = completion }
        func mailComposeController(_ controller: MFMailComposeViewController,
                                   didFinishWith result: MFMailComposeResult, error: Error?) {
            completion(error == nil ? result : .failed)
        }
    }
}

private struct ExperimentShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    let completion: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in completion(completed) }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}

private final class ExperimentSummaryShareItem: NSObject, UIActivityItemSource {
    let summary: String
    let participantID: String

    init(summary: String, participantID: String) {
        self.summary = summary
        self.participantID = participantID
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        summary
    }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        summary
    }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                subjectForActivityType activityType: UIActivity.ActivityType?) -> String {
        "Assistive Input Experiment Result - \(participantID)"
    }
}
