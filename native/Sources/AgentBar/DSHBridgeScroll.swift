import AppKit
import Foundation

/// Pixel-continuous horizontal history for the DSH card. Only `session.scroll`
/// (real user prompts and assistant text blocks, never reasoning/tool rows)
/// becomes scrollable content. Drag moves a clipped text line at display rate;
/// after the finger is released for five seconds it returns to the live card.
final class DshBridgeScroll {
    static let shared = DshBridgeScroll()

    private var sessionId: String?
    private var scrollSource = ""
    private var characters: [Character] = []
    private var prefixWidths: [CGFloat] = []
    private var totalWidth: CGFloat = 0
    private var metricsReady = false

    private var viewportWidth: CGFloat = 400
    private var offsetPx: CGFloat = 0
    private var browsing = false
    private var browseDeadline: Date?

    var isBrowsing: Bool { browsing }
    private var maxOffset: CGFloat { max(0, totalWidth - viewportWidth) }

    func setViewportWidth(_ width: CGFloat) {
        guard width > 20 else { return }
        viewportWidth = width
        if browsing { offsetPx = max(0, min(offsetPx, maxOffset)) }
    }

    @discardableResult
    func sync(with bridge: DshBridgeState?, session: DshBridgeSession?) -> Bool {
        _ = expireIfNeeded()
        guard let session, let bridge, bridge.fresh, bridge.interaction == nil else {
            reset()
            return false
        }
        if sessionId != session.id {
            sessionId = session.id
            resetContent()
        }
        // While browsing, the document is intentionally frozen so a streaming
        // reply cannot yank the line the user is reading. On return to live the
        // newest transcript is picked up by the next draw.
        if !browsing {
            let source = Self.joined(session.scroll)
            if source != scrollSource {
                scrollSource = source
                characters = Array(source)
                prefixWidths = []
                totalWidth = 0
                metricsReady = false
                offsetPx = 0
            }
        }
        return browsing
    }

    /// Drag by a pixel delta. Rightward motion (positive) reveals older text;
    /// leftward motion returns toward the newest text and, once past it, exits
    /// history. The offset is a continuous CGFloat, never a page index.
    @discardableResult
    func scroll(by deltaPx: CGFloat, bridge: DshBridgeState?, session: DshBridgeSession?) -> Bool {
        _ = sync(with: bridge, session: session)
        guard !characters.isEmpty else { return false }
        if !metricsReady { prepareMetrics() }
        guard totalWidth > viewportWidth + 1 else { return false }

        if !browsing {
            guard deltaPx > 0, browsing == false else { return false }
            browsing = true
            browseDeadline = nil
            offsetPx = maxOffset
        }

        let target = offsetPx - deltaPx
        if target < 0 {
            offsetPx = 0
            return true
        }
        if target > maxOffset {
            if deltaPx < 0, offsetPx >= maxOffset - 0.5 {
                // A leftward swipe past the newest position returns to live.
                browsing = false
                browseDeadline = nil
                offsetPx = 0
            } else {
                offsetPx = maxOffset
            }
            return true
        }
        offsetPx = target
        return true
    }

    /// The text fragment to draw and its x offset relative to the content's
    /// left edge. The caller clips to the content rect; this is what makes the
    /// line move continuously instead of switching page strings.
    func visibleSlice() -> (text: String, offset: CGFloat)? {
        guard browsing, metricsReady, !characters.isEmpty else { return nil }
        let start = characterIndex(at: offsetPx)
        var end = start
        let right = offsetPx + viewportWidth
        while end < characters.count, prefixWidths[end + 1] <= right + 2 { end += 1 }
        if end < characters.count { end += 1 }
        if end <= start { end = min(characters.count, start + 1) }
        let text = String(characters[start..<end])
        return (text, prefixWidths[start] - offsetPx)
    }

    func dismiss() {
        browsing = false
        browseDeadline = nil
        offsetPx = 0
    }

    func reset() {
        sessionId = nil
        resetContent()
    }

    /// Pause the five-second return-to-live timer while a finger is down.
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
        scrollSource = ""
        characters = []
        prefixWidths = []
        totalWidth = 0
        metricsReady = false
        offsetPx = 0
        browsing = false
        browseDeadline = nil
    }

    private func prepareMetrics() {
        let font = BarStyle.bodyFont
        var widths: [CGFloat] = [0]
        var running: CGFloat = 0
        for character in characters {
            let width = NSAttributedString(string: String(character), attributes: [.font: font]).size().width
            running += width
            widths.append(running)
        }
        prefixWidths = widths
        totalWidth = running
        metricsReady = true
        offsetPx = max(0, min(offsetPx, maxOffset))
    }

    /// Largest character index whose left edge is at or before `offset`.
    private func characterIndex(at offset: CGFloat) -> Int {
        var low = 0
        var high = characters.count
        while low < high {
            let middle = (low + high + 1) / 2
            if prefixWidths[middle] <= offset { low = middle }
            else { high = middle - 1 }
        }
        return min(low, max(0, characters.count - 1))
    }

    private static func joined(_ messages: [DshBridgeMessage]) -> String {
        let parts = messages.map { normalize($0.text) }.filter { !$0.isEmpty }
        return parts.joined(separator: "  ·  ")
    }

    private static func normalize(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
