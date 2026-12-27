import AppKit
import Foundation

/// Pixel-continuous history for one DSH conversation.
///
/// The conversation is split into Q/A rounds. The left chip shows the round's
/// user question while scrolling; the body shows only that round's assistant
/// text. Horizontal dragging is clamped inside the current round, so it can
/// never reach another round's answer. Only left/right swipes on the label
/// change rounds (right = previous, left = next), and never cross workspaces.
/// Five seconds after touch-up the card returns to the live session.
final class DshBridgeScroll {
    private struct ScrollRound {
        let label: String
        let source: String
        let characters: [Character]
        var prefixWidths: [CGFloat]
        var totalWidth: CGFloat
        var metricsReady: Bool

        init(label: String, source: String) {
            self.label = label
            self.source = source
            self.characters = Array(source)
            self.prefixWidths = []
            self.totalWidth = 0
            self.metricsReady = false
        }
    }

    static let shared = DshBridgeScroll()

    private var rounds: [ScrollRound] = []
    private var activeSessionId: String?
    private var roundIndex = 0
    /// Whether the conversation's most recent user question already has an
    /// assistant reply. If not, scrolling the body from live does nothing;
    /// the label can still switch back to the previous answered round.
    private var latestRoundAnswered = true

    private var viewportWidth: CGFloat = 400
    private var offsetPx: CGFloat = 0
    private var browsing = false
    private var browseDeadline: Date?

    var isBrowsing: Bool { browsing }

    func setViewportWidth(_ width: CGFloat) {
        guard width > 20 else { return }
        viewportWidth = width
        if browsing { offsetPx = max(0, min(offsetPx, maxOffset(roundIndex))) }
    }

    /// Live view: the caller's project name. Scrolling view: the user question
    /// for the round currently on screen.
    func currentLabel(fallback: String) -> String {
        guard browsing, roundIndex >= 0, roundIndex < rounds.count else { return fallback }
        return rounds[roundIndex].label
    }

    @discardableResult
    func sync(with bridge: DshBridgeState?, session: DshBridgeSession?) -> Bool {
        _ = expireIfNeeded()
        guard let session, let bridge, bridge.fresh, bridge.interaction == nil else {
            reset()
            return false
        }
        if activeSessionId != session.id {
            resetContent()
            activeSessionId = session.id
        }

        // Freeze rounds while browsing so streaming or a newly loaded history
        // cannot move text under the finger. The next live draw rebuilds.
        if !browsing {
            let built = Self.buildRounds(session.scroll)
            let old = rounds
            let same = built.rounds.count == old.count && zip(built.rounds, old).allSatisfy {
                $0.0.label == $0.1.label && $0.0.source == $0.1.source
            }
            if !same {
                rounds = built.rounds.enumerated().map { index, newRound in
                    if index < old.count, old[index].label == newRound.label,
                       old[index].source == newRound.source { return old[index] }
                    return newRound
                }
            }
            latestRoundAnswered = built.latestRoundAnswered
        }
        return browsing
    }

    /// Horizontal drag only on the current round's assistant text. It clamps at
    /// both ends and can never cross into another round or another workspace.
    @discardableResult
    func scroll(by deltaPx: CGFloat, bridge: DshBridgeState?, session: DshBridgeSession?) -> Bool {
        _ = sync(with: bridge, session: session)
        guard !rounds.isEmpty else { return false }
        if !browsing {
            guard deltaPx > 0, latestRoundAnswered else { return false }
            browsing = true
            browseDeadline = nil
            roundIndex = rounds.count - 1
            prepareMetrics(roundIndex)
            offsetPx = maxOffset(roundIndex)
        }
        guard roundIndex >= 0, roundIndex < rounds.count else { return false }
        prepareMetrics(roundIndex)
        offsetPx = max(0, min(maxOffset(roundIndex), offsetPx - deltaPx))
        return true
    }

    /// Left/right swipe on the label changes rounds in this one conversation:
    /// right = previous, left = next. At an end it does nothing; it never
    /// reverses direction. A newly selected round opens at its newest text.
    @discardableResult
    func switchRound(by offset: Int, bridge: DshBridgeState?, session: DshBridgeSession?) -> Bool {
        _ = sync(with: bridge, session: session)
        guard offset != 0, !rounds.isEmpty else { return false }
        if !browsing {
            guard offset < 0 else { return false }
            browsing = true
            browseDeadline = nil
            roundIndex = rounds.count - 1
        } else {
            let target = roundIndex + offset
            guard target >= 0, target < rounds.count else { return false }
            roundIndex = target
        }
        prepareMetrics(roundIndex)
        offsetPx = maxOffset(roundIndex)
        Log.write("切换轮次 → \(roundIndex + 1)/\(rounds.count)")
        return true
    }

    /// Text fragment to draw and its x offset relative to the content's left
    /// edge. The caller clips to the content rect, producing continuous motion.
    func visibleSlice() -> (text: String, offset: CGFloat)? {
        guard browsing, roundIndex >= 0, roundIndex < rounds.count else { return nil }
        let round = rounds[roundIndex]
        guard round.metricsReady, !round.characters.isEmpty else { return nil }
        let start = characterIndex(at: offsetPx, in: round)
        var end = start
        let right = offsetPx + viewportWidth
        while end < round.characters.count, round.prefixWidths[end + 1] <= right + 2 { end += 1 }
        if end < round.characters.count { end += 1 }
        if end <= start { end = min(round.characters.count, start + 1) }
        let text = String(round.characters[start..<end])
        return (text, round.prefixWidths[start] - offsetPx)
    }

    func dismiss() {
        browsing = false
        browseDeadline = nil
        offsetPx = 0
    }

    func reset() {
        activeSessionId = nil
        resetContent()
    }

    /// Pause the five-second countdown while a finger is down.
    func noteInteractionBegan() {
        if browsing { browseDeadline = nil }
    }

    /// Start the five-second return-to-live timer at touch/mouse release.
    func noteInteractionEnded() {
        if browsing { browseDeadline = Date().addingTimeInterval(5) }
    }

    @discardableResult
    func expireIfNeeded(at date: Date = Date()) -> Bool {
        guard browsing, let deadline = browseDeadline, date >= deadline else { return false }
        browsing = false
        browseDeadline = nil
        offsetPx = 0
        return true
    }

    private func resetContent() {
        rounds = []
        roundIndex = 0
        offsetPx = 0
        browsing = false
        browseDeadline = nil
        latestRoundAnswered = true
    }

    private func maxOffset(_ index: Int) -> CGFloat {
        guard index >= 0, index < rounds.count else { return 0 }
        return max(0, rounds[index].totalWidth - viewportWidth)
    }

    private func prepareMetrics(_ index: Int) {
        guard index >= 0, index < rounds.count, !rounds[index].metricsReady else { return }
        let font = BarStyle.bodyFont
        var widths: [CGFloat] = [0]
        var running: CGFloat = 0
        for character in rounds[index].characters {
            let width = NSAttributedString(string: String(character), attributes: [.font: font]).size().width
            running += width
            widths.append(running)
        }
        rounds[index].prefixWidths = widths
        rounds[index].totalWidth = running
        rounds[index].metricsReady = true
        if browsing, index == roundIndex {
            offsetPx = max(0, min(offsetPx, maxOffset(index)))
        }
    }

    private func characterIndex(at offset: CGFloat, in round: ScrollRound) -> Int {
        var low = 0
        var high = round.characters.count
        while low < high {
            let middle = (low + high + 1) / 2
            if round.prefixWidths[middle] <= offset { low = middle }
            else { high = middle - 1 }
        }
        return min(low, max(0, round.characters.count - 1))
    }

    /// Group a flat message list into Q/A rounds. Only assistant text is kept
    /// in a round body; user prompts stay in the round label. Text keeps its
    /// original wording — no synthetic punctuation is inserted anywhere.
    private static func buildRounds(_ messages: [DshBridgeMessage])
        -> (rounds: [ScrollRound], latestRoundAnswered: Bool) {
        var result: [ScrollRound] = []
        var currentLabel: String?
        var parts: [String] = []

        func finishCurrent() {
            guard let label = currentLabel, !parts.isEmpty else { return }
            result.append(ScrollRound(label: label, source: parts.joined(separator: "  ")))
        }

        for message in messages {
            let text = normalize(message.text)
            if text.isEmpty { continue }
            if message.role == "user" {
                let question = (message.label?.isEmpty == false) ? message.label! : text
                if parts.isEmpty {
                    // Consecutive user prompts without an answer: keep only the
                    // newest prompt rather than creating empty rounds.
                    currentLabel = question
                } else {
                    finishCurrent()
                    currentLabel = question
                    parts = []
                }
            } else {
                if currentLabel == nil || currentLabel?.isEmpty == true {
                    currentLabel = (message.label?.isEmpty == false) ? message.label! : "未命名"
                }
                parts.append(text)
            }
        }
        let latestRoundAnswered = !parts.isEmpty && currentLabel != nil
        finishCurrent()
        return (result, latestRoundAnswered)
    }

    private static func normalize(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
