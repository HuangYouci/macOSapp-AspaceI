import AppKit
@preconcurrency import ApplicationServices

/// 任務管理接手的一個視窗。`id` 是視窗清單與 ScreenCaptureKit 共用的編號。
struct TaskWindow: Identifiable, Hashable, Sendable {
    let id: CGWindowID
    let pid: pid_t
    var title: String
    var frame: CGRect
    /// 視窗還開著，但被隱藏、最小化或在別的桌面空間，目前看不到。側欄照樣列，點了再叫回來。
    var isParked = false
    /// 全螢幕的視窗照樣列在側欄，但不調它的大小。
    var isFullScreen = false
}

/// 一輪掃描的結果。Accessibility 物件建立後不再修改，跨執行緒傳遞是安全的。
struct TaskWindowScan: @unchecked Sendable {
    /// 由前到後排列，第一個就是目前最上層的視窗。
    var windows: [TaskWindow] = []
    var elements: [CGWindowID: AXUIElement] = [:]
    /// 視窗伺服器列出的、屬於這些程序的一般視窗（疊放順序與外框）。App 忙的時候 Accessibility 會逾時，
    /// 這份清單不經過 App，仍然是準的。
    var listed: [CGWindowID: (order: Int, frame: CGRect)] = [:]
    /// 看得到夠大的視窗、但 App 沒回應而讀不到內容的程序。
    var unreadPIDs: Set<pid_t> = []

    /// 上一輪有、這一輪 Accessibility 沒讀到，但視窗伺服器還列著的視窗沿用上一輪的（外框用視窗伺服器的）。
    /// App 在忙（例如正在大量輸出）時 Accessibility 會逾時；直接當成視窗不見了，它會從側欄掉出去、
    /// 縮圖串流被關掉，下一輪讀到時又被當成新視窗搬回工作區，還會把「結束時要還原的位置」記成工作區。
    /// 視窗伺服器沒列、但還開著的（`parked`：隱藏、最小化、全螢幕、在別的桌面空間）也留著並標成看不到，排在最後；
    /// 不然使用者按一下 ⌘H 或切個桌面，那格就從側欄消失、找不回來。真的關掉的才拿掉。
    func carryingOver(_ previous: [TaskWindow], elements previousElements: [CGWindowID: AXUIElement], parked: Set<CGWindowID> = []) -> TaskWindowScan {
        var merged = self
        var orders = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, listed[$0.id]?.order ?? Int.max) })
        for window in previous where merged.elements[window.id] == nil {
            guard let element = previousElements[window.id] else { continue }
            var kept = window
            if let entry = listed[window.id] {
                kept.frame = entry.frame
                kept.isParked = false
                orders[window.id] = entry.order
            } else if parked.contains(window.id) {
                kept.isParked = true
                orders[window.id] = Int.max
            } else {
                continue
            }
            merged.windows.append(kept)
            merged.elements[window.id] = element
        }
        // 標題也是向 App 要的，忙的時候會讀成空的，沿用上一輪的。
        let titles = Dictionary(previous.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        for index in merged.windows.indices where merged.windows[index].title.isEmpty {
            merged.windows[index].title = titles[merged.windows[index].id] ?? ""
        }
        merged.unreadPIDs.subtract(merged.windows.map(\.pid))
        merged.windows.sort { (orders[$0.id] ?? Int.max) < (orders[$1.id] ?? Int.max) }
        return merged
    }
}

/// 讀與搬 AI 工具的視窗。需要輔助使用權限。
final class TaskWindowService: Sendable {
    static let shared = TaskWindowService()

    private static let messagingTimeout: Float = 0.3
    /// 手上還沒有它任何視窗的 App 多等一會兒：讀不到就沒有東西可以沿用，那格會空著。
    private static let firstReadTimeout: Float = 1
    /// 搬動與拉到最前面是使用者要的動作，在背景做，可以多等忙碌的 App 一會兒。
    private static let actionTimeout: Float = 1.5
    /// 比這小的多半是浮動面板或彈出視窗，不接手。
    private static let minimumSize = CGSize(width: 300, height: 200)
    /// 其他 App 的視窗只是列出來方便切換，計算機那種小視窗也算。
    private static let otherMinimumSize = CGSize(width: 150, height: 100)

    private static func minimumSize(isOther: Bool) -> CGSize {
        isOther ? otherMinimumSize : minimumSize
    }

    /// 這些程序的一般視窗，各 App 同時讀。隱藏、最小化的也列（標成看不到），開始前就收起來的才不會漏掉；
    /// 在別的桌面空間的 Accessibility 不給，要切過去之後才讀得到。`known` 是手上已經有視窗的程序，
    /// `others` 是 `pids` 裡不是 AI 工具的那些。
    func scan(pids: Set<pid_t>, known: Set<pid_t> = [], others: Set<pid_t> = []) -> TaskWindowScan {
        guard !pids.isEmpty,
              let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return TaskWindowScan()
        }
        var scan = TaskWindowScan()
        var listed: [pid_t: [(number: CGWindowID, frame: CGRect)]] = [:]
        for (order, entry) in info.enumerated() {
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  let number = entry[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { continue }
            listed[pid, default: []].append((number, bounds))
            let minimum = Self.minimumSize(isOther: others.contains(pid))
            if bounds.width >= minimum.width, bounds.height >= minimum.height {
                scan.unreadPIDs.insert(pid)
            }
            scan.listed[number] = (order, bounds)
        }

        let apps = Array(pids)
        let onScreen = listed
        let found = LockedCollector<(window: TaskWindow, element: AXUIElement)>()
        DispatchQueue.concurrentPerform(iterations: apps.count) { index in
            let pid = apps[index]
            let timeout = known.contains(pid) ? Self.messagingTimeout : Self.firstReadTimeout
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, timeout)
            guard let elements = AXWindow.attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return }
            let minimum = Self.minimumSize(isOther: others.contains(pid))
            var local: [(window: TaskWindow, element: AXUIElement)] = []
            for element in elements {
                // 不依賴視窗物件沿用 App 的逾時，各自設；沒設時是系統預設的好幾秒，一個忙碌的 App 就拖住整輪掃描。
                AXUIElementSetMessagingTimeout(element, timeout)
                guard (AXWindow.attribute(element, kAXSubroleAttribute) as? String) == kAXStandardWindowSubrole,
                      let frame = AXWindow.frame(of: element),
                      frame.width >= minimum.width, frame.height >= minimum.height else { continue }
                let entries = onScreen[pid] ?? []
                guard let number = AXWindow.windowID(of: element) ?? entries.first(where: { entry in
                    Self.matches(entry.frame, frame) && !local.contains { $0.window.id == entry.number }
                })?.number else { continue }
                local.append((
                    TaskWindow(
                        id: number,
                        pid: pid,
                        title: AXWindow.title(of: element),
                        frame: frame,
                        isParked: !entries.contains { $0.number == number },
                        isFullScreen: (AXWindow.attribute(element, "AXFullScreen") as? Bool) == true
                    ),
                    element
                ))
            }
            found.append(contentsOf: local)
        }

        let listedOrders = scan.listed
        for item in found.items.sorted(by: {
            (listedOrders[$0.window.id]?.order ?? .max, $0.window.id) < (listedOrders[$1.window.id]?.order ?? .max, $1.window.id)
        }) where scan.elements[item.window.id] == nil {
            scan.windows.append(item.window)
            scan.elements[item.window.id] = item.element
        }
        scan.unreadPIDs.subtract(scan.windows.map(\.pid))
        return scan
    }

    /// 在這個螢幕上有視窗的其他 App（被蓋住的也算）。`excluded` 是已經當成 AI 工具在管的程序。
    /// AI 工具剛開、`ps` 還沒判定到的那幾秒不能先當成其他 App 列出來，所以連它們的 bundle id 一起排除。
    func otherPIDs(on screen: CGRect, excluding excluded: Set<pid_t>) -> Set<pid_t> {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let pids = info.compactMap { entry -> pid_t? in
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t, !excluded.contains(pid), pid != getpid(),
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width >= Self.otherMinimumSize.width, bounds.height >= Self.otherMinimumSize.height,
                  bounds.intersects(screen) else { return nil }
            return pid
        }
        let managed = Set(PlatformKind.allCases.flatMap(ExecutableLocatorService.bundleIdentifiers))
        return Set(pids).filter { pid in
            guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { return false }
            return app.bundleIdentifier.map { !managed.contains($0) } ?? true
        }
    }

    /// 已經結束的程序不用再問，也不必等 `ps` 重新判定。
    static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// 各視窗同時搬，回傳搬不動的視窗。
    func place(_ moves: [(element: AXUIElement, from: CGRect, to: CGRect, id: CGWindowID)]) -> Set<CGWindowID> {
        let box = MoveBox(moves: moves)
        let failed = LockedCollector<CGWindowID>()
        DispatchQueue.concurrentPerform(iterations: box.moves.count) { index in
            let move = box.moves[index]
            AXUIElementSetMessagingTimeout(move.element, Self.actionTimeout)
            if !AXWindow.move(move.element, from: move.from, to: move.to) {
                failed.append(move.id)
            }
        }
        return Set(failed.items)
    }

    /// 叫回來、放進工作區、拉到最前面。`target` 是 nil 時不動位置大小。
    func raise(_ element: AXUIElement, pid: pid_t, to target: CGRect?) {
        AXUIElementSetMessagingTimeout(element, Self.actionTimeout)
        AXWindow.unminimize(element)
        if let target, let current = AXWindow.frame(of: element), !Self.matches(current, target) {
            _ = AXWindow.move(element, from: current, to: target)
        }
        AXWindow.raise(element)
        AXWindow.bringToFront(pid: pid, timeout: Self.actionTimeout)
    }

    /// 沒有視窗的 App 要叫它自己把視窗打開，等同使用者點它的 Dock 圖示。
    /// 不能用 `NSWorkspace.openApplication`：實例複本的 bundle id 都一樣，系統會送給第一個找到的（2026-12-28 實測），不一定是要的那個。
    func reopen(bundlePath: String) -> Bool {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return false }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, Self.actionTimeout)
        let lists = AXWindow.attribute(app, kAXChildrenAttribute) as? [AXUIElement] ?? []
        for item in lists.flatMap({ AXWindow.attribute($0, kAXChildrenAttribute) as? [AXUIElement] ?? [] }) {
            guard (AXWindow.attribute(item, kAXURLAttribute) as? URL)?.path == bundlePath else { continue }
            return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
        }
        return false
    }

    /// 上一輪有、這一輪看不到的視窗裡，程序還在而且視窗物件還有效的（只是被藏起來）。
    /// App 忙到逾時也算還開著：只有系統明確說物件無效時才當成關掉了。
    func parked(_ candidates: [(id: CGWindowID, pid: pid_t, element: AXUIElement)], pids: Set<pid_t>) -> Set<CGWindowID> {
        var result: Set<CGWindowID> = []
        for candidate in candidates where pids.contains(candidate.pid) {
            AXUIElementSetMessagingTimeout(candidate.element, Self.messagingTimeout)
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(candidate.element, kAXRoleAttribute as CFString, &value)
            if error != .invalidUIElement {
                result.insert(candidate.id)
            }
        }
        return result
    }

    private static func matches(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        TaskModeLayout.isSame(lhs, rhs)
    }
}

/// Accessibility 物件沒有標 Sendable，包一層交給並行搬動。
private struct MoveBox: @unchecked Sendable {
    let moves: [(element: AXUIElement, from: CGRect, to: CGRect, id: CGWindowID)]
}
