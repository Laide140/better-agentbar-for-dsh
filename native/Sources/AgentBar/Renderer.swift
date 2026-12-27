import AppKit

enum BarAction {
    case focus, hide, archive, cancel
    case bridgeStop
    case bridgeSend
    case bridgeApprove
    case bridgeReject
    case bridgeAsk(Int)
    case bridgeAskNext
    case bridgeOpenDSH
}

struct BarLayout {
    var approvalRect: NSRect?
    var primaryRect: NSRect?
    /// The scrollable text part of the focused DSH card (not title/buttons).
    var contentRect: NSRect?
    /// Left conversation/project chip; vertical swipes here switch conversations.
    var labelRect: NSRect?
    /// Tap target for the "充值" button inside a balance warning.
    var alertRechargeRect: NSRect?
    var cards: [(rect: NSRect, url: String?, cwd: String?, snapshot: AgentSnapshot)] = []
    var actions: [(rect: NSRect, kind: BarAction)] = []
    /// 「← 全部」退出单卡聚焦
    var exitFocusRect: NSRect?
}

enum BarStyle {
    static let height: CGFloat = 30
    static let padding: CGFloat = 24
    static let rightPadding: CGFloat = 12

    /// 当前主题与结构，由 BarView 在每次绘制前刷新；面板改配置后立刻生效
    static var theme: Theme = Themes.midnight
    static var structure = Structure()

    static var background: NSColor { theme.background }
    static var primaryText: NSColor { theme.primaryText }
    static var secondaryText: NSColor { theme.secondaryText }
    static var faintText: NSColor { theme.faintText }
    static var surfaceFill: NSColor { theme.surfaceFill }
    static var surfaceStroke: NSColor { theme.surfaceStroke }
    static var strongFill: NSColor { theme.strongFill }
    static var strongStroke: NSColor { theme.strongStroke }
    static var accent: NSColor { theme.accent }

    static func tint(_ color: NSColor) -> NSColor { Themes.adapt(color, light: theme.isLight) }
    static func phaseTint(_ phase: Phase) -> NSColor { tint(phase.tint) }
    static func providerTint(_ provider: String) -> NSColor { tint(providerAccent(provider)) }

    /// 卡片里项目名的颜色：完成态淡一点
    static func cardText(done: Bool) -> NSColor {
        theme.isLight
            ? NSColor(white: done ? 0.42 : 0.13, alpha: 1)
            : NSColor(white: done ? 0.68 : 0.94, alpha: 1)
    }

    static let statusFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    static let bodyFont = NSFont.systemFont(ofSize: 13, weight: .regular)
    static let monoFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    static let chipFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    static let cardFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    static let smallFont = NSFont.systemFont(ofSize: 11.5, weight: .regular)
    static let smallMono = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
}

enum BarRenderer {

    @discardableResult
    static func draw(_ model: BarModel, in rect: NSRect,
                     action target: AgentSnapshot? = nil) -> BarLayout {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return BarLayout() }

        ctx.setFillColor(BarStyle.background.cgColor)
        ctx.fill(rect)

        if let target { return drawActionRow(target, in: rect) }

        // The DSH Host plugin owns the whole bar while its status document is
        // present: one focused session, or a full-width approval/question.
        if let bridge = model.bridge {
            return drawBridge(bridge, in: rect)
        }

        let structure = BarStyle.structure
        var agents: [AgentSnapshot] = []
        if let primary = model.primary { agents.append(primary) }
        agents.append(contentsOf: model.others)
        agents = agents.filter { $0.isLive || $0.phase == .done }

        if agents.count >= 2, structure.maxCards >= 2 {
            return drawCards(agents, in: rect)
        }
        if let single = agents.first {
            return drawSingle(single, others: [], today: model.today, in: rect, focused: model.focused)
        }
        drawIdle(model, in: rect)
        return BarLayout()
    }

    // MARK: - DSH focused mode

    private static func drawBridge(_ bridge: DshBridgeState, in rect: NSRect) -> BarLayout {
        var layout = BarLayout()
        DshBridgeUI.shared.sync(with: bridge.interaction)
        // A little less outer padding gives the weighted 30-unit (60 ASCII)
        // line plus its trailing dots room without touching the font sizes.
        let left: CGFloat = 14
        let right = rect.maxX - 8

        guard bridge.fresh else {
            DshBridgeScroll.shared.reset()
            drawBridgeChip("DSH", x: left, accent: BarStyle.faintText)
            let chipW = bridgeChipWidth("DSH")
            _ = text(bridge.connected ? "DSH 已离线" : "DSH 尚未连接", x: left + chipW + 10,
                     font: BarStyle.bodyFont, color: BarStyle.secondaryText,
                     maxWidth: right - left - chipW - 10)
            layout.primaryRect = rect
            return layout
        }

        if let recharge = bridge.recharge, recharge.isActive() {
            return drawRechargeNotice(recharge, in: rect)
        }

        if let alert = bridge.alert, alert.isActive() {
            return drawBalanceAlert(alert, in: rect)
        }

        _ = DshBridgeScroll.shared.sync(with: bridge, session: bridge.session)

        if let interaction = bridge.interaction {
            if interaction.isApproval {
                drawApproval(interaction, in: rect, layout: &layout)
                layout.primaryRect = rect
                return layout
            }
            if interaction.isAsk {
                drawAsk(interaction, in: rect, layout: &layout)
                layout.primaryRect = rect
                return layout
            }
        }

        guard let session = bridge.session else {
            drawBridgeChip("DSH", x: left, accent: BarStyle.accent)
            _ = text("未打开会话", x: left + bridgeChipWidth("DSH") + 10,
                     font: BarStyle.bodyFont, color: BarStyle.secondaryText, maxWidth: right - left - 70)
            layout.primaryRect = rect
            return layout
        }

        let busy = session.busy
        let buttonLabel = busy ? "停止" : "发送"
        let buttonW = max(52, measure(buttonLabel, font: BarStyle.chipFont) + 26)
        let buttonRect = NSRect(x: right - buttonW, y: rect.midY - 11, width: buttonW, height: 22)
        let buttonEnabled = busy ? session.canStop : session.canSend
        let buttonTint = busy
            ? BarStyle.tint(NSColor(srgbRed: 1.0, green: 0.45, blue: 0.42, alpha: 1))
            : BarStyle.accent

        let chip = fit(DshBridgeScroll.shared.currentLabel(fallback: session.titleShort),
                       font: BarStyle.chipFont, maxWidth: 160)
        let chipRect = drawBridgeChip(chip, x: left, accent: BarStyle.accent)
        // Generous full-height zone around the project chip: a 30pt-tall Touch
        // Bar leaves very little vertical travel, so do not require a precise
        // press on the pill itself.
        layout.labelRect = NSRect(x: rect.minX, y: rect.minY,
                                  width: chipRect.maxX - rect.minX + 4, height: rect.height)
        let contentX = chipRect.maxX + 10
        let contentMax = max(20, buttonRect.minX - 12 - contentX)
        layout.contentRect = NSRect(x: contentX, y: 0, width: contentMax, height: rect.height)
        DshBridgeScroll.shared.setViewportWidth(contentMax)
        if DshBridgeScroll.shared.isBrowsing, let slice = DshBridgeScroll.shared.visibleSlice() {
            // Reading history hides the thinking/tool line: only conversation
            // text is drawn at a continuous pixel offset and clipped at the
            // content edges (no 30-character pagination).
            let drawWidth = measure(slice.text, font: BarStyle.bodyFont) + 8
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: contentX, y: 0, width: contentMax, height: rect.height)).addClip()
            _ = text(slice.text, x: contentX + slice.offset, font: BarStyle.bodyFont,
                     color: BarStyle.primaryText, maxWidth: drawWidth)
            NSGraphicsContext.restoreGraphicsState()
        } else if session.done {
            drawCompletion(in: NSRect(x: contentX, y: 0, width: contentMax, height: rect.height))
        } else if session.daze {
            drawDazeWhale(in: NSRect(x: contentX, y: 0, width: contentMax, height: rect.height))
        } else if session.clock {
            drawIdleClock(in: NSRect(x: contentX, y: 0, width: contentMax, height: rect.height))
        } else if busy, let activity = session.activityDisplay, !activity.isEmpty {
            // Two compact rows: the live thought/tool operation above, the
            // latest reply below. Both stay within the 30pt function-row height.
            let topFont = BarStyle.chipFont
            let bottomFont = BarStyle.smallFont
            let topY = BarStyle.height - lineHeight(topFont) - 0.5
            let bottomY: CGFloat = 1.0
            let tint = session.activityKind == "thinking"
                ? BarStyle.phaseTint(.thinking)
                : BarStyle.phaseTint(.tool)
            _ = textAt(fit(activity, font: topFont, maxWidth: contentMax),
                       x: contentX, y: topY, font: topFont, color: tint, maxWidth: contentMax)
            _ = textAt(fit(session.display, font: bottomFont, maxWidth: contentMax),
                       x: contentX, y: bottomY, font: bottomFont,
                       color: session.display == "输入框为空" ? BarStyle.faintText : BarStyle.secondaryText,
                       maxWidth: contentMax)
        } else {
            _ = text(fit(session.display, font: BarStyle.bodyFont, maxWidth: contentMax),
                     x: contentX, font: BarStyle.bodyFont,
                     color: session.display == "输入框为空" ? BarStyle.faintText : BarStyle.primaryText,
                     maxWidth: contentMax)
        }

        drawBridgeButton(buttonLabel, rect: buttonRect, tint: buttonTint, enabled: buttonEnabled)
        if buttonEnabled {
            layout.actions.append((buttonRect, busy ? .bridgeStop : .bridgeSend))
        }
        layout.primaryRect = rect
        return layout
    }

    /// Green tick + "工作完成！" for the five seconds after a successful turn.
    private static func drawCompletion(in rect: NSRect) {
        let green = NSColor(srgbRed: 0.22, green: 0.86, blue: 0.46, alpha: 1)
        let message = "工作完成！"
        let font = BarStyle.bodyFont
        let textWidth = measure(message, font: font)
        let iconWidth: CGFloat = 12
        let gap: CGFloat = 6
        let total = iconWidth + gap + textWidth
        let startX = rect.midX - total / 2
        let midY = rect.midY
        let tick = NSBezierPath()
        tick.move(to: NSPoint(x: startX + 1.5, y: midY - 0.5))
        tick.line(to: NSPoint(x: startX + 4.6, y: midY - 3.7))
        tick.line(to: NSPoint(x: startX + 10.5, y: midY + 4.2))
        tick.lineWidth = 2.2
        tick.lineCapStyle = .round
        tick.lineJoinStyle = .round
        green.setStroke()
        tick.stroke()
        _ = text(message, x: startX + iconWidth + gap, font: font,
                 color: BarStyle.primaryText, maxWidth: textWidth + 4)
    }

    /// A little whale swimming back and forth in the waves while the agent is
    /// busy but has not emitted any live text, reasoning or tool yet. It only
    /// bobs/swims with a tiny tilt (never rolls through 360°) and its travel is
    /// bounded so the whole whale stays inside the content area.
    private static func drawDazeWhale(in rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, rect.width > 56 else { return }
        let time = Date().timeIntervalSince1970
        context.saveGState()
        context.clip(to: rect)

        drawWave(time: time, in: rect, baseY: 5.2, amplitude: 1.15, speed: 2.0,
                 phase: 0.0, color: NSColor(srgbRed: 0.25, green: 0.62, blue: 0.95, alpha: 0.34))
        drawWave(time: time, in: rect, baseY: 2.8, amplitude: 0.9, speed: -1.4,
                 phase: 1.9, color: NSColor(srgbRed: 0.35, green: 0.72, blue: 1.0, alpha: 0.25))

        let swim = time * 0.95
        let travel = max(0, min(88, rect.width / 2 - 30))
        let center = CGPoint(x: rect.midX + sin(swim) * travel,
                             y: rect.midY + 2.0 + sin(time * 2.2) * 1.0)
        let facingRight = cos(swim) >= 0
        let tilt = sin(time * 2.0) * 0.07
        context.saveGState()
        context.translateBy(x: center.x, y: center.y)
        if !facingRight { context.scaleBy(x: -1, y: 1) }
        context.rotate(by: tilt)
        drawWhaleBody(time: time)
        context.restoreGState()
        context.restoreGState()
    }

    private static func drawWave(time: TimeInterval, in rect: NSRect, baseY: CGFloat,
                                 amplitude: CGFloat, speed: Double, phase: Double, color: NSColor) {
        let path = NSBezierPath()
        var x = rect.minX - 4
        var first = true
        while x <= rect.maxX + 4 {
            let local = Double((x - rect.minX) / 18.0)
            let y = rect.minY + baseY + CGFloat(sin(local + time * speed + phase)) * amplitude
            if first {
                path.move(to: NSPoint(x: x, y: y))
                first = false
            } else {
                path.line(to: NSPoint(x: x, y: y))
            }
            x += 4
        }
        path.lineWidth = 1.2
        color.setStroke()
        path.stroke()
    }

    private static func drawWhaleBody(time: TimeInterval) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let whale = NSColor(srgbRed: 0.45, green: 0.78, blue: 1.0, alpha: 1)
        let belly = NSColor(srgbRed: 0.80, green: 0.94, blue: 1.0, alpha: 1)
        let dark = NSColor(srgbRed: 0.12, green: 0.28, blue: 0.48, alpha: 1)

        // Tail swishes around its root; it is not a full-body rotation.
        context.saveGState()
        context.translateBy(x: -12, y: 0)
        context.rotate(by: sin(time * 7.0) * 0.30)
        let tail = NSBezierPath()
        tail.move(to: NSPoint(x: 0, y: 0))
        tail.line(to: NSPoint(x: -11, y: 6.5))
        tail.curve(to: NSPoint(x: -10, y: -6.5),
                   controlPoint1: NSPoint(x: -7, y: 2), controlPoint2: NSPoint(x: -7, y: -2))
        tail.close()
        whale.setFill()
        tail.fill()
        context.restoreGState()

        let body = NSBezierPath(ovalIn: NSRect(x: -14, y: -6.5, width: 29, height: 13))
        whale.setFill()
        body.fill()
        let bellyPath = NSBezierPath(ovalIn: NSRect(x: -8, y: -6.5, width: 22, height: 5.8))
        belly.setFill()
        bellyPath.fill()

        let fin = NSBezierPath()
        fin.move(to: NSPoint(x: -2, y: -5.5))
        fin.line(to: NSPoint(x: 3, y: -10.5))
        fin.line(to: NSPoint(x: 6, y: -5.5))
        fin.close()
        whale.setFill()
        fin.fill()
        dark.setFill()
        NSBezierPath(ovalIn: NSRect(x: 8, y: 1.0, width: 2.0, height: 2.0)).fill()

        let dropY = 6.8 + CGFloat((sin(time * 3.0) + 1.0) / 2.0) * 1.4
        let drop = NSBezierPath(ovalIn: NSRect(x: 4, y: dropY, width: 2.0, height: 2.0))
        belly.setFill()
        drop.fill()
    }

    // MARK: - 空闲翻页时钟

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        formatter.timeZone = .current
        return formatter
    }()

    private static let clockFont = NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .bold)

    /// Ten quiet seconds after a completed turn, the empty composer becomes a
    /// local HH:mm:ss split-flap clock with animated fireworks behind it.
    private static func drawIdleClock(in rect: NSRect) {
        guard rect.width > 80 else { return }
        let now = Date()
        let time = now.timeIntervalSince1970
        drawFireworks(in: rect, time: time)

        let current = clockFormatter.string(from: now)
        let previous = clockFormatter.string(from: now.addingTimeInterval(-1))
        let fraction = time - floor(time)
        let flipDuration = 0.34
        let progress: CGFloat = (current != previous && fraction < flipDuration)
            ? CGFloat(fraction / flipDuration)
            : 1
        drawFlipClock(current: current, previous: previous, progress: progress, in: rect)
    }

    private static func drawFlipClock(current: String, previous: String,
                                     progress: CGFloat, in rect: NSRect) {
        let currentDigits = current.filter { $0.isNumber }
        let previousDigits = previous.filter { $0.isNumber }
        guard currentDigits.count == 6, previousDigits.count == 6 else { return }

        let tileW: CGFloat = 21
        let tileH: CGFloat = 24
        let gap: CGFloat = 2
        let colonW: CGFloat = 8
        let totalW = 6 * tileW + 3 * gap + 2 * (2 + colonW + 2)
        let tileY = rect.midY - tileH / 2
        let light = BarStyle.theme.isLight
        let tileFill = light
            ? NSColor(srgbRed: 0.10, green: 0.14, blue: 0.24, alpha: 0.94)
            : NSColor(white: 1.0, alpha: 0.10)
        let tileStroke = light
            ? NSColor(white: 1.0, alpha: 0.18)
            : NSColor(white: 1.0, alpha: 0.20)
        let digitColor = light ? NSColor.white : BarStyle.primaryText

        var x = rect.midX - totalW / 2
        var index = 0
        for group in 0..<3 {
            for offset in 0..<2 {
                let tile = NSRect(x: x, y: tileY, width: tileW, height: tileH)
                let newDigit = String(currentDigits[currentDigits.index(currentDigits.startIndex,
                                                                        offsetBy: index)])
                let oldDigit = String(previousDigits[previousDigits.index(previousDigits.startIndex,
                                                                          offsetBy: index)])
                drawClockTile(tile: tile, digit: newDigit, fill: tileFill, stroke: tileStroke,
                              digitColor: digitColor)
                if newDigit != oldDigit, progress < 1 {
                    drawClockFlip(tile: tile, oldDigit: oldDigit, progress: progress,
                                  digitColor: digitColor)
                }
                x += tileW
                if offset == 0 { x += gap }
                index += 1
            }
            if group < 2 {
                x += 2
                drawClockColon(x: x, width: colonW, tileY: tileY, tileH: tileH)
                x += colonW + 2
            }
        }
    }

    private static func drawClockTile(tile: NSRect, digit: String, fill: NSColor, stroke: NSColor,
                                      digitColor: NSColor) {
        let path = NSBezierPath(roundedRect: tile, xRadius: 3, yRadius: 3)
        fill.setFill()
        path.fill()
        stroke.setStroke()
        path.lineWidth = 0.8
        path.stroke()
        drawClockGlyph(digit, in: tile, color: digitColor)
        let seam = NSBezierPath()
        seam.move(to: NSPoint(x: tile.minX + 1.5, y: tile.midY))
        seam.line(to: NSPoint(x: tile.maxX - 1.5, y: tile.midY))
        seam.lineWidth = 0.8
        NSColor(white: 0, alpha: 0.38).setStroke()
        seam.stroke()
    }

    private static func drawClockGlyph(_ digit: String, in tile: NSRect, color: NSColor) {
        let lh = lineHeight(clockFont)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byClipping
        let text = NSAttributedString(string: digit, attributes: [
            .font: clockFont,
            .foregroundColor: color,
            .paragraphStyle: style
        ])
        text.draw(in: NSRect(x: tile.minX, y: tile.midY - lh / 2 + 0.4,
                             width: tile.width, height: lh))
    }

    private static func drawClockColon(x: CGFloat, width: CGFloat, tileY: CGFloat, tileH: CGFloat) {
        let dotSize: CGFloat = 2.6
        let color = BarStyle.secondaryText
        color.setFill()
        for offset in [-tileH * 0.20, tileH * 0.20] {
            let dotY = tileY + tileH / 2 + offset
            NSBezierPath(ovalIn: NSRect(x: x + width / 2 - dotSize / 2,
                                        y: dotY - dotSize / 2,
                                        width: dotSize, height: dotSize)).fill()
        }
    }

    private static func drawClockFlip(tile: NSRect, oldDigit: String,
                                      progress: CGFloat, digitColor: NSColor) {
        let midY = tile.midY
        let topHalf = NSRect(x: tile.minX, y: midY, width: tile.width, height: tile.height / 2)
        let bottomHalf = NSRect(x: tile.minX, y: tile.minY,
                                width: tile.width, height: tile.height / 2)

        if progress < 0.5 {
            // Old bottom stays put; the old top flap folds down into the hinge,
            // revealing the new top half underneath.
            drawClockGlyphClipped(oldDigit, in: tile, clip: bottomHalf, scale: 1,
                                  digitColor: digitColor)
            drawClockGlyphClipped(oldDigit, in: tile, clip: topHalf,
                                  scale: 1 - progress * 2, digitColor: digitColor)
        } else {
            // The old bottom flap continues downward and shrinks away.
            drawClockGlyphClipped(oldDigit, in: tile, clip: bottomHalf,
                                  scale: 2 - progress * 2, digitColor: digitColor)
        }
    }

    private static func drawClockGlyphClipped(_ digit: String, in tile: NSRect, clip: NSRect,
                                               scale: CGFloat, digitColor: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        NSBezierPath(rect: clip).addClip()
        if scale < 1 {
            context.translateBy(x: 0, y: tile.midY)
            context.scaleBy(x: 1, y: max(0.01, scale))
            context.translateBy(x: 0, y: -tile.midY)
        }
        drawClockGlyph(digit, in: tile, color: digitColor)
        context.restoreGState()
    }

    private static func drawFireworks(in rect: NSRect, time: TimeInterval) {
        let gold = NSColor(srgbRed: 1.0, green: 0.80, blue: 0.32, alpha: 1)
        let cyan = NSColor(srgbRed: 0.38, green: 0.86, blue: 1.0, alpha: 1)
        let pink = NSColor(srgbRed: 1.0, green: 0.46, blue: 0.72, alpha: 1)
        let green = NSColor(srgbRed: 0.42, green: 0.95, blue: 0.62, alpha: 1)
        let bursts: [(fraction: CGFloat, period: Double, offset: Double, colors: [NSColor])] = [
            (0.06, 2.9, 0.0, [gold, cyan]),
            (0.18, 3.2, 0.9, [pink, gold]),
            (0.30, 2.6, 1.8, [cyan, green]),
            (0.70, 2.8, 0.4, [cyan, green]),
            (0.82, 3.1, 1.3, [gold, pink]),
            (0.94, 2.7, 2.2, [pink, cyan])
        ]
        let lifetime = 1.7

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        for (index, burst) in bursts.enumerated() {
            let age = (time + burst.offset).truncatingRemainder(dividingBy: burst.period)
            guard age < lifetime else { continue }
            let progress = CGFloat(age / lifetime)
            let fade = pow(1 - progress, 1.05)
            let origin = CGPoint(x: rect.minX + rect.width * burst.fraction, y: rect.midY + 1.0)
            let radius = progress * min(28, rect.height * 0.92)
            for particle in 0..<16 {
                let angle = Double(particle) / 16.0 * 2.0 * Double.pi + Double(index) * 0.7
                let variation = 0.68 + 0.32 * CGFloat((particle * 5 + index * 3) % 7) / 6.0
                let distance = radius * variation
                let point = CGPoint(x: origin.x + CGFloat(cos(angle)) * distance,
                                    y: origin.y + CGFloat(sin(angle)) * distance - progress * progress * 4.0)
                let size = max(1.5, (1 - progress) * 2.8)
                let color = burst.colors[particle % burst.colors.count]
                let alpha = fade * 0.95
                color.withAlphaComponent(alpha * 0.20).setFill()
                NSBezierPath(ovalIn: NSRect(x: point.x - size * 1.5, y: point.y - size * 1.5,
                                            width: size * 3.0, height: size * 3.0)).fill()
                color.withAlphaComponent(alpha).setFill()
                NSBezierPath(ovalIn: NSRect(x: point.x - size / 2, y: point.y - size / 2,
                                            width: size, height: size)).fill()
                let tail = NSBezierPath()
                tail.move(to: point)
                tail.line(to: NSPoint(x: point.x - CGFloat(cos(angle)) * (1.4 + progress * 4.0),
                                      y: point.y - CGFloat(sin(angle)) * (1.4 + progress * 4.0) + 1.0))
                tail.lineWidth = 1.0
                color.withAlphaComponent(alpha * 0.5).setStroke()
                tail.stroke()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func drawBalanceAlert(_ alert: DshBridgeAlert, in rect: NSRect) -> BarLayout {
        var layout = BarLayout()
        let red = NSColor(srgbRed: 0.68, green: 0.02, blue: 0.02, alpha: 1)
        let yellow = NSColor(srgbRed: 1.0, green: 0.86, blue: 0.12, alpha: 1)
        red.setFill()
        rect.fill()

        if alert.flash {
            let phase = Int((Date().timeIntervalSince1970 * 5).rounded(.down)) % 2
            let border = NSRect(x: rect.minX + 2, y: rect.minY + 2,
                                width: rect.width - 4, height: rect.height - 4)
            let path = NSBezierPath(roundedRect: border, xRadius: 5, yRadius: 5)
            yellow.withAlphaComponent(phase == 0 ? 1.0 : 0.18).setStroke()
            path.lineWidth = 3.5
            path.stroke()
        }

        let font = NSFont.systemFont(ofSize: 17, weight: .bold)
        let messageWidth = measure(alert.message, font: font)
        let buttonFont = NSFont.systemFont(ofSize: 13.5, weight: .bold)
        let buttonLabel = "充值"
        let buttonW = max(58, measure(buttonLabel, font: buttonFont) + 26)
        let gap: CGFloat = 10
        let totalW = messageWidth + gap + buttonW
        let textX = rect.midX - totalW / 2
        let textY = (rect.height - lineHeight(font)) / 2
        _ = textAt(alert.message, x: textX, y: textY,
                   font: font, color: yellow, maxWidth: messageWidth + 4)

        let buttonRect = NSRect(x: textX + messageWidth + gap, y: rect.midY - 12,
                                width: buttonW, height: 24)
        let buttonPath = NSBezierPath(roundedRect: buttonRect, xRadius: 7, yRadius: 7)
        yellow.withAlphaComponent(0.95).setFill()
        buttonPath.fill()
        let labelWidth = measure(buttonLabel, font: buttonFont)
        _ = textAt(buttonLabel, x: buttonRect.minX + (buttonRect.width - labelWidth) / 2,
                   y: buttonRect.minY + (buttonRect.height - lineHeight(buttonFont)) / 2,
                   font: buttonFont, color: red, maxWidth: buttonRect.width - 8)
        layout.alertRechargeRect = buttonRect
        layout.primaryRect = rect
        return layout
    }

    private static func drawRechargeNotice(_ notice: DshBridgeRecharge, in rect: NSRect) -> BarLayout {
        var layout = BarLayout()
        let green = NSColor(srgbRed: 0.08, green: 0.58, blue: 0.30, alpha: 1)
        green.setFill()
        rect.fill()
        let font = NSFont.systemFont(ofSize: 17, weight: .bold)
        let width = measure(notice.message, font: font)
        let y = (rect.height - lineHeight(font)) / 2
        _ = textAt(notice.message, x: rect.midX - width / 2, y: y,
                   font: font, color: .white, maxWidth: rect.width - 16)
        layout.primaryRect = rect
        return layout
    }

    private static func drawApproval(_ interaction: DshBridgeInteraction,
                                     in rect: NSRect, layout: inout BarLayout) {
        let left = BarStyle.padding
        let right = rect.maxX - BarStyle.rightPadding
        let approve = interaction.approveLabel ?? "允许"
        let reject = interaction.rejectLabel ?? "拒绝"
        let approveW = max(54, measure(approve, font: BarStyle.chipFont) + 24)
        let rejectW = max(54, measure(reject, font: BarStyle.chipFont) + 24)
        let rejectRect = NSRect(x: right - rejectW, y: rect.midY - 11, width: rejectW, height: 22)
        let approveRect = NSRect(x: rejectRect.minX - 8 - approveW, y: rect.midY - 11,
                                 width: approveW, height: 22)

        let chip = drawBridgeChip("命令审批", x: left, accent: BarStyle.phaseTint(.waitingApproval))
        var prompt = interaction.prompt ?? "请求执行命令"
        if let tool = interaction.toolName, !tool.isEmpty, !prompt.localizedCaseInsensitiveContains(tool) {
            prompt = "\(tool)：\(prompt)"
        }
        let promptX = chip.maxX + 10
        let promptMax = max(20, approveRect.minX - 12 - promptX)
        _ = text(fit(prompt, font: BarStyle.bodyFont, maxWidth: promptMax),
                 x: promptX, font: BarStyle.bodyFont, color: BarStyle.primaryText,
                 maxWidth: promptMax)

        drawBridgeButton(approve, rect: approveRect,
                         tint: BarStyle.tint(NSColor(srgbRed: 0.28, green: 0.85, blue: 0.51, alpha: 1)),
                         enabled: true)
        drawBridgeButton(reject, rect: rejectRect,
                         tint: BarStyle.tint(NSColor(srgbRed: 1.0, green: 0.45, blue: 0.42, alpha: 1)),
                         enabled: true)
        layout.actions.append((approveRect, .bridgeApprove))
        layout.actions.append((rejectRect, .bridgeReject))
    }

    private static func drawAsk(_ interaction: DshBridgeInteraction,
                                in rect: NSRect, layout: inout BarLayout) {
        guard let current = DshBridgeUI.shared.current(for: interaction) else {
            drawBridgeChip("DSH 提问", x: BarStyle.padding, accent: BarStyle.phaseTint(.waitingApproval))
            _ = text("请在 DSH 中查看问题", x: BarStyle.padding + bridgeChipWidth("DSH 提问") + 10,
                     font: BarStyle.bodyFont, color: BarStyle.secondaryText,
                     maxWidth: rect.maxX - BarStyle.rightPadding - BarStyle.padding - 130)
            return
        }

        let left = BarStyle.padding
        let right = rect.maxX - BarStyle.rightPadding
        let chipLabel = current.total > 1 ? "提问 \(current.index + 1)/\(current.total)" : "DSH 提问"
        let chip = drawBridgeChip(chipLabel, x: left, accent: BarStyle.phaseTint(.waitingApproval))

        var buttons: [(label: String, action: BarAction, tint: NSColor, selected: Bool)] = []
        for (index, option) in current.question.options.enumerated() {
            let selected = current.selected.contains(index)
            buttons.append((option.label, .bridgeAsk(index), BarStyle.accent, selected))
        }
        if current.question.multiSelect, !current.question.options.isEmpty {
            let next = current.index + 1 < current.total ? "下一题" : "提交"
            buttons.append((next, .bridgeAskNext, BarStyle.phaseTint(.waitingApproval), false))
        }
        if current.question.options.isEmpty {
            buttons.append(("打开 DSH", .bridgeOpenDSH, BarStyle.accent, false))
        }

        let gap: CGFloat = 7
        let promptGap: CGFloat = 12
        let availableForButtons = max(0, right - chip.maxX - promptGap - 120 - CGFloat(buttons.count - 1) * gap)
        let maxButtonW = buttons.isEmpty ? 0 : max(34, min(150, floor(availableForButtons / CGFloat(buttons.count))))
        let actualButtonW = buttons.isEmpty ? 0
            : min(maxButtonW, buttons.map { measure($0.label, font: BarStyle.chipFont) + 24 }.max() ?? maxButtonW)
        let buttonsW = CGFloat(buttons.count) * actualButtonW + CGFloat(max(0, buttons.count - 1)) * gap
        let promptX = chip.maxX + 10
        let promptMax = max(30, right - buttonsW - promptGap - promptX)
        let questionText = current.question.header.map { "\($0) · \(current.question.question)" }
            ?? current.question.question
        _ = text(fit(questionText, font: BarStyle.bodyFont, maxWidth: promptMax),
                 x: promptX, font: BarStyle.bodyFont, color: BarStyle.primaryText,
                 maxWidth: promptMax)

        if !buttons.isEmpty {
            var x = right - buttonsW
            for (index, button) in buttons.enumerated() {
                let r = NSRect(x: x, y: rect.midY - 11, width: actualButtonW, height: 22)
                let label = button.selected ? "✓ " + button.label : button.label
                drawBridgeButton(fit(label, font: BarStyle.chipFont, maxWidth: actualButtonW - 12),
                                 rect: r, tint: button.tint, enabled: true,
                                 selected: button.selected)
                layout.actions.append((r, button.action))
                x += actualButtonW + gap
                _ = index // keep enumeration clear for future per-option data
            }
        }
    }

    @discardableResult
    private static func drawBridgeChip(_ label: String, x: CGFloat, accent: NSColor) -> NSRect {
        let w = bridgeChipWidth(label)
        let r = NSRect(x: x, y: BarStyle.height / 2 - 10, width: w, height: 20)
        let path = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        accent.withAlphaComponent(0.18).setFill()
        path.fill()
        accent.withAlphaComponent(0.55).setStroke()
        path.lineWidth = 1
        path.stroke()
        let tw = measure(label, font: BarStyle.chipFont)
        _ = text(label, x: r.minX + (r.width - tw) / 2, font: BarStyle.chipFont,
                 color: BarStyle.primaryText, maxWidth: r.width)
        return r
    }

    private static func bridgeChipWidth(_ label: String) -> CGFloat {
        measure(label, font: BarStyle.chipFont) + 18
    }

    private static func drawBridgeButton(_ label: String, rect: NSRect, tint: NSColor,
                                         enabled: Bool, selected: Bool = false) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        let fillAlpha: CGFloat = selected ? 0.42 : (enabled ? 0.22 : 0.08)
        let strokeAlpha: CGFloat = enabled ? 0.70 : 0.25
        tint.withAlphaComponent(fillAlpha).setFill()
        path.fill()
        tint.withAlphaComponent(strokeAlpha).setStroke()
        path.lineWidth = selected ? 1.5 : 1
        path.stroke()
        let tw = measure(label, font: BarStyle.chipFont)
        let textColor: NSColor
        if !enabled {
            textColor = BarStyle.faintText
        } else if BarStyle.theme.isLight {
            textColor = BarStyle.primaryText
        } else {
            textColor = selected ? NSColor(white: 1, alpha: 1) : NSColor(white: 0.96, alpha: 0.96)
        }
        _ = text(label, x: rect.minX + (rect.width - tw) / 2, font: BarStyle.chipFont,
                 color: textColor, maxWidth: rect.width - 8)
    }

    /// Fit one line by measuring and marking the cut with ASCII dots. Existing
    /// trailing dots from the Host's logical truncation are not doubled.
    static func fit(_ s: String, font: NSFont, maxWidth: CGFloat) -> String {
        guard maxWidth > 8, measure(s, font: font) > maxWidth else { return s }
        let hadDots = s.hasSuffix("...")
        let body = hadDots ? String(s.dropLast(3)) : s
        let dots = "..."
        var chars = Array(body)
        while !chars.isEmpty {
            let candidate = String(chars) + dots
            if measure(candidate, font: font) <= maxWidth { return candidate }
            chars.removeLast()
        }
        return dots
    }

    // MARK: - 长按后的操作行

    private static func drawActionRow(_ target: AgentSnapshot, in rect: NSRect) -> BarLayout {
        var layout = BarLayout()
        let accent = BarStyle.providerTint(target.provider)
        var x = BarStyle.padding

        let dotRect = NSRect(x: x + 3, y: rect.midY - 3, width: 6, height: 6)
        BarStyle.phaseTint(target.phase).setFill()
        NSBezierPath(ovalIn: dotRect).fill()
        x += 16
        x += text(target.displayName, x: x, font: BarStyle.cardFont,
                  color: BarStyle.primaryText, maxWidth: 220) + 18

        let items: [(String, BarAction, NSColor)] = [
            ("只看这个", .focus, accent),
            ("隐藏 2 小时", .hide, BarStyle.secondaryText),
            ("归档", .archive, BarStyle.tint(NSColor(srgbRed: 1.0, green: 0.45, blue: 0.42, alpha: 1))),
            ("取消", .cancel, BarStyle.faintText)
        ]

        for (label, kind, color) in items {
            let w = measure(label, font: BarStyle.chipFont) + 22
            guard x + w < rect.maxX - BarStyle.rightPadding else { break }
            let r = NSRect(x: x, y: rect.midY - 10, width: w, height: 20)
            let path = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
            color.withAlphaComponent(0.16).setFill()
            path.fill()
            color.withAlphaComponent(0.55).setStroke()
            path.lineWidth = 1
            path.stroke()
            let tw = measure(label, font: BarStyle.chipFont)
            _ = text(label, x: r.minX + (r.width - tw) / 2, font: BarStyle.chipFont,
                     color: BarStyle.primaryText, maxWidth: r.width)
            layout.actions.append((r, kind))
            x += w + 8
        }

        layout.primaryRect = NSRect(x: 0, y: 0, width: rect.width, height: rect.height)
        return layout
    }

    // MARK: - 多进程：每个 agent 一个彩色卡片，点哪个跳哪个

    private static func drawCards(_ agents: [AgentSnapshot], in rect: NSRect) -> BarLayout {
        var layout = BarLayout()
        let structure = BarStyle.structure
        let shown = Array(agents.prefix(structure.maxCards))
        let gap: CGFloat = 8
        let avail = rect.width - BarStyle.padding - BarStyle.rightPadding - gap * CGFloat(shown.count - 1)
        guard avail > 0 else { return layout }
        let cardWidth = avail / CGFloat(shown.count)

        for (index, agent) in shown.enumerated() {
            let x = BarStyle.padding + (cardWidth + gap) * CGFloat(index)
            let cardRect = NSRect(x: x, y: 5, width: cardWidth, height: 20)
            let accent = BarStyle.providerTint(agent.provider)
            let path = NSBezierPath(roundedRect: cardRect, xRadius: 6, yRadius: 6)
            accent.withAlphaComponent(agent.phase == .waitingApproval ? 0.24 : 0.13).setFill()
            path.fill()
            accent.withAlphaComponent(agent.phase == .waitingApproval ? 0.85 : 0.45).setStroke()
            path.lineWidth = 1
            path.stroke()

            // 状态点
            let dotCenter = NSPoint(x: cardRect.minX + 11, y: cardRect.midY)
            if structure.showDot {
                let dot = NSBezierPath(ovalIn: NSRect(x: dotCenter.x - 3, y: dotCenter.y - 3, width: 6, height: 6))
                switch agent.phase {
                case .waitingApproval:
                    NSColor.clear.setFill()
                    dot.fill()
                    BarStyle.phaseTint(agent.phase).setStroke()
                    dot.lineWidth = 1.5
                    dot.stroke()
                case .done:
                    BarStyle.phaseTint(agent.phase).withAlphaComponent(0.55).setFill()
                    dot.fill()
                default:
                    BarStyle.phaseTint(agent.phase).setFill()
                    dot.fill()
                }
            }

            // 右侧信息
            let info: String
            let infoColor: NSColor
            switch agent.phase {
            case .waitingApproval:
                info = "待确认"
                infoColor = BarStyle.phaseTint(agent.phase)
            case .done:
                info = "完成"
                infoColor = BarStyle.phaseTint(agent.phase).withAlphaComponent(0.8)
            default:
                info = structure.showElapsed && (agent.elapsed ?? 0) > 0
                    ? clockText(agent.elapsed ?? 0) : "进行中"
                infoColor = BarStyle.faintText
            }
            let infoFont = agent.phase == .waitingApproval ? BarStyle.chipFont : BarStyle.smallMono
            let infoWidth = measure(info, font: infoFont)
            _ = text(info, x: cardRect.maxX - 9 - infoWidth, font: infoFont, color: infoColor,
                     maxWidth: infoWidth + 2)

            // 中间：软件名 · 会话名（窄卡片只留会话名，靠底色区分软件）
            let textX = dotCenter.x + 9
            let textMax = cardRect.maxX - 9 - infoWidth - 8 - textX
            if textMax > 16 {
                let label = cardWidth >= 210
                    ? "\(providerShort(agent.provider)) · \(agent.displayName)"
                    : agent.displayName
                _ = text(label, x: textX, font: BarStyle.cardFont,
                         color: BarStyle.cardText(done: agent.phase == .done),
                         maxWidth: textMax)
            }

            layout.cards.append((cardRect, agent.jumpUrl, agent.cwd, agent))
        }
        return layout
    }

    // MARK: - 单个 agent：左栏实时状态，右栏今日总量

    private static func drawSingle(_ primary: AgentSnapshot, others: [AgentSnapshot],
                                   today: TodayStats, in rect: NSRect,
                                   focused: Bool) -> BarLayout {
        var layout = BarLayout()
        let structure = BarStyle.structure
        let rightEdge = rect.maxX - BarStyle.rightPadding
        var x = BarStyle.padding

        // 右侧要预留多少：今日轮次 + 可能的按钮
        let summary = structure.showSummary
            ? composeSummary(today, primary: primary, maxWidth: min(260, rect.width * 0.46))
            : nil
        let summaryW = summary.map { measure($0, font: BarStyle.smallMono) } ?? 0
        let showsButton = primary.phase == .waitingApproval || primary.phase == .done
        let buttonLabel = primary.phase == .done ? "打开会话" : "跳回会话"
        let buttonW = showsButton ? measure(buttonLabel, font: BarStyle.chipFont) + 26 : 0

        let exitW: CGFloat = focused
            ? measure("← 全部", font: BarStyle.chipFont) + 22 : 0

        var reserve: CGFloat = 0
        if summaryW > 0 { reserve += summaryW + 16 }
        if buttonW > 0 { reserve += buttonW + 12 }
        if exitW > 0 { reserve += exitW + 10 }

        // 状态灯
        if structure.showDot {
            let center = NSPoint(x: x + 5, y: rect.midY)
            let ring = NSBezierPath(ovalIn: NSRect(x: center.x - 7, y: center.y - 7, width: 14, height: 14))
            BarStyle.phaseTint(primary.phase).withAlphaComponent(0.20).setFill()
            ring.fill()
            let dot = NSBezierPath(ovalIn: NSRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8))
            BarStyle.phaseTint(primary.phase).setFill()
            dot.fill()
            x += 22
        }

        // 状态词
        let statusText = (primary.phase == .waitingApproval && primary.note == "疑似")
            ? "可能待确认" : primary.phase.label
        x += text(statusText, x: x, font: BarStyle.statusFont,
                  color: BarStyle.phaseTint(primary.phase)) + 14

        // 秒表 / 本轮耗时
        if structure.showElapsed, let seconds = primary.elapsed ?? primary.turnDuration {
            x += text(clockText(seconds), x: x, font: BarStyle.monoFont, color: BarStyle.secondaryText) + 16
        }

        // 尾部元素先算宽度，剩下的才是会话名的
        var chipLabel: String?
        if structure.showTool, let tool = primary.tool, !tool.isEmpty, primary.phase != .done {
            chipLabel = shortTool(tool)
        }
        let chipW = chipLabel.map { measure($0, font: BarStyle.chipFont) + 18 + 12 } ?? 0
        let liveOthers = others.filter { $0.isLive }
        let othersW: CGFloat = liveOthers.isEmpty ? 0 : measure("+\(liveOthers.count)", font: BarStyle.chipFont) + 12

        if structure.showProject {
            let sepW: CGFloat = 12
            let projectMax = max(48, rightEdge - reserve - x - sepW - chipW - othersW - 8)
            x += text("·", x: x, font: BarStyle.bodyFont, color: BarStyle.faintText) + sepW
            x += text(primary.displayName, x: x, font: BarStyle.bodyFont, color: BarStyle.primaryText,
                      maxWidth: projectMax) + 12
        }

        if let label = chipLabel {
            x = chip(label, x: x) + 12
        }
        if !liveOthers.isEmpty {
            x += text("+\(liveOthers.count)", x: x, font: BarStyle.chipFont, color: BarStyle.faintText) + 12
        }

        // 今日轮次贴右（有退出按钮时让位）
        let summaryRightEdge = rightEdge - (exitW > 0 ? exitW + 10 : 0)
        if let summary {
            let textX = summaryRightEdge - summaryW
            if textX > x + 24 {
                _ = text(summary, x: textX, font: BarStyle.smallMono, color: BarStyle.secondaryText)
            }
        }

        // 跳回按钮：贴着左侧内容放，放不下再退到右侧
        if showsButton {
            var originX = x + 6
            if originX + buttonW > rightEdge - summaryW - 16 {
                originX = max(BarStyle.padding, rightEdge - summaryW - 16 - buttonW)
            }
            let r = NSRect(x: originX, y: rect.midY - 10, width: buttonW, height: 20)
            let path = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
            let tint = BarStyle.phaseTint(primary.phase)
            tint.withAlphaComponent(primary.phase == .done ? 0.18 : 0.24).setFill()
            path.fill()
            tint.withAlphaComponent(0.65).setStroke()
            path.lineWidth = 1
            path.stroke()
            let tw = measure(buttonLabel, font: BarStyle.chipFont)
            _ = text(buttonLabel, x: r.minX + (r.width - tw) / 2, font: BarStyle.chipFont,
                     color: BarStyle.theme.isLight ? BarStyle.primaryText : NSColor(white: 1, alpha: 0.95),
                     maxWidth: r.width)
            layout.approvalRect = r
        }

        if exitW > 0 {
            let r = NSRect(x: rightEdge - exitW, y: rect.midY - 10, width: exitW, height: 20)
            let path = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
            BarStyle.strongFill.setFill()
            path.fill()
            BarStyle.strongStroke.setStroke()
            path.lineWidth = 1
            path.stroke()
            let label = "← 全部"
            let tw = measure(label, font: BarStyle.chipFont)
            _ = text(label, x: r.minX + (r.width - tw) / 2, font: BarStyle.chipFont,
                     color: BarStyle.primaryText, maxWidth: r.width)
            layout.exitFocusRect = r
        }

        layout.primaryRect = NSRect(x: 0, y: 0, width: rect.width, height: rect.height)
        layout.cards.append((layout.primaryRect!, primary.jumpUrl, primary.cwd, primary))
        return layout
    }

    // MARK: - 空闲：左栏今日总量，右栏宠物

    private static func drawIdle(_ model: BarModel, in rect: NSRect) {
        let today = model.today
        let structure = BarStyle.structure
        var x = BarStyle.padding

        if !structure.showSummary {
            x += text("AgentBar", x: x, font: BarStyle.bodyFont, color: BarStyle.faintText) + 12
        } else if today.isEmpty {
            x += text("AgentBar · 暂无 AI 活动", x: x, font: BarStyle.bodyFont, color: BarStyle.faintText) + 12
        } else {
            x += text("今日", x: x, font: BarStyle.bodyFont, color: BarStyle.faintText) + 10
            x += text("\(today.turns) 轮", x: x, font: BarStyle.statusFont, color: BarStyle.accent) + 14
            x += text("·", x: x, font: BarStyle.bodyFont, color: BarStyle.faintText) + 12
            x += text(today.durationText, x: x, font: BarStyle.monoFont, color: BarStyle.primaryText) + 14
            if today.credits > 0 {
                x += text("·", x: x, font: BarStyle.bodyFont, color: BarStyle.faintText) + 12
                x += text(String(format: "%.1f 积分", today.credits), x: x,
                          font: BarStyle.bodyFont, color: BarStyle.secondaryText) + 12
            }
            if let tokens = today.tokensText {
                x += text("·", x: x, font: BarStyle.bodyFont, color: BarStyle.faintText) + 12
                x += text(tokens, x: x, font: BarStyle.monoFont, color: BarStyle.secondaryText) + 12
            }
            if let cost = today.costText {
                x += text("·", x: x, font: BarStyle.bodyFont, color: BarStyle.faintText) + 12
                x += text(cost, x: x, font: BarStyle.monoFont, color: BarStyle.primaryText) + 12
            }
        }

        guard structure.showPet, rect.width > 420 else { return }

        // 宠物贴右
        let petSize: CGFloat = 26
        let petRect = NSRect(x: rect.maxX - BarStyle.rightPadding - petSize,
                             y: rect.midY - petSize / 2,
                             width: petSize, height: petSize)
        Pet.draw(frame: petFrame(), tint: BarStyle.phaseTint(.thinking), in: petRect)

        let caption = "待命中"
        let w = measure(caption, font: BarStyle.smallFont)
        if petRect.minX - w - 10 > x + 24 {
            _ = text(caption, x: petRect.minX - w - 10, font: BarStyle.smallFont, color: BarStyle.faintText)
        }
    }

    /// 宠物按墙钟走，不再依赖 model.tick（这样没模型变化时也能判断该不该重画）
    static func petFrame(_ date: Date = Date()) -> Int {
        Int(date.timeIntervalSince1970 * 4)
    }

    /// 按优先级拼右栏摘要，放不下的部分自动丢掉
    private static func composeSummary(_ today: TodayStats, primary: AgentSnapshot?,
                                      maxWidth: CGFloat) -> String? {
        var parts: [String] = []
        if today.turns > 0 { parts.append("今日 \(today.turns) 轮") }
        // 金额与 token 优先显示「本会话」，避免拿全天的总量冒充
        if let tokens = primary?.tokens, tokens > 0 {
            parts.append("本会话 " + compactTokens(tokens))
        }
        if let cost = primary?.costCNY, cost > 0 { parts.append(costText(cost)) }
        if parts.count == 1, today.credits > 0 {
            parts.append(String(format: "%.1f 分", today.credits))
        }
        guard !parts.isEmpty else { return nil }

        var chosen: [String] = []
        for part in parts {
            let candidate = (chosen + [part]).joined(separator: " · ")
            if measure(candidate, font: BarStyle.smallMono) <= maxWidth {
                chosen.append(part)
            }
        }
        return chosen.isEmpty ? parts[0] : chosen.joined(separator: " · ")
    }

    // MARK: - 标尺（量真实宽度用）

    static func drawRuler(in rect: NSRect) {
        BarStyle.background.setFill()
        rect.fill()

        var tick: CGFloat = 0
        while tick <= rect.width {
            let major = Int(tick) % 50 == 0
            let h: CGFloat = major ? 17 : 8
            let lineRect = NSRect(x: tick, y: 0, width: 1, height: h)
            if major {
                NSColor(white: 0.95, alpha: 0.9).setFill()
            } else {
                NSColor(white: 0.5, alpha: 0.7).setFill()
            }
            lineRect.fill()
            if major, tick < rect.width - 8 {
                _ = text("\(Int(tick))", x: tick + 3, font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                         color: NSColor(white: 0.85, alpha: 1), maxWidth: 44)
            }
            tick += 25
        }

        // 末端标记：看不到它说明宽度被裁掉了
        let label = "END@\(Int(rect.width))"
        let boldFont = NSFont.systemFont(ofSize: 10, weight: .bold)
        let w = measure(label, font: boldFont)
        if rect.width > w + 8 {
            _ = text(label, x: rect.width - w - 6, font: boldFont,
                     color: NSColor(srgbRed: 1, green: 0.35, blue: 0.35, alpha: 1), maxWidth: w + 2)
        }
    }

    // MARK: - 绘制原语

    @discardableResult
    static func text(_ s: String, x: CGFloat, font: NSFont, color: NSColor,
                     maxWidth: CGFloat = 400) -> CGFloat {
        let lh = lineHeight(font)
        let y = (BarStyle.height - lh) / 2
        return textAt(s, x: x, y: y, font: font, color: color, maxWidth: maxWidth)
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    @discardableResult
    static func textAt(_ s: String, x: CGFloat, y: CGFloat, font: NSFont, color: NSColor,
                       maxWidth: CGFloat = 400) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attr = NSAttributedString(string: s, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ])
        attr.draw(in: NSRect(x: x, y: y, width: maxWidth, height: lineHeight(font)))
        return min(ceil(attr.size().width), maxWidth)
    }

    static func compactTokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM tok", Double(n) / 1_000_000) }
        if n >= 1000 { return String(format: "%.1fk tok", Double(n) / 1000) }
        return "\(n) tok"
    }

    static func costText(_ cost: Double) -> String {
        cost < 0.01 ? "<¥0.01" : String(format: "¥%.2f", cost)
    }

    /// 文本宽度测量带缓存：同一屏里同一个字符串会被量两三遍
    private static var measureCache: [String: CGFloat] = [:]
    private static let measureLock = NSLock()

    static func measure(_ s: String, font: NSFont) -> CGFloat {
        let key = "\(font.fontName)|\(font.pointSize)|\(s)"
        measureLock.lock()
        if let hit = measureCache[key] { measureLock.unlock(); return hit }
        if measureCache.count > 512 { measureCache.removeAll(keepingCapacity: true) }
        measureLock.unlock()

        let w = ceil(NSAttributedString(string: s, attributes: [.font: font]).size().width)
        measureLock.lock()
        measureCache[key] = w
        measureLock.unlock()
        return w
    }

    static func clearCaches() {
        measureLock.lock(); measureCache.removeAll(keepingCapacity: true); measureLock.unlock()
    }

    private static func chip(_ label: String, x: CGFloat) -> CGFloat {
        let w = measure(label, font: BarStyle.chipFont) + 18
        let r = NSRect(x: x, y: BarStyle.height / 2 - 9.5, width: w, height: 19)
        let path = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
        BarStyle.surfaceFill.setFill()
        path.fill()
        BarStyle.surfaceStroke.setStroke()
        path.lineWidth = 1
        path.stroke()
        let tw = measure(label, font: BarStyle.chipFont)
        _ = text(label, x: r.minX + (r.width - tw) / 2, font: BarStyle.chipFont,
                 color: BarStyle.theme.isLight ? BarStyle.primaryText : NSColor(white: 0.85, alpha: 1),
                 maxWidth: r.width)
        return r.maxX
    }

    private static func shortTool(_ tool: String) -> String {
        switch tool {
        case "Bash": return "Bash"
        case "Read": return "Read"
        case "Write", "Edit", "MultiEdit": return "Edit"
        case "WebSearch", "WebFetch": return "Web"
        default: return String(tool.prefix(10))
        }
    }
}

// MARK: - 像素小内核

enum Pet {
    /// 12×12 像素网格，逐格画方块，随帧走动
    static func draw(frame: Int, tint: NSColor, in rect: NSRect) {
        let unit = rect.width / 12.0
        let step = frame / 4
        let walking = step % 2 == 0
        let bob: CGFloat = walking ? 0 : -1

        func px(_ gx: Int, _ gy: Int, _ w: Int = 1, _ h: Int = 1, _ color: NSColor) {
            let r = NSRect(x: rect.minX + CGFloat(gx) * unit,
                           y: rect.minY + CGFloat(gy) * unit,
                           width: CGFloat(w) * unit,
                           height: CGFloat(h) * unit)
            color.setFill()
            r.fill()
        }

        let body = NSColor(srgbRed: 0.16, green: 0.18, blue: 0.22, alpha: 1)
        let edge = NSColor(white: 1, alpha: 0.35)

        px(3, 0, 6, 1, NSColor(white: 1, alpha: 0.08))

        let bx = 2, by = 3
        let bodyRect = NSRect(x: rect.minX + CGFloat(bx) * unit,
                              y: rect.minY + CGFloat(by) * unit + bob * unit,
                              width: 8 * unit, height: 7 * unit)
        let path = NSBezierPath(roundedRect: bodyRect, xRadius: unit * 1.4, yRadius: unit * 1.4)
        body.setFill()
        path.fill()
        edge.setStroke()
        path.lineWidth = max(0.8, unit * 0.18)
        path.stroke()

        let eyeY = by + 4
        px(bx + 2, eyeY, 1, 1, tint)
        px(bx + 5, eyeY, 1, 1, tint)
        px(bx + 3, by + 2, 2, 1, NSColor(white: 0.45, alpha: 1))

        let leftUp = walking ? 0 : 1
        px(bx + 1, by - 1 + leftUp, 2, 1, body)
        px(bx + 5, by - 1 + (1 - leftUp), 2, 1, body)

        px(bx + 3, by + 8, 1, 1, tint.withAlphaComponent(frame % 12 < 8 ? 0.95 : 0.25))
    }
}

// MARK: - 主题适配的小工具
