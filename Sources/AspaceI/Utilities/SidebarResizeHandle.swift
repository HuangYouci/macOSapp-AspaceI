import AppKit

/// 側欄與工作區之間的縫，左右拖曳調側欄寬度，連點兩下回到預設寬度。
/// 游標不一定換得過來（AspaceI 不是前景 App 時系統以前景 App 的為準），所以把手自己畫一條短線，滑過時變明顯。
final class SidebarResizeHandle: NSView {
    private static let gripSize = CGSize(width: 4, height: 44)

    private let resize: TaskSidebarPanel.Resize
    private var drag: (mouseX: CGFloat, width: CGFloat, hasMoved: Bool)?
    private var isHovering = false {
        didSet { needsDisplay = true }
    }

    init(frame: CGRect, resize: TaskSidebarPanel.Resize) {
        self.resize = resize
        super.init(frame: frame)
        toolTip = "拖曳調整側欄寬度，連點兩下還原"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("不從 nib 建立")
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways], owner: self))
    }

    override func draw(_ dirtyRect: NSRect) {
        // 完全透明的地方點擊會穿到底下的視窗，鋪一層看不出來的底才收得到滑鼠。
        NSColor.black.withAlphaComponent(0.02).setFill()
        bounds.fill()
        let grip = CGRect(
            x: bounds.midX - Self.gripSize.width / 2,
            y: bounds.midY - Self.gripSize.height / 2,
            width: Self.gripSize.width,
            height: Self.gripSize.height
        )
        NSColor.white.withAlphaComponent(isHovering || drag != nil ? 0.95 : 0.5).setFill()
        NSBezierPath(roundedRect: grip, xRadius: Self.gripSize.width / 2, yRadius: Self.gripSize.width / 2).fill()
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.resizeLeftRight.set()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
    }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount < 2 else {
            drag = nil
            resize.onReset()
            return
        }
        drag = (screenX(event), frame.minX, false)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        self.drag?.hasMoved = true
        resize.onDrag(drag.width + screenX(event) - drag.mouseX)
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        self.drag = nil
        needsDisplay = true
        // 只是點一下沒拖，不算調過寬度。
        if drag.hasMoved {
            resize.onEnd()
        }
    }

    /// 面板跟著變寬，視窗內的座標會跟著動，一律換成螢幕座標比。
    private func screenX(_ event: NSEvent) -> CGFloat {
        window?.convertPoint(toScreen: event.locationInWindow).x ?? event.locationInWindow.x
    }
}
