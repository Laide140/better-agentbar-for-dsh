import AppKit
import Foundation

// MARK: - State document written by the DSH Host plugin

struct DshBridgeOption {
    let label: String
    let description: String?

    init?(json: [String: Any]) {
        guard let label = json["label"] as? String else { return nil }
        self.label = label
        self.description = json["description"] as? String
    }
}

struct DshBridgeQuestion {
    let id: String
    let question: String
    let header: String?
    let detail: String?
    let options: [DshBridgeOption]
    let multiSelect: Bool

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, let question = json["question"] as? String else { return nil }
        self.id = id
        self.question = question
        self.header = json["header"] as? String
        self.detail = json["detail"] as? String
        self.options = (json["options"] as? [[String: Any]] ?? []).compactMap(DshBridgeOption.init(json:))
        self.multiSelect = (json["multiSelect"] as? Bool) ?? false
    }
}

struct DshBridgeMessage {
    let role: String
    let text: String
    let label: String?

    init?(json: [String: Any]) {
        guard let role = json["role"] as? String, let text = json["text"] as? String else { return nil }
        self.role = role
        self.text = text
        self.label = json["label"] as? String
    }
}

struct DshBridgeConversation {
    let id: String
    let label: String
    let scroll: [DshBridgeMessage]

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String else { return nil }
        self.id = id
        self.label = json["label"] as? String ?? "未命名"
        self.scroll = (json["scroll"] as? [[String: Any]] ?? []).compactMap(DshBridgeMessage.init(json:))
    }
}

struct DshBridgeInteraction {
    let kind: String
    let id: String
    let sessionId: String?
    let title: String?
    let toolName: String?
    let prompt: String?
    let approveLabel: String?
    let rejectLabel: String?
    let questions: [DshBridgeQuestion]

    var isApproval: Bool { kind == "approval" }
    var isAsk: Bool { kind == "ask" }

    init?(json: [String: Any]) {
        guard let kind = json["kind"] as? String, let id = json["id"] as? String else { return nil }
        self.kind = kind
        self.id = id
        self.sessionId = json["sessionId"] as? String
        self.title = json["title"] as? String
        self.toolName = json["toolName"] as? String
        self.prompt = json["prompt"] as? String
        self.approveLabel = json["approveLabel"] as? String
        self.rejectLabel = json["rejectLabel"] as? String
        self.questions = (json["questions"] as? [[String: Any]] ?? []).compactMap(DshBridgeQuestion.init(json:))
    }
}

struct DshBridgeSession {
    let id: String
    let title: String
    let titleShort: String
    let label: String
    let project: String
    let state: String
    let busy: Bool
    let done: Bool
    let daze: Bool
    let clock: Bool
    let display: String
    let action: String?
    let canStop: Bool
    let canSend: Bool
    let activityKind: String?
    let activityDisplay: String?
    let scroll: [DshBridgeMessage]

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String else { return nil }
        self.id = id
        self.title = json["title"] as? String ?? "未命名"
        self.titleShort = json["titleShort"] as? String ?? "未命名"
        self.label = json["label"] as? String ?? self.titleShort
        self.project = json["project"] as? String ?? self.titleShort
        self.state = json["state"] as? String ?? "idle"
        self.busy = json["busy"] as? Bool ?? false
        self.done = json["done"] as? Bool ?? false
        self.daze = json["daze"] as? Bool ?? false
        self.clock = json["clock"] as? Bool ?? false
        self.display = json["display"] as? String ?? ""
        self.action = json["action"] as? String
        self.canStop = json["canStop"] as? Bool ?? false
        self.canSend = json["canSend"] as? Bool ?? false
        let activity = json["activity"] as? [String: Any]
        self.activityKind = activity?["kind"] as? String
        self.activityDisplay = activity?["display"] as? String
        self.scroll = (json["scroll"] as? [[String: Any]] ?? []).compactMap(DshBridgeMessage.init(json:))
    }
}

struct DshBridgeAlert {
    let id: String
    let level: Int
    let message: String
    let startedAt: Int64
    let endsAt: Int64
    let durationMs: Int
    let flash: Bool

    func isActive(at time: Int64 = nowMs()) -> Bool {
        time >= startedAt && time < endsAt
    }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, let message = json["message"] as? String else { return nil }
        self.id = id
        self.level = (json["level"] as? NSNumber)?.intValue ?? 0
        self.message = message
        self.startedAt = (json["startedAt"] as? NSNumber)?.int64Value ?? 0
        self.endsAt = (json["endsAt"] as? NSNumber)?.int64Value ?? 0
        self.durationMs = (json["durationMs"] as? NSNumber)?.intValue ?? 0
        self.flash = json["flash"] as? Bool ?? false
    }
}

struct DshBridgeRecharge {
    let id: String
    let message: String
    let startedAt: Int64
    let endsAt: Int64
    let durationMs: Int

    func isActive(at time: Int64 = nowMs()) -> Bool {
        time >= startedAt && time < endsAt
    }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, let message = json["message"] as? String else { return nil }
        self.id = id
        self.message = message
        self.startedAt = (json["startedAt"] as? NSNumber)?.int64Value ?? 0
        self.endsAt = (json["endsAt"] as? NSNumber)?.int64Value ?? 0
        self.durationMs = (json["durationMs"] as? NSNumber)?.intValue ?? 0
    }
}

struct DshBridgeState {
    let connected: Bool
    let fresh: Bool
    let revision: Int
    let generatedAt: Int64
    let session: DshBridgeSession?
    let interaction: DshBridgeInteraction?
    let alert: DshBridgeAlert?
    let recharge: DshBridgeRecharge?
    let conversations: [DshBridgeConversation]
    let waitingCount: Int

    var signature: String {
        let s = session.map {
            "\($0.id)|\($0.project)|\($0.label)|\($0.display)|\($0.state)|\($0.canStop)|\($0.canSend)"
                + "|\($0.activityKind ?? "")|\($0.activityDisplay ?? "")|\($0.done)|\($0.daze)|\($0.clock)"
        } ?? "-"
        let i = interaction.map { "\($0.id)|\($0.kind)|\($0.questions.count)" } ?? "-"
        let now = nowMs()
        let a = alert.map {
            let active = $0.isActive(at: now)
            let phase = $0.flash && active ? Int((Double(now) / 200.0).rounded(.down)) % 2 : 0
            return "\($0.id)|\(active)|\(phase)"
        } ?? "-"
        let r = recharge.map { "\($0.id)|\($0.isActive(at: now))" } ?? "-"
        let animation = session?.daze == true || session?.clock == true
            ? Int((Double(now) / 60.0).rounded(.down)) % 60
            : 0
        return "\(revision)|\(fresh)|\(s)|\(i)|\(a)|\(r)|\(animation)"
    }

    var agentSnapshot: AgentSnapshot {
        let phase: Phase = session?.busy == true ? .thinking : .idle
        return AgentSnapshot(
            provider: "dsh-live",
            sessionId: session?.id ?? "dsh-none",
            project: "DSH",
            title: session?.title,
            cwd: nil,
            phase: phase,
            tool: nil,
            note: session?.display,
            turnStartedAt: nil,
            updatedAt: generatedAt,
            jumpUrl: nil,
            jumpApp: "DeepSeek Harness"
        )
    }
}

// MARK: - Reading bridge files + posting button actions

enum DshBridgeFiles {
    static func dataDirectory() -> URL {
        let env = ProcessInfo.processInfo.environment
        if let raw = env["DSH_AGENTBAR_DIR"], !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        let dshHome: URL
        if let raw = env["DSH_HOME"], !raw.isEmpty {
            dshHome = URL(fileURLWithPath: raw, isDirectory: true)
        } else {
            dshHome = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".dsh", isDirectory: true)
        }
        return dshHome.appendingPathComponent("agentbar-touchbar", isDirectory: true)
    }

    static func statusURL() -> URL {
        dataDirectory().appendingPathComponent("status.json")
    }

    static func runtimeURL() -> URL {
        dataDirectory().appendingPathComponent("runtime.json")
    }
}

enum DshBridgeReader {
    static func load() -> DshBridgeState? {
        guard let data = try? Data(contentsOf: DshBridgeFiles.statusURL()),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let connected = (object["connected"] as? Bool) ?? true
        let generatedAt = (object["generatedAt"] as? NSNumber)?.int64Value ?? 0
        let revision = (object["revision"] as? NSNumber)?.intValue ?? 0
        let waitingCount = (object["waitingCount"] as? NSNumber)?.intValue ?? 0
        let now = nowMs()
        let fresh = connected && generatedAt > 0 && now - generatedAt <= 6_000 && generatedAt <= now + 60_000
        let session = (object["session"] as? [String: Any]).flatMap(DshBridgeSession.init(json:))
        let interaction = (object["interaction"] as? [String: Any]).flatMap(DshBridgeInteraction.init(json:))
        let alert = (object["alert"] as? [String: Any]).flatMap(DshBridgeAlert.init(json:))
        let recharge = (object["recharge"] as? [String: Any]).flatMap(DshBridgeRecharge.init(json:))
        let conversations = (object["conversations"] as? [[String: Any]] ?? [])
            .compactMap(DshBridgeConversation.init(json:))
        return DshBridgeState(
            connected: connected,
            fresh: fresh,
            revision: revision,
            generatedAt: generatedAt,
            session: session,
            interaction: interaction,
            alert: alert,
            recharge: recharge,
            conversations: conversations,
            waitingCount: waitingCount
        )
    }
}

final class DshBridgeClient {
    static let shared = DshBridgeClient()

    private struct Runtime {
        let origin: String
        let token: String
    }

    private func runtime() -> Runtime? {
        guard let data = try? Data(contentsOf: DshBridgeFiles.runtimeURL()),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let origin = object["origin"] as? String,
              let token = object["token"] as? String,
              origin.hasPrefix("http://127.0.0.1:") || origin.hasPrefix("http://localhost:")
        else { return nil }
        return Runtime(origin: origin.hasSuffix("/") ? String(origin.dropLast()) : origin, token: token)
    }

    func send(_ path: String, _ body: [String: Any], label: String) {
        guard let runtime = runtime(), let url = URL(string: runtime.origin + "/agentbar-touchbar" + path) else {
            Log.write("DSH bridge 请求无法构造：\(path)")
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 4
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + runtime.token, forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                Log.write("DSH bridge \(label) 失败：\(error.localizedDescription)")
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status < 200 || status >= 300 {
                let message = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                Log.write("DSH bridge \(label) 被拒绝（\(status)）：\(message.prefix(200))")
            }
        }.resume()
    }

    func stop(sessionId: String) {
        send("/stop", ["sessionId": sessionId], label: "停止")
    }

    func submit(sessionId: String) {
        send("/send", ["sessionId": sessionId], label: "发送")
    }

    func approve(id: String, outcome: String) {
        send("/approve", ["id": id, "outcome": outcome], label: "审批")
    }

    func answer(id: String, answers: [[String: Any]]) {
        send("/answer", ["id": id, "answers": answers], label: "作答")
    }

    func openDSH() {
        let bundleId = "com.deepseek.dsh"
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first {
            app.activate(options: [.activateAllWindows])
        }
    }

    func openRecharge() {
        if let url = URL(string: "https://platform.deepseek.com/top_up") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Local question paging / multi-select state

final class DshBridgeUI {
    static let shared = DshBridgeUI()

    private var interactionId: String?
    private var questionIndex = 0
    private var selections: [[Int]] = []
    private var submittedInteractionId: String?

    func sync(with interaction: DshBridgeInteraction?) {
        guard let interaction else {
            interactionId = nil
            questionIndex = 0
            selections = []
            submittedInteractionId = nil
            return
        }
        if interactionId != interaction.id {
            interactionId = interaction.id
            questionIndex = 0
            selections = Array(repeating: [], count: interaction.questions.count)
            submittedInteractionId = nil
        } else if selections.count != interaction.questions.count {
            selections = Array(repeating: [], count: interaction.questions.count)
            questionIndex = min(questionIndex, max(0, interaction.questions.count - 1))
        }
    }

    func current(for interaction: DshBridgeInteraction) -> (index: Int, total: Int, question: DshBridgeQuestion, selected: Set<Int>)? {
        sync(with: interaction)
        guard interaction.isAsk, !interaction.questions.isEmpty else { return nil }
        let index = min(max(0, questionIndex), interaction.questions.count - 1)
        let selected = index < selections.count ? Set(selections[index]) : []
        return (index, interaction.questions.count, interaction.questions[index], selected)
    }

    func choose(optionAt optionIndex: Int, in interaction: DshBridgeInteraction) {
        guard let current = current(for: interaction),
              optionIndex >= 0, optionIndex < current.question.options.count,
              submittedInteractionId != interaction.id
        else { return }
        if current.question.multiSelect {
            var chosen = selections[current.index]
            if let at = chosen.firstIndex(of: optionIndex) {
                chosen.remove(at: at)
            } else {
                chosen.append(optionIndex)
                chosen.sort()
            }
            selections[current.index] = chosen
        } else {
            selections[current.index] = [optionIndex]
            advance(in: interaction)
        }
    }

    func advance(in interaction: DshBridgeInteraction) {
        guard interaction.isAsk, !interaction.questions.isEmpty else { return }
        guard submittedInteractionId != interaction.id else { return }
        if questionIndex + 1 < interaction.questions.count {
            questionIndex += 1
        } else {
            submit(answersFor: interaction)
        }
    }

    func needsAdvanceButton(for interaction: DshBridgeInteraction) -> Bool {
        guard let current = current(for: interaction) else { return false }
        return current.question.multiSelect
    }

    private func submit(answersFor interaction: DshBridgeInteraction) {
        var answers: [[String: Any]] = []
        for (index, question) in interaction.questions.enumerated() {
            let chosen = index < selections.count ? selections[index] : []
            let labels = chosen.sorted().compactMap { optionIndex -> String? in
                guard optionIndex >= 0, optionIndex < question.options.count else { return nil }
                return question.options[optionIndex].label
            }
            answers.append(["id": question.id, "selected": labels])
        }
        DshBridgeClient.shared.answer(id: interaction.id, answers: answers)
        // Keep the local page until the Host removes the pending interaction;
        // otherwise the last frame flashes back to question 1 while the HTTP
        // request is in flight.
        submittedInteractionId = interaction.id
    }
}
