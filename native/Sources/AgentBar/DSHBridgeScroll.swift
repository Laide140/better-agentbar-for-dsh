import AppKit
import Foundation

/// Pixel-continuous horizontal history for the current DSH card.
///
/// A conversation is one scroll document; horizontal dragging stays inside it.
/// Vertical swipes on the left label switch to another recent conversation
/// (down = older, up = newer), resetting that conversation's own scroll offset.
/// Conversations are never concatenated. While scrolling, the left chip shows
/// the user question that belongs to the text at the visible left edge; when
/// not scrolling it falls back to the project name. Five seconds after release
/// the card returns to the live session.
final class DshBridgeScroll {
    private struct ScrollConversation {
        let id: String
        var label: String
        let source: String
        let characters: [Character]
        /// One user-question label per character of `characters`.
        let labels: [String]
        /// Character offsets where a user prompt starts each Q/A round.
        let roundStarts: [Int]
        var prefixWidths: [CGFloat]
        var totalWidth: CGFloat
        var metricsReady: Bool

        init(id: String, label: String, source: String, labels: [String], roundStarts: [Int]) {
            self.id = id
            self.label = label
            self.source = source
            self.characters = Array(source)
            self.labels = labels
            self.roundStarts = roundStarts
            self.prefixWidths = []
            self.totalWidth = 0
            self.metricsReady = false
        }
    }

    static let shared = DshBridgeScroll()

    private var conversations: [ScrollConversation] = []
    private var activeSessionId: String?
    private var activeIndex = 0
    private var conversationIndex = 0

    private var viewportWidth: CGFloat = 400
    private var offsetPx: CGFloat = 0
    private var browsing = false
    private var browseDeadline: Date?

    var isBrowsing: Bool { browsing }

    func setViewportWidth(_ width: CGFloat) {
        guard width > 20 else { return }
        viewportWidth = width
        if browsing { offsetPx = max(0, min(offsetPx, maxOffset(conversationIndex))) }
    }

    /// Live view: the caller's project name. Scrolling view: the user question
    /// for the round at the visible left edge.
    func currentLabel(fallback: String) -> String {
        guard browsing, conversationIndex >= 0, conversationIndex < conversations.count else { return fallback }
        let conversation = conversations[conversationIndex]
        guard conversation.metricsReady, conversation.labels.count == conversation.characters.count,
              !conversation.characters.isEmpty
        else { return conversation.label }
        let start = characterIndex(at: offsetPx, in: conversation)
        let label = conversation.labels[start]
        return label.isEmpty ? conversation.label : label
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

        // Freeze documents while browsing so streaming or newly loaded history
        // cannot move text under the finger. The next non-browsing draw updates.
        if !browsing {
            if bridge.conversations.isEmpty {
                let document = Self.document(session.scroll, fallback: session.label)
                conversations = [ScrollConversation(id: session.id, label: session.label,
                                                     source: document.source, labels: document.labels,
                                                     roundStarts: document.roundStarts)]
                activeIndex = 0
            } else {
                var next: [ScrollConversation] = []
                for incoming in bridge.conversations {
                    let document = Self.document(incoming.scroll, fallback: incoming.label)
                    if let old = conversations.first(where: { $0.id == incoming.id }),
                       old.source == document.source, old.labels == document.labels,
                       old.roundStarts == document.roundStarts {
                        var updated = old
                        updated.label = incoming.label
                        next.append(updated)
                    } else {
                        next.append(ScrollConversation(id: incoming.id, label: incoming.label,
                                                        source: document.source, labels: document.labels,
                                                        roundStarts: document.roundStarts))
                    }
                }
                if let index = next.firstIndex(where: { $0.id == session.id }) {
                    activeIndex = index
                } else {
                    let document = Self.document(session.scroll, fallback: session.label)
                    next.append(ScrollConversation(id: session.id, label: session.label,
                                                    source: document.source, labels: document.labels,
                                                    roundStarts: document.roundStarts))
                    activeIndex = next.count - 1
                }
                conversations = next
            }
        }
        return browsing
    }

    /// Horizontal drag only. It never crosses into another conversation and
    /// never exits history; input is clamped to the current document. Jumping
    /// between rounds is exclusively `switchRound(by:)` from the label.
    @discardableResult
    func scroll(by deltaPx: CGFloat, bridge: DshBridgeState?, session: DshBridgeSession?) -> Bool {
        _ = sync(with: bridge, session: session)
        guard !conversations.isEmpty, conversationIndex >= 0, conversationIndex < conversations.count else {
            return false
        }
        if !browsing {
            guard deltaPx > 0 else { return false }
            browsing = true
            browseDeadline = nil
            conversationIndex = activeIndex
            prepareMetrics(conversationIndex)
            offsetPx = maxOffset(conversationIndex)
        }
        prepareMetrics(conversationIndex)
        let target = offsetPx - deltaPx
        offsetPx = max(0, min(maxOffset(conversationIndex), target))
        return true
    }

    /// Horizontal swipe on the left label jumps to an earlier/later Q/A round
    /// in the same conversation: left = newer, right = older. At an end it
    /// simply does nothing (never silently reverses direction). The first
    /// visible segment always starts at that round's user prompt.
    @discardableResult
    func switchRound(by offset: Int, bridge: DshBridgeState?, session: DshBridgeSession?) -> Bool {
        _ = sync(with: bridge, session: session)
        guard offset != 0, !conversations.isEmpty else { return false }
        let index = browsing ? conversationIndex : activeIndex
        guard index >= 0, index < conversations.count else { return false }
        prepareMetrics(index)
        let conversation = conversations[index]
        let starts: [CGFloat] = conversation.roundStarts.compactMap { charIndex in
            guard charIndex >= 0, charIndex < conversation.prefixWidths.count else { return nil }
            return conversation.prefixWidths[charIndex]
        }
        guard !starts.isEmpty else { return false }

        if !browsing {
            // From the live card, a left/newer swipe has nowhere to go. A
            // right/older swipe opens the start of the current (latest) round
            // first, then earlier rounds on subsequent swipes.
            guard offset < 0, let latest = starts.last else { return false }
            browsing = true
            browseDeadline = nil
            conversationIndex = index
            offsetPx = min(maxOffset(index), latest)
            return true
        }

        if offset > 0 {
            guard let next = starts.first(where: { $0 > offsetPx + 0.5 }) else { return false }
            offsetPx = min(maxOffset(index), next)
        } else {
            guard let previous = starts.last(where: { $0 < offsetPx - 0.5 }) else { return false }
            offsetPx = min(maxOffset(index), previous)
        }
        Log.write("切换轮次：当前偏移 \(Int(offsetPx)) / 共 \(starts.count) 轮")
        return true
    }

    /// Text fragment to draw and its x offset relative to the content's left
    /// edge. The caller clips to the content rect, producing continuous motion.
    func visibleSlice() -> (text: String, offset: CGFloat)? {
        guard browsing, conversationIndex >= 0, conversationIndex < conversations.count else { return nil }
        let conversation = conversations[conversationIndex]
        guard conversation.metricsReady, !conversation.characters.isEmpty else { return nil }
        let start = characterIndex(at: offsetPx, in: conversation)
        var end = start
        let right = offsetPx + viewportWidth
        while end < conversation.characters.count, conversation.prefixWidths[end + 1] <= right + 2 { end += 1 }
        if end < conversation.characters.count { end += 1 }
        if end <= start { end = min(conversation.characters.count, start + 1) }
        let text = String(conversation.characters[start..<end])
        return (text, conversation.prefixWidths[start] - offsetPx)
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
        conversations = []
        activeIndex = 0
        conversationIndex = 0
        offsetPx = 0
        browsing = false
        browseDeadline = nil
    }

    private func maxOffset(_ index: Int) -> CGFloat {
        guard index >= 0, index < conversations.count else { return 0 }
        return max(0, conversations[index].totalWidth - viewportWidth)
    }

    private func prepareMetrics(_ index: Int) {
        guard index >= 0, index < conversations.count, !conversations[index].metricsReady else { return }
        let font = BarStyle.bodyFont
        var widths: [CGFloat] = [0]
        var running: CGFloat = 0
        for character in conversations[index].characters {
            let width = NSAttributedString(string: String(character), attributes: [.font: font]).size().width
            running += width
            widths.append(running)
        }
        conversations[index].prefixWidths = widths
        conversations[index].totalWidth = running
        conversations[index].metricsReady = true
        if browsing, index == conversationIndex {
            offsetPx = max(0, min(offsetPx, maxOffset(index)))
        }
    }

    private func characterIndex(at offset: CGFloat, in conversation: ScrollConversation) -> Int {
        var low = 0
        var high = conversation.characters.count
        while low < high {
            let middle = (low + high + 1) / 2
            if conversation.prefixWidths[middle] <= offset { low = middle }
            else { high = middle - 1 }
        }
        return min(low, max(0, conversation.characters.count - 1))
    }

    /// Flatten messages into graphemes while remembering which user question
    /// each character belongs to. Plain spaces separate messages — never add
    /// punctuation such as "·" that was not in the original text.
    private static func document(_ messages: [DshBridgeMessage], fallback: String)
        -> (source: String, labels: [String], roundStarts: [Int]) {
        var characters: [Character] = []
        var labels: [String] = []
        var roundStarts: [Int] = []
        var currentLabel = fallback
        var first = true
        for message in messages {
            let text = normalize(message.text)
            if text.isEmpty { continue }
            let messageLabel = (message.label?.isEmpty == false) ? message.label! : currentLabel
            if !first {
                let separator = Array("  ")
                characters.append(contentsOf: separator)
                labels.append(contentsOf: Array(repeating: currentLabel, count: separator.count))
            }
            if message.role == "user" { roundStarts.append(characters.count) }
            let messageCharacters = Array(text)
            characters.append(contentsOf: messageCharacters)
            labels.append(contentsOf: Array(repeating: messageLabel, count: messageCharacters.count))
            currentLabel = messageLabel
            first = false
        }
        return (String(characters), labels, roundStarts)
    }

    private static func normalize(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
