import CoreGraphics

/// 任務管理的版面：左邊側欄，右邊是放大的工作區，中間的縫是拖曳把手。座標同 Accessibility（左上角原點、y 向下）。
/// `preferred` 是使用者拖出來的側欄寬度，沒拖過是 nil；比 `collapseThreshold` 窄就是收成一條。
enum TaskModeLayout {
    /// 大螢幕上七個 AI 視窗加兩個其他視窗時，縮圖約 180pt 寬，看得出內容；再窄縮圖就小到要瞇著看。
    static let defaultSidebarWidth: CGFloat = 420
    /// 沒拖過時，側欄最多佔螢幕可用寬度的這個比例，小螢幕上工作區才不會被擠掉太多。
    static let defaultSidebarRatio: CGFloat = 0.2
    /// 再窄，縮圖旁邊就放不下名稱與額度。
    static let minSidebarWidth: CGFloat = 224
    static let maxSidebarWidth: CGFloat = 640
    /// 收成一條時的寬度，只放圖示、簡稱、狀態與額度線。
    static let collapsedSidebarWidth: CGFloat = 64
    /// 拖到比這窄就收成一條；在這與 `minSidebarWidth` 之間停在最窄，手稍微過頭不會馬上收起來。
    static let collapseThreshold: CGFloat = 180
    /// 收起來之後往右拖超過這麼多就展開。
    static let expandDistance: CGFloat = 24
    static let maxSidebarRatio: CGFloat = 0.4
    static let margin: CGFloat = 8
    /// 掃描與 Accessibility 讀回來的座標可能差到小數點，有的 App 會自己取整，判斷「同一個位置」時容許的誤差。
    static let tolerance: CGFloat = 2

    static func sidebarWidth(in visible: CGRect, preferred: CGFloat? = nil) -> CGFloat {
        guard let preferred else {
            return max(min(defaultSidebarWidth, (visible.width * defaultSidebarRatio).rounded()), minSidebarWidth)
        }
        guard preferred >= collapseThreshold else { return collapsedSidebarWidth }
        let limit = max(minSidebarWidth, min(maxSidebarWidth, visible.width * maxSidebarRatio))
        return min(max(preferred, minSidebarWidth), limit).rounded()
    }

    static func isCollapsed(_ width: CGFloat) -> Bool {
        width < collapseThreshold
    }

    /// 拖到 `dragged` 這個寬度時側欄該多寬。從收起來的狀態拉開時回到原本的寬度 `expanded`，再拉更開才跟著滑鼠走。
    static func preferredWidth(dragged: CGFloat, startedCollapsed: Bool, expanded: CGFloat) -> CGFloat {
        guard startedCollapsed else { return dragged }
        return dragged < collapsedSidebarWidth + expandDistance ? collapsedSidebarWidth : max(dragged, expanded)
    }

    static func sidebarFrame(in visible: CGRect, preferred: CGFloat? = nil) -> CGRect {
        CGRect(
            x: visible.minX + margin,
            y: visible.minY + margin,
            width: sidebarWidth(in: visible, preferred: preferred),
            height: visible.height - margin * 2
        )
    }

    static func mainFrame(in visible: CGRect, preferred: CGFloat? = nil) -> CGRect {
        let left = visible.minX + margin + sidebarWidth(in: visible, preferred: preferred) + margin
        return CGRect(
            x: left,
            y: visible.minY + margin,
            width: visible.maxX - margin - left,
            height: visible.height - margin * 2
        )
    }

    /// 使用者拖了工作區視窗的左邊緣（其他三邊沒動）時，側欄該變成多寬；拖的是別的地方是 nil。
    static func sidebarWidth(following window: CGRect, workspace: CGRect, in visible: CGRect) -> CGFloat? {
        guard abs(window.maxX - workspace.maxX) <= tolerance,
              abs(window.minY - workspace.minY) <= tolerance,
              abs(window.maxY - workspace.maxY) <= tolerance,
              abs(window.minX - workspace.minX) > tolerance else { return nil }
        return window.minX - margin * 2 - visible.minX
    }

    static func isSame(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance && abs(lhs.height - rhs.height) <= tolerance
    }
}

/// 螢幕互換牽涉到任務管理所在的螢幕時，任務管理跟著換過去。
extension TaskModeLayout {
    /// 還在工作區裡的視窗直接落在新螢幕的工作區，不照比例換算：兩個螢幕的側欄寬度不一定等比，照比例換會留縫或壓到側欄。
    /// 使用者拿到別處的視窗不在這裡，照一般互換的比例換算。
    static func workspaceTargets(_ frames: [CGWindowID: CGRect], from old: CGRect, to new: CGRect, preferred: CGFloat? = nil) -> [CGWindowID: CGRect] {
        let source = mainFrame(in: old, preferred: preferred)
        let target = mainFrame(in: new, preferred: preferred)
        return frames.filter { isSame($0.value, source) }.mapValues { _ in target }
    }

    /// 結束時要還原的位置也跟著互換，否則一關掉，視窗會回到互換前的那個螢幕。
    static func swappedFrames(_ frames: [CGWindowID: CGRect], screens: [CGRect], visible: [CGRect]) -> [CGWindowID: CGRect] {
        let ids = Array(frames.keys)
        let moves = DisplaySwapGeometry.plan(windows: ids.compactMap { frames[$0] }, screens: screens, visible: visible, first: 0, second: 1)
        var result = frames
        for (index, frame) in moves {
            result[ids[index]] = frame
        }
        return result
    }
}
