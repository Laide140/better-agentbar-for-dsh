import AppKit

final class BarView: NSView {
    var model = BarModel(primary: nil, others: [], today: TodayStats(), tick: 0)
    var widthConstraint: NSLayoutConstraint?

    /// 长按某个卡片后进入的操作态
    var actionTarget: AgentSnapshot?

    private var hitLayout = BarLayout()
    private var didLogSize = false
    var hasDrawn: Bool { didLogSize }
    private var calibrating = false
    private var pressStart: (point: NSPoint, at: Date)?
    private var swipedDuringPress = false
    private var scrollDragLastX: CGFloat?
    private var labelSwitchedDuringPress = false

    private let longPressSeconds: TimeInterval = 0.55
    private let swipeArmPoints: CGFloat = 10

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        allowedTouchTypes = [.indirect, .direct]
        wantsRestingTouches = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        allowedTouchTypes = [.indirect, .direct]
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func beginCalibration() {
        calibrating = true
        needsDisplay = true
        Log.write("进入右侧边界校准")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        adoptPanelWidth()
    }

    override func layout() {
        super.layout()
        adoptPanelWidth()
    }

    /// 真实可用宽度由 _NSFunctionRowPanel 决定，不同机型不一样，
    /// 直接读窗口尺寸自适应，不写死数字。
    private func adoptPanelWidth() {
        guard let constraint = widthConstraint,
              let panelWidth = window?.frame.width,
              panelWidth > 200 else { return }
        if abs(constraint.constant - panelWidth) > 0.5 {
            constraint.constant = panelWidth
            Log.write("面板宽度实测 \(Int(panelWidth))，已适配布局")
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if !didLogSize {
            didLogSize = true
            let windowDesc = window.map { "\(type(of: $0)) frame=\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "无 window"
            let superDesc = superview.map { "\(type(of: $0)) bounds=\(Int($0.bounds.width))x\(Int($0.bounds.height))" } ?? "无 superview"
            Log.write("实测：view bounds=\(Int(bounds.width))x\(Int(bounds.height)) | \(superDesc) | \(windowDesc)")
        }

        // 每次画之前同步一遍主题与结构：面板改完立刻生效，不用重挂
        BarStyle.theme = AgentBarConfig.theme
        // 系统已经把面板调暗了：同一套配色换成高对比版，暗着也能读出字
        if TouchBarBacklight.shared.isDimmed {
            BarStyle.theme = BarStyle.theme.dimBoosted()
        }
        BarStyle.structure = AgentBarConfig.structure

        // OLED protection: a fully black bar, but keep receiving touches so a
        // long press can bring the content back.
        if AgentBarConfig.displayHidden, !calibrating, !AgentBarConfig.rulerMode {
            NSColor.black.setFill()
            NSBezierPath(rect: bounds).fill()
            hitLayout = BarLayout()
            return
        }

        if AgentBarConfig.rulerMode || calibrating {
            BarRenderer.drawRuler(in: bounds)
            return
        }

        // The balance warning owns the whole physical bar, including any area
        // that is normally reserved for the Control Strip.
        let overlayActive = model.bridge?.fresh == true
            && ((model.bridge?.alert?.isActive() ?? false) || (model.bridge?.recharge?.isActive() ?? false))
        if overlayActive {
            hitLayout = BarRenderer.draw(model, in: bounds, action: nil)
        } else {
            // 背景由渲染器统一填一次，这里不再重复铺
            let contentWidth = max(200, bounds.width - AgentBarConfig.reservedRight)
            let contentRect = NSRect(x: 0, y: 0, width: contentWidth, height: bounds.height)
            hitLayout = BarRenderer.draw(model, in: contentRect, action: actionTarget)
        }
    }

    // MARK: - 触摸：短按=点击，长按=操作菜单

    override func touchesBegan(with event: NSEvent) {
        guard let touch = event.touches(matching: .began, in: self).first else { return }
        let point = touch.location(in: self)

        // 操作行里按下即生效
        if actionTarget != nil {
            performAction(at: point)
            return
        }
        swipedDuringPress = false
        scrollDragLastX = nil
        labelSwitchedDuringPress = false
        DshBridgeScroll.shared.noteInteractionBegan()
        pressStart = (point, Date())
    }

    /// Feed every horizontal movement event into the scroll offset, so the
    /// clipped text moves with the finger at display rate (no page chunks).
    /// A short flick still falls through to resolvePress() on touch-up.
    override func touchesMoved(with event: NSEvent) {
        guard model.bridge != nil, let start = pressStart,
              let touch = event.touches(matching: .moved, in: self).first
        else { return }
        let point = touch.location(in: self)
        let dx = point.x - start.point.x
        let dy = point.y - start.point.y

        if let label = hitLayout.labelRect, label.contains(start.point) {
            // Switching is horizontal on the left chip: left = newer dialogue,
            // right = older dialogue. Do not reverse at an end.
            if !labelSwitchedDuringPress, abs(dx) >= swipeArmPoints, abs(dx) > abs(dy) * 1.2 {
                let bridge = model.bridge
                _ = DshBridgeScroll.shared.switchRound(by: dx < 0 ? 1 : -1,
                                                       bridge: bridge, session: bridge?.session)
                labelSwitchedDuringPress = true
                swipedDuringPress = true
                needsDisplay = true
            }
            return
        }

        guard let content = hitLayout.contentRect, content.contains(start.point) else { return }
        guard abs(dx) >= swipeArmPoints, abs(dx) > abs(dy) * 1.4 else { return }
        if scrollDragLastX == nil { scrollDragLastX = start.point.x }
        guard let lastX = scrollDragLastX else { return }
        let step = point.x - lastX
        guard abs(step) >= 0.5 else { return }
        let bridge = model.bridge
        let wasBrowsing = DshBridgeScroll.shared.isBrowsing
        _ = DshBridgeScroll.shared.scroll(by: step, bridge: bridge, session: bridge?.session)
        swipedDuringPress = true
        scrollDragLastX = point.x
        needsDisplay = true
        if wasBrowsing != DshBridgeScroll.shared.isBrowsing {
            Log.write("拖动内容：\(DshBridgeScroll.shared.isBrowsing ? "进入连续滚动" : "回到实时内容")")
        }
    }

    override func touchesCancelled(with event: NSEvent) {
        pressStart = nil
        swipedDuringPress = false
        scrollDragLastX = nil
        labelSwitchedDuringPress = false
        DshBridgeScroll.shared.noteInteractionEnded()
    }

    override func touchesEnded(with event: NSEvent) {
        defer {
            pressStart = nil
            swipedDuringPress = false
            scrollDragLastX = nil
            labelSwitchedDuringPress = false
            DshBridgeScroll.shared.noteInteractionEnded()
        }
        guard let start = pressStart else { return }
        let point = event.touches(matching: .ended, in: self).first?.location(in: self) ?? start.point
        if swipedDuringPress {
            // Apply the last few pixels since the final move event, but never
            // turn the end of a drag into the content tap.
            let step = point.x - (scrollDragLastX ?? start.point.x)
            if abs(step) >= 0.5, let content = hitLayout.contentRect, content.contains(start.point) {
                let bridge = model.bridge
                _ = DshBridgeScroll.shared.scroll(by: step, bridge: bridge, session: bridge?.session)
                needsDisplay = true
            }
            return
        }
        resolvePress(from: start, to: point, source: "touch")
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if actionTarget != nil {
            performAction(at: point)
            return
        }
        DshBridgeScroll.shared.noteInteractionBegan()
        pressStart = (point, Date())
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            pressStart = nil
            DshBridgeScroll.shared.noteInteractionEnded()
        }
        guard let start = pressStart else { return }
        let point = convert(event.locationInWindow, from: nil)
        resolvePress(from: start, to: point, source: "mouse")
    }

    private func resolvePress(from start: (point: NSPoint, at: Date), to point: NSPoint, source: String) {
        let duration = Date().timeIntervalSince(start.at)
        let moved = hypot(point.x - start.point.x, point.y - start.point.y)

        if calibrating {
            let usable = max(200, min(bounds.width, point.x))
            AgentBarConfig.setReservedRight(bounds.width - usable)
            calibrating = false
            needsDisplay = true
            Log.write("校准完成：可用宽度 \(Int(usable))，右侧保留 \(Int(bounds.width - usable))")
            return
        }

        let dx = point.x - start.point.x
        let dy = point.y - start.point.y
        if model.bridge != nil, let label = hitLayout.labelRect, label.contains(start.point),
           abs(dx) >= 10, abs(dx) > abs(dy) * 1.2 {
            let bridge = model.bridge
            _ = DshBridgeScroll.shared.switchRound(by: dx < 0 ? 1 : -1,
                                                   bridge: bridge, session: bridge?.session)
            needsDisplay = true
            return
        }
        if model.bridge != nil, let content = hitLayout.contentRect, content.contains(start.point),
           abs(dx) >= 26, abs(dx) > abs(dy) * 1.4 {
            let bridge = model.bridge
            _ = DshBridgeScroll.shared.scroll(by: dx, bridge: bridge, session: bridge?.session)
            needsDisplay = true
            return
        }
        // Long press (after swipe checks, so a slow short flick still scrolls).
        if duration >= longPressSeconds, moved < 30 {
            if AgentBarConfig.displayHidden {
                toggleDisplayHidden()
                return
            }
            if model.bridge != nil, !isActionPress(at: start.point) {
                toggleDisplayHidden()
                return
            }
        }
        if AgentBarConfig.displayHidden { return }
        if model.bridge != nil, moved >= 10 { return }

        if model.bridge == nil, duration >= longPressSeconds, moved < 30 {
            if let card = hitLayout.cards.first(where: { $0.rect.contains(point) }) {
                actionTarget = card.snapshot
                needsDisplay = true
                Log.write("长按：\(card.snapshot.project)")
                return
            }
        }
        handleTap(at: point, source: source)
    }

    private func isActionPress(at point: NSPoint) -> Bool {
        if let recharge = hitLayout.alertRechargeRect, recharge.contains(point) { return true }
        return hitLayout.actions.contains { $0.rect.contains(point) }
    }

    /// Long-press anywhere except an actual action button toggles a pure-black
    /// Touch Bar. The state persists in config.json across restarts.
    private func toggleDisplayHidden() {
        AgentBarConfig.displayHidden.toggle()
        if AgentBarConfig.displayHidden {
            actionTarget = nil
            DshBridgeScroll.shared.dismiss()
            hitLayout = BarLayout()
        }
        needsDisplay = true
        Log.write("全部内容显示：\(AgentBarConfig.displayHidden ? "关闭（OLED 防烧屏）" : "开启")")
    }

    private func handleTap(at point: NSPoint, source: String) {
        Log.write("点击 \(source) at (\(Int(point.x)), \(Int(point.y)))  卡片 \(hitLayout.cards.count) 个")

        if model.bridge != nil {
            handleBridgeTap(at: point)
            return
        }

        if let rect = hitLayout.exitFocusRect, rect.contains(point) {
            AgentBarConfig.setFocus(nil)
            Log.write("退出单卡聚焦")
            needsDisplay = true
            return
        }
        if let rect = hitLayout.approvalRect, rect.contains(point) {
            openPrimary()
            return
        }
        for card in hitLayout.cards where card.rect.contains(point) {
            open(url: card.url, cwd: card.cwd, app: card.snapshot.jumpApp)
            return
        }
    }

    private func handleBridgeTap(at point: NSPoint) {
        guard let bridge = model.bridge else { return }
        if bridge.fresh, let recharge = bridge.recharge, recharge.isActive() { return }
        if bridge.fresh, let alert = bridge.alert, alert.isActive() {
            if let recharge = hitLayout.alertRechargeRect, recharge.contains(point) {
                DshBridgeClient.shared.openRecharge()
            }
            return
        }
        if let hit = hitLayout.actions.first(where: { $0.rect.contains(point) }) {
            switch hit.kind {
            case .bridgeStop:
                if let session = bridge.session { DshBridgeClient.shared.stop(sessionId: session.id) }
            case .bridgeSend:
                if let session = bridge.session { DshBridgeClient.shared.submit(sessionId: session.id) }
            case .bridgeApprove:
                if let interaction = bridge.interaction {
                    DshBridgeClient.shared.approve(id: interaction.id, outcome: "allowed-once")
                }
            case .bridgeReject:
                if let interaction = bridge.interaction {
                    DshBridgeClient.shared.approve(id: interaction.id, outcome: "rejected")
                }
            case .bridgeAsk(let optionIndex):
                if let interaction = bridge.interaction {
                    DshBridgeUI.shared.choose(optionAt: optionIndex, in: interaction)
                    needsDisplay = true
                }
            case .bridgeAskNext:
                if let interaction = bridge.interaction {
                    DshBridgeUI.shared.advance(in: interaction)
                    needsDisplay = true
                }
            case .bridgeOpenDSH:
                DshBridgeClient.shared.openDSH()
            default:
                break
            }
            return
        }
        if DshBridgeScroll.shared.isBrowsing {
            DshBridgeScroll.shared.dismiss()
            needsDisplay = true
            return
        }
        // Tapping the non-button part of the focused card brings DSH forward.
        DshBridgeClient.shared.openDSH()
    }

    // MARK: - 操作行

    private func performAction(at point: NSPoint) {
        guard let target = actionTarget else { return }
        guard let hit = hitLayout.actions.first(where: { $0.rect.contains(point) }) else {
            actionTarget = nil
            needsDisplay = true
            return
        }

        let key = Store.key(target)
        switch hit.kind {
        case .focus:
            AgentBarConfig.setFocus(key)
            Log.write("聚焦：\(target.project)")
        case .hide:
            AgentBarConfig.hide(key, hours: 2)
            Log.write("隐藏 2 小时：\(target.project)")
        case .archive:
            AgentBarConfig.archive(key)
            Log.write("归档：\(target.project)")
        case .cancel:
            Log.write("取消操作：\(target.project)")
        default:
            break
        }
        actionTarget = nil
        needsDisplay = true
    }

    private func openPrimary() {
        guard let primary = model.primary else { return }
        open(url: primary.jumpUrl, cwd: primary.cwd, app: primary.jumpApp)
    }

    /// 优先用深链跳回具体会话；没有可用的 scheme 就打开项目目录
    private func open(url: String?, cwd: String?, app: String? = nil) {
        if let raw = url, let u = URL(string: raw), let scheme = u.scheme,
           NSWorkspace.shared.urlForApplication(toOpen: u) != nil {
            NSWorkspace.shared.open(u)
            Log.write("跳转 \(scheme):// \(u.path)")
            return
        }
        // 没有深链的 CLI 类工具：优先把它的宿主应用切到前台
        if let app {
            let bundle = URL(fileURLWithPath: "/Applications/\(app).app")
            if FileManager.default.fileExists(atPath: bundle.path) {
                NSWorkspace.shared.openApplication(at: bundle, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                    if let error { Log.write("激活 \(app) 失败：\(error.localizedDescription)") }
                    else { Log.write("激活 \(app)") }
                }
                return
            }
        }
        if let cwd, FileManager.default.fileExists(atPath: cwd) {
            NSWorkspace.shared.open(URL(fileURLWithPath: cwd))
            Log.write("打开目录 \(cwd)")
            return
        }
        Log.write("没有可用的跳转目标（url=\(url ?? "nil"), cwd=\(cwd ?? "nil")）")
    }
}
