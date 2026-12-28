import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import AspaceI

struct TaskModeTests {
    private let wide = CGRect(x: -515, y: -1440, width: 2560, height: 1440)
    private let laptop = CGRect(x: 0, y: 33, width: 1452, height: 949)

    @Test("沒拖過時大螢幕的側欄是預設寬度，工作區接在右邊到底")
    func wideLayout() {
        let sidebar = TaskModeLayout.sidebarFrame(in: wide)
        let main = TaskModeLayout.mainFrame(in: wide)
        #expect(sidebar.width == TaskModeLayout.defaultSidebarWidth)
        #expect(sidebar.minX == wide.minX + TaskModeLayout.margin)
        #expect(main.minX == sidebar.maxX + TaskModeLayout.margin)
        #expect(main.maxX == wide.maxX - TaskModeLayout.margin)
        #expect(main.minY == sidebar.minY)
        #expect(main.height == sidebar.height)
    }

    @Test("小螢幕的側欄依比例縮小，不會吃掉工作區")
    func narrowLayout() {
        let narrow = CGRect(x: 0, y: 0, width: 800, height: 600)
        #expect(TaskModeLayout.sidebarWidth(in: CGRect(x: 0, y: 0, width: 1200, height: 800)) == 240)
        // 再小也留得下兩個並排的額度。
        #expect(TaskModeLayout.sidebarWidth(in: narrow) == TaskModeLayout.minSidebarWidth)
        #expect(TaskModeLayout.mainFrame(in: narrow).width == 800 - TaskModeLayout.minSidebarWidth - TaskModeLayout.margin * 3)
    }

    @Test("側欄與工作區都在螢幕可用範圍內、互不重疊")
    func staysInside() {
        for visible in [wide, laptop] {
            let sidebar = TaskModeLayout.sidebarFrame(in: visible)
            let main = TaskModeLayout.mainFrame(in: visible)
            #expect(visible.contains(sidebar))
            #expect(visible.contains(main))
            #expect(!sidebar.intersects(main))
        }
    }

    @MainActor
    @Test("額度只列段、週、月，帶著重置時間；沒有額度是空的")
    func quota() {
        let reset = Date(timeIntervalSince1970: 1_700_000_000)
        let account = Account(
            platform: .claude,
            displayName: "Claude",
            quota: QuotaSnapshot(windows: [
                QuotaWindow(id: "7d", title: "7d", remainingPercentage: 40, resetsAt: nil, kind: .week),
                QuotaWindow(id: "5h", title: "5h", remainingPercentage: 62, resetsAt: reset, kind: .fiveHour)
            ], fetchedAt: .now)
        )
        // 標籤跟著系統語系（zh-Hant 是段／週，en 是 S／W）。
        #expect(TaskModeManager.quota(account) == [
            TaskSidebarView.Quota(title: QuotaWindow.Kind.fiveHour.shortTitle, remainingPercentage: 62, resetsAt: reset),
            TaskSidebarView.Quota(title: QuotaWindow.Kind.week.shortTitle, remainingPercentage: 40, resetsAt: nil)
        ])
        #expect(TaskModeManager.quota(nil).isEmpty)
    }

    @Test("App 忙到 Accessibility 逾時時沿用上一輪的視窗；視窗伺服器不再列出的才拿掉")
    func carriesOverUnresponsiveWindows() {
        let element = AXUIElementCreateApplication(1)
        let busy = TaskWindow(id: 7, pid: 1, title: "busy", frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let gone = TaskWindow(id: 8, pid: 1, title: "gone", frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let fresh = TaskWindow(id: 9, pid: 2, title: "fresh", frame: CGRect(x: 10, y: 10, width: 800, height: 600))
        var scan = TaskWindowScan()
        scan.windows = [fresh]
        scan.elements = [9: element]
        let moved = CGRect(x: 5, y: 5, width: 900, height: 700)
        scan.listed = [7: (order: 0, frame: moved), 9: (order: 1, frame: fresh.frame)]

        let merged = scan.carryingOver([busy, gone], elements: [7: element, 8: element])
        // 疊放順序照視窗伺服器，外框用它最新的。
        #expect(merged.windows.map(\.id) == [7, 9])
        #expect(merged.windows.first?.frame == moved)
        #expect(merged.elements[7] != nil)
        #expect(merged.elements[8] == nil)
    }

    @Test("隱藏、最小化或在別的桌面的視窗留在側欄並排在最後，真的關掉的才拿掉")
    func keepsParkedWindows() {
        let element = AXUIElementCreateApplication(1)
        let hidden = TaskWindow(id: 7, pid: 1, title: "hidden", frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let closed = TaskWindow(id: 8, pid: 1, title: "closed", frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let fresh = TaskWindow(id: 9, pid: 2, title: "fresh", frame: CGRect(x: 10, y: 10, width: 800, height: 600))
        var scan = TaskWindowScan()
        scan.windows = [fresh]
        scan.elements = [9: element]
        scan.listed = [9: (order: 0, frame: fresh.frame)]

        let merged = scan.carryingOver([hidden, closed], elements: [7: element, 8: element], parked: [7])
        #expect(merged.windows.map(\.id) == [9, 7])
        #expect(merged.windows.last?.isParked == true)
        #expect(merged.windows.first?.isParked == false)
        #expect(merged.elements[8] == nil)

        // 叫回來之後視窗伺服器又列出它，就不再標成看不到。
        var back = TaskWindowScan()
        back.listed = [7: (order: 0, frame: hidden.frame)]
        let restored = back.carryingOver(merged.windows, elements: merged.elements)
        #expect(restored.windows.first?.isParked == false)
    }

    @MainActor
    @Test("點側欄後疊放順序還沒跟上時維持點的那個，跟上、逾時或被關掉才交還")
    func selectionHold() {
        let now = ContinuousClock.now
        let pending = (id: CGWindowID(2), until: now + .seconds(1))
        let current: Set<CGWindowID> = [1, 2, 3]

        let lagging = TaskModeManager.resolveSelection(front: 1, pending: pending, now: now, current: current)
        #expect(lagging.selection == 2)
        #expect(lagging.keepsPending)

        let caughtUp = TaskModeManager.resolveSelection(front: 2, pending: pending, now: now, current: current)
        #expect(caughtUp.selection == 2)
        #expect(!caughtUp.keepsPending)

        let expired = TaskModeManager.resolveSelection(front: 1, pending: pending, now: now + .seconds(2), current: current)
        #expect(expired.selection == 1)

        let closed = TaskModeManager.resolveSelection(front: 1, pending: pending, now: now, current: [1, 3])
        #expect(closed.selection == 1)

        let none = TaskModeManager.resolveSelection(front: 3, pending: nil, now: now, current: current)
        #expect(none.selection == 3)
    }

    @Test("互換時還在工作區的視窗直接落在新螢幕的工作區，使用者挪過的不算")
    func workspaceTargetsFollowSwap() {
        let inWorkspace = TaskModeLayout.mainFrame(in: laptop).offsetBy(dx: 1, dy: 0)
        let moved = CGRect(x: 100, y: 100, width: 600, height: 400)
        let targets = TaskModeLayout.workspaceTargets([1: inWorkspace, 2: moved], from: laptop, to: wide)
        #expect(targets == [1: TaskModeLayout.mainFrame(in: wide)])
    }

    @Test("互換後要還原的位置也換到另一個螢幕，兩邊都不在的不動")
    func originalFramesFollowSwap() {
        let laptopScreen = CGRect(x: 0, y: 0, width: 1452, height: 982)
        let wideScreen = CGRect(x: -515, y: -1440, width: 2560, height: 1440)
        let elsewhere = CGRect(x: 5000, y: 0, width: 300, height: 300)
        let original: [CGWindowID: CGRect] = [1: laptop, 2: elsewhere]
        let swapped = TaskModeLayout.swappedFrames(original, screens: [laptopScreen, wideScreen], visible: [laptop, wide])
        #expect(swapped[1] == wide)
        #expect(swapped[2] == elsewhere)
    }

    @Test("拖出來的側欄寬度收在上下限內，工作區剛好填滿剩下的空間")
    func draggedWidth() {
        for (preferred, expected) in [(360, 360), (190, TaskModeLayout.minSidebarWidth), (2000, TaskModeLayout.maxSidebarWidth), (120, TaskModeLayout.collapsedSidebarWidth)] as [(CGFloat, CGFloat)] {
            let sidebar = TaskModeLayout.sidebarFrame(in: wide, preferred: preferred)
            let main = TaskModeLayout.mainFrame(in: wide, preferred: preferred)
            #expect(sidebar.width == expected)
            #expect(main.minX == sidebar.maxX + TaskModeLayout.margin)
            #expect(main.maxX == wide.maxX - TaskModeLayout.margin)
        }
        // 大螢幕上拖的寬度換到小螢幕時不會吃掉工作區。
        #expect(TaskModeLayout.sidebarWidth(in: CGRect(x: 0, y: 0, width: 800, height: 600), preferred: 480) == 320)
    }

    @Test("拖到很窄收成一條；從收起來拉開先回到原本的寬度，再拉才跟著滑鼠")
    func collapsing() {
        let expanded: CGFloat = 340
        #expect(TaskModeLayout.isCollapsed(TaskModeLayout.sidebarWidth(in: wide, preferred: 150)))
        #expect(!TaskModeLayout.isCollapsed(TaskModeLayout.sidebarWidth(in: wide, preferred: 200)))
        #expect(TaskModeLayout.preferredWidth(dragged: 150, startedCollapsed: false, expanded: expanded) == 150)
        #expect(TaskModeLayout.preferredWidth(dragged: 70, startedCollapsed: true, expanded: expanded) == TaskModeLayout.collapsedSidebarWidth)
        #expect(TaskModeLayout.preferredWidth(dragged: 120, startedCollapsed: true, expanded: expanded) == expanded)
        #expect(TaskModeLayout.preferredWidth(dragged: 500, startedCollapsed: true, expanded: expanded) == 500)
    }

    @Test("拖工作區視窗的左邊緣時側欄跟著變寬變窄，移動視窗或拖別的邊不算")
    func followsDraggedEdge() {
        let workspace = TaskModeLayout.mainFrame(in: wide)
        let dragged = CGRect(x: workspace.minX + 80, y: workspace.minY, width: workspace.width - 80, height: workspace.height)
        #expect(TaskModeLayout.sidebarWidth(following: dragged, workspace: workspace, in: wide) == TaskModeLayout.defaultSidebarWidth + 80)
        #expect(TaskModeLayout.sidebarWidth(following: workspace, workspace: workspace, in: wide) == nil)
        #expect(TaskModeLayout.sidebarWidth(following: workspace.offsetBy(dx: 80, dy: 0), workspace: workspace, in: wide) == nil)
        let shorter = CGRect(x: workspace.minX + 80, y: workspace.minY, width: workspace.width - 80, height: workspace.height - 50)
        #expect(TaskModeLayout.sidebarWidth(following: shorter, workspace: workspace, in: wide) == nil)
    }

    @Test("離開位置的視窗調回工作區；隱藏、全螢幕、使用者拖到別的螢幕的不動，點了才叫回來")
    func fitsStrays() {
        let target = TaskModeLayout.mainFrame(in: wide)
        let elsewhere = CGRect(x: 100, y: 100, width: 800, height: 600)
        let isElsewhere: (CGRect) -> Bool = { $0 == elsewhere }
        func window(_ id: CGWindowID, _ frame: CGRect, isParked: Bool = false, isFullScreen: Bool = false) -> TaskWindow {
            TaskWindow(id: id, pid: 1, title: "", frame: frame, isParked: isParked, isFullScreen: isFullScreen)
        }
        var fit = TaskWorkspaceFit()
        // 沒待過工作區的在別的螢幕上，是還沒搬進來，要搬。
        let first = fit.windowsToFit([
            window(1, target), window(2, elsewhere), window(3, target.insetBy(dx: 0, dy: -16)),
            window(4, elsewhere, isParked: true), window(5, wide, isFullScreen: true)
        ], target: target, isElsewhere: isElsewhere)
        #expect(first.map(\.id) == [2, 3])

        #expect(fit.windowsToFit([window(1, elsewhere)], target: target, isElsewhere: isElsewhere).isEmpty)
        fit.recall(1)
        #expect(fit.windowsToFit([window(1, elsewhere)], target: target, isElsewhere: isElsewhere).map(\.id) == [1])
    }

    @Test("螢幕剛變動時系統挪走的視窗要收回來，不當成使用者拿出去的")
    func recollectsAfterDisplayChange() {
        let target = TaskModeLayout.mainFrame(in: wide)
        let elsewhere = CGRect(x: 100, y: 100, width: 800, height: 600)
        var fit = TaskWorkspaceFit()
        let inPlace = [TaskWindow(id: 1, pid: 1, title: "", frame: target)]
        let moved = [TaskWindow(id: 1, pid: 1, title: "", frame: elsewhere)]
        _ = fit.windowsToFit(inPlace, target: target) { $0 == elsewhere }
        fit.reset()
        _ = fit.windowsToFit(inPlace, target: target, marksSettled: false) { $0 == elsewhere }
        #expect(fit.windowsToFit(moved, target: target, marksSettled: false) { $0 == elsewhere }.map(\.id) == [1])
    }

    @Test("App 不肯照大小的視窗試幾次就放棄，工作區大小變了再試")
    func givesUpOnStubbornWindows() {
        let target = TaskModeLayout.mainFrame(in: wide)
        let stubborn = [TaskWindow(id: 1, pid: 1, title: "", frame: target.insetBy(dx: -40, dy: 0))]
        var fit = TaskWorkspaceFit()
        for _ in 0..<TaskWorkspaceFit.maxAttempts {
            #expect(!fit.windowsToFit(stubborn, target: target) { _ in false }.isEmpty)
            fit.recordAttempt([1])
        }
        #expect(fit.windowsToFit(stubborn, target: target) { _ in false }.isEmpty)
        fit.targetChanged()
        #expect(!fit.windowsToFit(stubborn, target: target) { _ in false }.isEmpty)
    }

    @Test("剛調完側欄、還沒跟上新大小的視窗不算貼齊，不能反過來當成使用者拖了邊緣")
    func laggingWindowIsNotAligned() {
        let target = TaskModeLayout.mainFrame(in: wide)
        let window = [TaskWindow(id: 1, pid: 1, title: "", frame: target)]
        var fit = TaskWorkspaceFit()
        _ = fit.windowsToFit(window, target: target) { _ in false }
        #expect(fit.aligned == [1])
        fit.targetChanged()
        #expect(fit.aligned.isEmpty)
        _ = fit.windowsToFit(window, target: TaskModeLayout.mainFrame(in: wide, preferred: 360)) { _ in false }
        #expect(fit.aligned.isEmpty)
    }

    @MainActor
    @Test("App 還在跑就一定有一格：有幾個視窗就幾格，一個都沒有時留一格可以叫回來")
    func everyRunningAppKeepsRow() {
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let first = TaskWindow(id: 7, pid: 1, title: "甲", frame: frame)
        let second = TaskWindow(id: 8, pid: 1, title: "乙", frame: frame, isParked: true)
        typealias Row = TaskModeManager.Row
        #expect(TaskModeManager.rows(pids: [1], windows: [1: [first, second]], unread: []) == [
            Row(id: .window(7), title: "甲", state: .visible), Row(id: .window(8), title: "乙", state: .hidden)
        ])
        #expect(TaskModeManager.rows(pids: [1], windows: [:], unread: []) == [Row(id: .app(1), title: "", state: .hidden)])
        #expect(TaskModeManager.rows(pids: [1], windows: [:], unread: [1]) == [Row(id: .app(1), title: "", state: .loading)])
        #expect(TaskModeManager.rows(pids: [], windows: [:], unread: []).isEmpty)
    }
}
