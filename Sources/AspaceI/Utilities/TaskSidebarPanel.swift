import AppKit
import SwiftUI

/// 任務管理側欄的浮動面板。點了不會把 AspaceI 叫到前景，焦點留給被選的 AI 視窗。
@MainActor
final class TaskSidebarPanel {
    private static let cornerRadius: CGFloat = 12
    /// 面板右邊多出來的一條，剛好是側欄與工作區之間的縫，拿來當拖曳把手。
    private static let handleWidth = TaskModeLayout.margin

    /// 拖曳把手的動作，寬度是側欄該變成多寬。
    struct Resize {
        let onDrag: (CGFloat) -> Void
        let onEnd: () -> Void
        let onReset: () -> Void
    }

    private var panel: NSPanel?

    /// `frame` 是側欄本身的範圍（不含把手），用左上角原點的全域座標，這裡換成 AppKit 的座標。
    func show(frame: CGRect, content: some View, resize: Resize) {
        hide()
        guard let cocoaFrame = Self.cocoaFrame(frame) else { return }
        let panel = NSPanel(contentRect: cocoaFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        // 跟著每個桌面空間、也能疊在全螢幕的 App 上；切桌面、Mission Control、AI 視窗全螢幕時側欄都留著。
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        // AspaceI 被 ⌘H 或「隱藏其他」時側欄不跟著藏。
        panel.canHide = false

        let container = NSView(frame: CGRect(origin: .zero, size: cocoaFrame.size))
        let sidebarSize = CGSize(width: cocoaFrame.width - Self.handleWidth, height: cocoaFrame.height)
        let background = NSVisualEffectView(frame: CGRect(origin: .zero, size: sidebarSize))
        background.material = .sidebar
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = Self.cornerRadius
        background.layer?.cornerCurve = .continuous
        background.layer?.masksToBounds = true
        background.autoresizingMask = [.width, .height]

        let hosting = NSHostingView(rootView: content)
        hosting.frame = background.bounds
        hosting.autoresizingMask = [.width, .height]
        background.addSubview(hosting)
        container.addSubview(background)

        let handle = SidebarResizeHandle(
            frame: CGRect(x: sidebarSize.width, y: 0, width: Self.handleWidth, height: sidebarSize.height),
            resize: resize
        )
        handle.autoresizingMask = [.minXMargin, .height]
        container.addSubview(handle)

        panel.contentView = container
        panel.setFrame(cocoaFrame, display: true)
        panel.orderFrontRegardless()
        self.panel = panel
    }

    /// 調寬度、螢幕互換時用。只改位置大小，側欄內容與捲動位置不重建。
    func move(to frame: CGRect) {
        guard let panel, let cocoaFrame = Self.cocoaFrame(frame) else { return }
        panel.setFrame(cocoaFrame, display: true)
    }

    /// 螢幕暫時不見時先藏起來，不拆掉。
    func setHidden(_ isHidden: Bool) {
        if isHidden {
            panel?.orderOut(nil)
        } else {
            panel?.orderFrontRegardless()
        }
    }

    /// 視窗清單與 ScreenCaptureKit 用的編號，互換動畫要拿它來截側欄。
    var windowID: CGWindowID? {
        guard let panel, panel.windowNumber > 0 else { return nil }
        return CGWindowID(panel.windowNumber)
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }

    private static func cocoaFrame(_ frame: CGRect) -> CGRect? {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return nil }
        return CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width + handleWidth, height: frame.height)
    }
}
