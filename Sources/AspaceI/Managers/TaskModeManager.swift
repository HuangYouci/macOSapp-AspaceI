import AppKit
import Observation
import os

/// 任務管理：在選定的螢幕上，左邊側欄列出所有正在跑的 AI 工具（即時縮圖、額度、正在做的事）與這個螢幕的其他視窗，
/// 右邊工作區放選中的那個。其他視窗只負責切過去，不動它的位置大小。所有接手的視窗都調成工作區大小疊在一起，切換只是把那個拉到最前面；
/// 拖中間的縫調側欄寬度，視窗跟著填滿剩下的空間。結束時把視窗放回開始前的位置。
@MainActor
@Observable
final class TaskModeManager {
    private static let displayKey = "taskModeDisplay"
    /// 展開時的寬度，收起來時也留著，展開才回得去。
    private static let sidebarWidthKey = "taskModeSidebarWidth"
    private static let sidebarCollapsedKey = "taskModeSidebarCollapsed"
    /// 已拿掉的快捷鍵（2026-10-29），舊版存的值在啟動時清掉。
    private static let legacyShortcutKey = "taskModeShortcut"
    /// 新開的視窗、切換、關掉的視窗最慢這麼久會反映到側欄。
    private static let refreshInterval: Duration = .milliseconds(1500)
    /// 縮圖截多大一次跳一級：對話多一行少一行時縮圖會差幾點，跟著改的話所有串流都要重開。
    private static let thumbnailStep: CGFloat = 60
    /// 讀對話狀態比掃視窗久，隔一輪讀一次。
    private static let conversationInterval = 2
    /// 這麼久沒碰滑鼠鍵盤就當成人不在，這段期間做完的不算看過。
    private static let awayAfter: TimeInterval = 120
    private static let hotKeyGroup = "taskMode"
    /// 數字鍵 1 到 9 的實體鍵編號，不是照順序排的。
    private static let digitKeys: [(id: UUID, keyCode: UInt32)] = [18, 19, 20, 21, 23, 22, 26, 28, 25].map { (UUID(), $0) }
    /// 螢幕睡眠、喚醒、重新接線時會短暫消失再回來，等這麼久還沒回來才當成拔掉。
    private static let displayGrace: Duration = .seconds(10)
    /// 螢幕變動後，系統自己挪視窗的這段時間。
    private static let displaySettling: Duration = .seconds(10)
    /// 滑鼠按下到放開移動超過這麼多點才算拖曳。
    private static let dragThreshold: CGFloat = 4
    /// 點側欄後，系統的視窗疊放順序要一會兒才跟上；這段期間以點的為準，不讓重掃把選取搶回舊視窗。
    private static let selectionHold: Duration = .milliseconds(1500)
    private static let logger = Logger(subsystem: "com.huangyouci.AspaceI", category: "TaskMode")

    private(set) var isActive = false
    private(set) var isChanging = false
    private(set) var display: DisplayReference?
    private(set) var displays: [ConnectedDisplay] = []
    private(set) var isTrusted = false
    private(set) var canCaptureScreen = false
    private(set) var windows: [TaskWindow] = []
    /// 同一個螢幕上其他 App 的視窗。
    private(set) var otherWindows: [TaskWindow] = []
    private(set) var sidebarItems: [TaskSidebarView.Item] = []
    private(set) var selectedID: CGWindowID?
    /// 側欄目前的大小與工作區的高寬比，版面依它們決定縮圖多大。
    private(set) var sidebarSize = CGSize(width: TaskModeLayout.defaultSidebarWidth, height: 0)
    private(set) var workspaceAspect: CGFloat = 0.6
    /// 每個視窗一個盒子，新畫面只寫進盒子：只有那張縮圖重畫，不會每秒好幾次把整個側欄重畫。
    private(set) var thumbnails: [CGWindowID: Thumbnail] = [:]
    var errorMessage: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let displayService = DisplaySwapService.shared
    @ObservationIgnored private let windowService = TaskWindowService.shared
    @ObservationIgnored private let snapshotService = WindowSnapshotService.shared
    @ObservationIgnored private let panel = TaskSidebarPanel()
    @ObservationIgnored private var capturer: WindowThumbnailCapturer?
    @ObservationIgnored private var instances: InstanceManager?
    @ObservationIgnored private var accounts: AccountManager?
    @ObservationIgnored private var activeDisplay: ConnectedDisplay?
    @ObservationIgnored private var elements: [CGWindowID: AXUIElement] = [:]
    @ObservationIgnored private var originalFrames: [CGWindowID: CGRect] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    @ObservationIgnored private var pendingSelection: (id: CGWindowID, until: ContinuousClock.Instant)?
    @ObservationIgnored private var fit = TaskWorkspaceFit()
    /// 使用者拖出來的寬度，沒拖過是 nil。
    @ObservationIgnored private var preferredWidth: CGFloat?
    /// 展開時的寬度，沒調過是 nil。
    @ObservationIgnored private var expandedWidth: CGFloat?
    @ObservationIgnored private var isResizing = false
    @ObservationIgnored private var resizeStartedCollapsed = false
    @ObservationIgnored private var conversationRecords: [UUID: [TaskConversationRecord]] = [:]
    /// 使用者在任務管理裡看著的對話，最後一次看是什麼時候。
    @ObservationIgnored private var viewedConversations: [String: Date] = [:]
    @ObservationIgnored private var hotKeyCount = 0
    @ObservationIgnored private var unavailableHotKeys: Set<UUID> = []
    /// 拖曳中最新的工作區大小；視窗跟不上時中間的略過，只追最新的。
    @ObservationIgnored private var liveTarget: CGRect?
    @ObservationIgnored private var liveTask: Task<Void, Never>?
    @ObservationIgnored private var mouseMonitor: Any?
    @ObservationIgnored private var mouseDownLocation: CGPoint?
    @ObservationIgnored private var userDragged = false
    @ObservationIgnored private var displayLossTask: Task<Void, Never>?
    @ObservationIgnored private var settlingUntil: ContinuousClock.Instant?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        display = Self.decode(DisplayReference.self, from: defaults.data(forKey: Self.displayKey))
        expandedWidth = (defaults.object(forKey: Self.sidebarWidthKey) as? Double).map { max(CGFloat($0), TaskModeLayout.minSidebarWidth) }
        preferredWidth = defaults.bool(forKey: Self.sidebarCollapsedKey) ? TaskModeLayout.collapsedSidebarWidth : expandedWidth
        defaults.removeObject(forKey: Self.legacyShortcutKey)
        capturer = WindowThumbnailCapturer { [weak self] id, image in
            guard let self, isActive else { return }
            if let box = thumbnails[id] {
                box.image = image
            } else {
                thumbnails[id] = Thumbnail(image: image)
            }
        }
    }

    func start(instances: InstanceManager, accounts: AccountManager) {
        guard screenObserver == nil else { return }
        self.instances = instances
        self.accounts = accounts
        refreshDisplays()
        refreshPermissions()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
    }

    func refreshDisplays() {
        displays = displayService.connectedDisplays()
    }

    func refreshPermissions() {
        isTrusted = displayService.isTrusted(prompt: false)
        canCaptureScreen = snapshotService.hasPermission()
    }

    func requestTrust() {
        isTrusted = displayService.isTrusted(prompt: true)
    }

    func requestScreenCapture() {
        canCaptureScreen = snapshotService.requestPermission()
    }

    /// 沒選過或選的螢幕沒接上時用主螢幕。
    var resolvedDisplay: ConnectedDisplay? {
        if let display, let found = displays.first(where: { $0.uuid == display.uuid }) {
            return found
        }
        return displays.first
    }

    func setDisplay(_ reference: DisplayReference) {
        display = reference
        save(reference, forKey: Self.displayKey)
    }

    // MARK: 開關

    func activate() async {
        guard !isActive, !isChanging else { return }
        isChanging = true
        defer { isChanging = false }
        refreshDisplays()
        refreshPermissions()
        guard isTrusted else {
            requestTrust()
            fail("需要輔助使用權限")
            return
        }
        guard let target = resolvedDisplay else {
            fail("沒有可用的螢幕")
            return
        }
        // 縮圖要螢幕錄製權限，沒有也能用，只是側欄只有圖示。不在這裡要權限：
        // 每次開啟都跳出系統設定會打斷使用者，而且開啟流程會卡到系統設定關掉。
        activeDisplay = target
        isActive = true
        errorMessage = nil
        fit = TaskWorkspaceFit()
        measure(target)
        await instances?.refreshRunning()
        await refreshConversations()
        panel.show(
            frame: sidebarFrame(in: target),
            content: TaskSidebarHost(manager: self),
            resize: TaskSidebarPanel.Resize(
                onDrag: { [weak self] in self?.resizeSidebar(to: $0) },
                onEnd: { [weak self] in self?.endResizingSidebar() },
                onReset: { [weak self] in self?.resetSidebarWidth() }
            )
        )
        await refresh()
        if let front = windows.first?.id {
            select(front)
        }
        observeWorkspace()
        observeDrags()
        startRefreshLoop()
    }

    func deactivate() async {
        guard isActive, !isChanging else { return }
        isChanging = true
        defer { isChanging = false }
        isActive = false
        refreshTask?.cancel()
        refreshTask = nil
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers = []
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
        }
        mouseMonitor = nil
        displayLossTask?.cancel()
        displayLossTask = nil
        liveTarget = nil
        isResizing = false
        panel.hide()
        setHotKeys(count: 0)
        await liveTask?.value
        // 正在搬視窗的那一輪要先做完，否則它會把剛還原的視窗又搬回工作區。
        while isRefreshing {
            try? await Task.sleep(for: .milliseconds(20))
        }
        await capturer?.stopAll()

        let moves = windows.compactMap { window -> (element: AXUIElement, from: CGRect, to: CGRect, id: CGWindowID)? in
            guard let element = elements[window.id], let original = originalFrames[window.id] else { return nil }
            return (element, window.frame, original, window.id)
        }
        let service = windowService
        let box = TaskMoves(moves: moves)
        _ = await Task.detached { service.place(box.moves) }.value

        windows = []
        otherWindows = []
        conversationRecords = [:]
        sidebarItems = []
        thumbnails = [:]
        elements = [:]
        originalFrames = [:]
        selectedID = nil
        activeDisplay = nil
    }

    /// 點卡片或按 ⌃ 數字。
    func open(_ id: TaskSidebarView.Item.ID) {
        switch id {
        case .window(let window): select(window)
        case .app(let pid): reopen(pid: pid)
        }
    }

    /// 切到那個視窗，再請 App 開到這個對話。App 沒有提供連結的（Antigravity）只切視窗。
    /// 複本的 bundle id 都一樣，要指定 App 的路徑才會送到對的那個（2026-12-28 用兩個假 App 實測）。
    func open(_ id: TaskSidebarView.Item.ID, conversation: TaskConversation) {
        open(id)
        let pid: pid_t? = switch id {
        case .window(let window): windows.first { $0.id == window }?.pid
        case .app(let pid): pid
        }
        guard !conversation.isOpen, let link = conversation.link,
              let bundle = pid.flatMap(NSRunningApplication.init(processIdentifier:))?.bundleURL else { return }
        Task {
            do {
                _ = try await NSWorkspace.shared.open([link], withApplicationAt: bundle, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                Self.logger.error("開不到指定的對話，只切到視窗：\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// 把視窗拉到最前面並把它的 App 叫到前景，鍵盤輸入才會進去。
    /// 選取框先換過去；拉視窗走 Accessibility，App 回應慢時會等，放到背景做，側欄才不會凍住。
    func select(_ id: CGWindowID) {
        guard let display = activeDisplay, let element = elements[id] else { return }
        let managed = windows.first { $0.id == id }
        guard let window = managed ?? otherWindows.first(where: { $0.id == id }) else { return }
        selectedID = id
        if managed != nil {
            fit.recall(id)
        }
        // 拖到別的螢幕的也一起叫回工作區；其他 App 的視窗只拉到最前面，位置大小不動。
        let target = managed == nil || window.isFullScreen ? nil : workspace(in: display)
        pendingSelection = (id, .now + Self.selectionHold)
        let box = RaiseTarget(element: element)
        let pid = window.pid
        let service = windowService
        Task.detached {
            await MainActor.run {
                // 被 ⌘H 隱藏的 App 要先取消隱藏，視窗才拉得出來。
                let app = NSRunningApplication(processIdentifier: pid)
                if app?.isHidden == true {
                    _ = app?.unhide()
                }
            }
            service.raise(box.element, pid: pid, to: target)
            await MainActor.run {
                _ = NSRunningApplication(processIdentifier: pid)?.activate()
            }
        }
    }

    /// 沒有視窗的 App（使用者按了關閉鈕，App 還在跑）請它把視窗打開；剛打開的視窗下一輪會放進工作區。
    func reopen(pid: pid_t) {
        guard let path = NSRunningApplication(processIdentifier: pid)?.bundleURL?.path else { return }
        let service = windowService
        Task {
            let opened = await Task.detached { service.reopen(bundlePath: path) }.value
            if !opened {
                Self.logger.notice("Dock 上找不到要重新打開的 App，改為叫到前景")
                _ = NSRunningApplication(processIdentifier: pid)?.activate()
            }
            await refresh()
        }
    }

    // MARK: 版面

    private func sidebarFrame(in display: ConnectedDisplay) -> CGRect {
        TaskModeLayout.sidebarFrame(in: display.visibleFrame, preferred: preferredWidth)
    }

    private func workspace(in display: ConnectedDisplay) -> CGRect {
        TaskModeLayout.mainFrame(in: display.visibleFrame, preferred: preferredWidth)
    }

    /// 拖曳中：側欄馬上跟著，工作區最上面那個視窗也跟著縮放；疊在後面的放開才一起調，不然每個 App 都在重排畫面。
    private func resizeSidebar(to width: CGFloat) {
        if !isResizing {
            isResizing = true
            resizeStartedCollapsed = isCollapsed
        }
        applySidebarWidth(TaskModeLayout.preferredWidth(dragged: width, startedCollapsed: resizeStartedCollapsed, expanded: expandedSidebarWidth))
        guard let display = activeDisplay else { return }
        liveTarget = workspace(in: display)
        guard liveTask == nil else { return }
        liveTask = Task { [weak self] in
            while let self, let target = liveTarget {
                liveTarget = nil
                await fitFrontWindow(to: target)
            }
            self?.liveTask = nil
        }
    }

    private func endResizingSidebar() {
        isResizing = false
        saveSidebarWidth()
        Task {
            await liveTask?.value
            await refresh()
        }
    }

    /// 連點兩下把手：展開時回到預設寬度，收起來時展開。
    private func resetSidebarWidth() {
        isResizing = false
        guard !isCollapsed else {
            toggleCollapsed()
            return
        }
        applySidebarWidth(nil)
        saveSidebarWidth()
        Task { await refresh() }
    }

    func toggleCollapsed() {
        applySidebarWidth(isCollapsed ? expandedWidth : TaskModeLayout.collapsedSidebarWidth)
        saveSidebarWidth()
        Task { await refresh() }
    }

    private var isCollapsed: Bool {
        TaskModeLayout.isCollapsed(sidebarSize.width)
    }

    private var expandedSidebarWidth: CGFloat {
        guard let activeDisplay else { return TaskModeLayout.defaultSidebarWidth }
        return TaskModeLayout.sidebarWidth(in: activeDisplay.visibleFrame, preferred: expandedWidth)
    }

    private func saveSidebarWidth() {
        defaults.set(isCollapsed, forKey: Self.sidebarCollapsedKey)
        guard !isCollapsed else { return }
        expandedWidth = preferredWidth
        if let preferredWidth {
            defaults.set(Double(preferredWidth), forKey: Self.sidebarWidthKey)
        } else {
            defaults.removeObject(forKey: Self.sidebarWidthKey)
        }
    }

    private func measure(_ display: ConnectedDisplay) {
        sidebarSize = sidebarFrame(in: display).size
        let area = workspace(in: display)
        workspaceAspect = area.height / max(area.width, 1)
    }

    /// 只改版面，不存檔。
    private func applySidebarWidth(_ preferred: CGFloat?) {
        guard let display = activeDisplay else { return }
        let width = TaskModeLayout.sidebarWidth(in: display.visibleFrame, preferred: preferred)
        preferredWidth = preferred.map { _ in width }
        guard width != sidebarSize.width else { return }
        measure(display)
        panel.move(to: sidebarFrame(in: display))
        fit.targetChanged()
    }

    private func fitFrontWindow(to target: CGRect) async {
        guard isActive, let id = windows.first(where: { !$0.isParked })?.id, let element = elements[id],
              let index = windows.firstIndex(where: { $0.id == id }),
              !windows[index].isParked, !windows[index].isFullScreen, isOnActiveDisplay(windows[index].frame) else { return }
        let box = TaskMoves(moves: [(element, windows[index].frame, target, id)])
        let service = windowService
        let failed = await Task.detached { service.place(box.moves) }.value
        if failed.isEmpty, let index = windows.firstIndex(where: { $0.id == id }) {
            windows[index].frame = target
        }
    }

    private func isOnActiveDisplay(_ frame: CGRect) -> Bool {
        guard let activeDisplay, let index = DisplaySwapGeometry.index(of: frame, in: displays.map(\.frame)) else { return true }
        return displays[index].uuid == activeDisplay.uuid
    }

    /// 使用者在工作區拖完視窗就馬上收回來，不等下一輪定時重掃。只聽得到別的 App 的滑鼠事件，不需要另外的權限。
    private func observeDrags() {
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            let isDown = event.type == .leftMouseDown
            MainActor.assumeIsolated {
                self?.mouseChanged(isDown: isDown, at: NSEvent.mouseLocation)
            }
        }
    }

    private func mouseChanged(isDown: Bool, at location: CGPoint) {
        if isDown {
            mouseDownLocation = location
            return
        }
        guard let start = mouseDownLocation else { return }
        mouseDownLocation = nil
        guard hypot(location.x - start.x, location.y - start.y) > Self.dragThreshold else { return }
        userDragged = true
        Task { await refresh() }
    }

    // MARK: 更新

    private func startRefreshLoop() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            var round = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.refreshInterval)
                guard !Task.isCancelled else { return }
                round += 1
                if round.isMultiple(of: Self.conversationInterval) {
                    await self?.refreshConversations()
                }
                await self?.refresh()
            }
        }
    }

    private func refreshConversations() async {
        guard let instances else { return }
        let sources = instances.groups.flatMap(\.all).compactMap { instance -> TaskConversationSource? in
            guard let pid = instances.runningProcessIDs[instance.id]?.first,
                  let directory = instances.conversationDirectory(for: instance) else { return nil }
            return TaskConversationSource(
                instanceID: instance.id,
                platform: instance.platform,
                directory: directory,
                launchedAt: NSRunningApplication(processIdentifier: pid)?.launchDate
            )
        }
        let records = await TaskConversationService.shared.read(sources)
        guard isActive else { return }
        conversationRecords = records
    }

    /// 使用者正看著的對話做完時算看過：Claude 只在切過去的那一刻記一次，一直開著看的話它不會再記。
    private func markViewed(_ selection: CGWindowID?) {
        guard let selection, let window = windows.first(where: { $0.id == selection }),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid,
              let any = CGEventType(rawValue: ~0),
              CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any) < Self.awayAfter,
              let open = sidebarItems.first(where: { $0.id == .window(selection) })?.conversations.first(where: \.isOpen) else { return }
        viewedConversations[open.id] = .now
    }

    /// 有幾張卡片就占用幾個數字，不多占。
    private func setHotKeys(count: Int) {
        let count = min(count, Self.digitKeys.count)
        guard count != hotKeyCount else { return }
        hotKeyCount = count
        unavailableHotKeys = GlobalHotKeys.shared.set(Self.hotKeyGroup, Self.digitKeys.prefix(count).enumerated().map { index, key in
            let shortcut = KeyShortcut(keyCode: key.keyCode, modifiers: KeyShortcut.control, keyLabel: "\(index + 1)")
            return (key.id, shortcut, { [weak self] in
                guard let self, sidebarItems.indices.contains(index) else { return }
                open(sidebarItems[index].id)
            })
        })
    }

    /// App 開關後程序編號要重新判定（`ps`，在背景跑），切換 App 時馬上更新選中的那格。
    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    do {
                        // 剛啟動的 App 還沒開出視窗，稍等再判定。
                        try await Task.sleep(for: .seconds(1))
                    } catch {
                        return
                    }
                    await self?.instances?.refreshRunning()
                    await self?.refresh()
                }
            })
        }
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        })
    }

    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var refreshQueued = false

    /// 進行中再被要求（例如切換 App）就排到這輪之後再跑一次，不丟掉：
    /// 丟掉的話，有個 App 忙到這輪變慢時，選取框要等到下一次定時重掃才跟上。
    private func refresh() async {
        guard !isRefreshing else {
            refreshQueued = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        repeat {
            refreshQueued = false
            await refreshOnce()
        } while refreshQueued && isActive
    }

    private func refreshOnce() async {
        // 螢幕暫時不見時什麼都不動，等它回來再一次收好。
        guard isActive, displayLossTask == nil, let display = activeDisplay, let instances else { return }

        let pids = Set(instances.runningProcessIDs.values.flatMap { $0 }.filter(TaskWindowService.isAlive))
        let service = windowService
        let previous = windows
        let previousOthers = otherWindows
        let previousElements = TaskElements(elements: elements)
        let screen = display.frame
        let scan = await Task.detached {
            let others = service.otherPIDs(on: screen, excluding: pids)
            let fresh = service.scan(pids: pids.union(others), known: Set((previous + previousOthers).map(\.pid)), others: others)
            let candidates = previous.compactMap { window -> (id: CGWindowID, pid: pid_t, element: AXUIElement)? in
                guard fresh.elements[window.id] == nil, fresh.listed[window.id] == nil,
                      let element = previousElements.elements[window.id] else { return nil }
                return (window.id, window.pid, element)
            }
            let parked = service.parked(candidates, pids: pids)
            return fresh.carryingOver(previous + previousOthers, elements: previousElements.elements, parked: parked)
        }.value
        guard isActive, displayLossTask == nil else { return }

        let managed = scan.windows.filter { pids.contains($0.pid) }
        let others = scan.windows.filter { !pids.contains($0.pid) && !$0.isParked && isOnActiveDisplay($0.frame) }
        // 關掉又打開的視窗會離開清單再回來，還原位置以第一次看到的為準，不能換成工作區。
        for window in managed where originalFrames[window.id] == nil {
            originalFrames[window.id] = window.frame
        }
        elements = scan.elements
        // 內容沒變就不重設：觀察到的屬性一被寫入，整個側欄就會重畫。
        if windows != managed {
            windows = managed
        }
        if otherWindows != others {
            otherWindows = others
        }
        let current = Set((managed + others).map(\.id))
        if thumbnails.keys.contains(where: { !current.contains($0) }) {
            thumbnails = thumbnails.filter { current.contains($0.key) }
        }
        await fitWindows()
        guard isActive else { return }

        // 視窗清單由前到後排，第一個就是使用者現在看的那個，不論是點側欄還是自己點視窗切過去的。
        // 剛點過側欄時，疊放順序還沒跟上就維持點的那個；跟上了或過了時限才交還給清單。
        let front = scan.windows.first(where: { !$0.isParked && current.contains($0.id) })?.id ?? windows.first?.id
        let resolved = Self.resolveSelection(front: front, pending: pendingSelection, now: .now, current: current)
        if !resolved.keepsPending {
            pendingSelection = nil
        }
        let selection = resolved.selection
        if selectedID != selection {
            selectedID = selection
        }
        markViewed(selection)
        var items = makeItems(pids: pids, unread: scan.unreadPIDs) + makeOtherItems()
        setHotKeys(count: items.count)
        for index in items.indices.prefix(hotKeyCount) where !unavailableHotKeys.contains(Self.digitKeys[index].id) {
            items[index].shortcutNumber = index + 1
        }
        if sidebarItems != items {
            sidebarItems = items
        }
        if canCaptureScreen {
            // 看不到的視窗截不到新畫面，停掉串流、留著最後一張縮圖。
            // 收成一條時沒有縮圖，全部停掉。
            let visible = isCollapsed ? [] : windows.filter { !$0.isParked } + otherWindows
            let preview = isCollapsed ? 0 : TaskSidebarView.metrics(items: items, size: sidebarSize, aspect: workspaceAspect).previewWidth
            let width = max((preview / Self.thumbnailStep).rounded(.up), 1) * Self.thumbnailStep
            await capturer?.update(
                windows: Dictionary(visible.map { ($0.id, $0.frame.size) }, uniquingKeysWith: { first, _ in first }),
                pixelWidth: Int(width * display.scale)
            )
        }
    }

    /// 把不在位置上的視窗調回工作區。滑鼠還按著（使用者正在拖）或正在調側欄寬度時不動，免得跟他搶。
    private func fitWindows() async {
        guard let display = activeDisplay, !isResizing, NSEvent.pressedMouseButtons == 0 else { return }
        if userDragged {
            userDragged = false
            followDraggedEdge(in: display)
        }
        let target = workspace(in: display)
        let isSettling = settlingUntil.map { ContinuousClock.now < $0 } ?? false
        let strays = fit.windowsToFit(windows, target: target, marksSettled: !isSettling) { !isOnActiveDisplay($0) }
        let moves = strays.compactMap { window -> (element: AXUIElement, from: CGRect, to: CGRect, id: CGWindowID)? in
            elements[window.id].map { ($0, window.frame, target, window.id) }
        }
        guard !moves.isEmpty else { return }
        let box = TaskMoves(moves: moves)
        let service = windowService
        let failed = await Task.detached { service.place(box.moves) }.value
        if !failed.isEmpty {
            Self.logger.notice("\(failed.count) 個視窗搬不進工作區，下一輪再試")
        }
        fit.recordAttempt(moves.map(\.id).filter { !failed.contains($0) })
    }

    /// 拖工作區視窗的左邊緣等於拖中間的縫：側欄跟著變寬變窄，不把視窗彈回去。
    private func followDraggedEdge(in display: ConnectedDisplay) {
        guard let window = windows.first(where: { !$0.isParked }), fit.aligned.contains(window.id), !window.isFullScreen,
              let width = TaskModeLayout.sidebarWidth(following: window.frame, workspace: workspace(in: display), in: display.visibleFrame) else { return }
        applySidebarWidth(TaskModeLayout.preferredWidth(dragged: width, startedCollapsed: isCollapsed, expanded: expandedSidebarWidth))
        saveSidebarWidth()
    }

    // MARK: 螢幕互換

    /// 互換牽涉到任務管理所在的螢幕時，螢幕互換要一起處理的東西：側欄面板滑過去，工作區的視窗落在新螢幕的工作區。
    struct SwapFollow {
        let sidebar: PlannedWindowMove?
        let targets: [CGWindowID: CGRect]
    }

    /// 互換沒有牽涉到任務管理所在的螢幕、或任務管理沒開時是 nil。
    func swapFollow(_ first: ConnectedDisplay, _ second: ConnectedDisplay) -> SwapFollow? {
        guard isActive, !isChanging, let current = activeDisplay,
              let destination = Self.destination(of: current, first, second) else { return nil }
        let frames = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.frame) })
        let sidebar = panel.windowID.map {
            PlannedWindowMove(
                windowNumber: $0,
                order: -1,
                from: sidebarFrame(in: current),
                to: sidebarFrame(in: destination)
            )
        }
        return SwapFollow(
            sidebar: sidebar,
            targets: TaskModeLayout.workspaceTargets(frames, from: current.visibleFrame, to: destination.visibleFrame, preferred: preferredWidth)
        )
    }

    /// 視窗已經搬好之後呼叫：側欄移到新螢幕，之後新開的視窗也放進新螢幕的工作區。
    /// 只換這次開啟用的螢幕，設定裡選的螢幕不動，下次開啟仍在設定的那個。
    func didSwap(_ first: ConnectedDisplay, _ second: ConnectedDisplay) async {
        guard isActive, let current = activeDisplay,
              let destination = Self.destination(of: current, first, second) else { return }
        activeDisplay = destination
        relayout()
        fit.targetChanged()
        originalFrames = TaskModeLayout.swappedFrames(
            originalFrames,
            screens: [first.frame, second.frame],
            visible: [first.visibleFrame, second.visibleFrame]
        )
        await refresh()
    }

    private static func destination(of current: ConnectedDisplay, _ first: ConnectedDisplay, _ second: ConnectedDisplay) -> ConnectedDisplay? {
        switch current.uuid {
        case first.uuid: second
        case second.uuid: first
        default: nil
        }
    }

    /// 螢幕換了大小、位置，或 Dock 移動後，側欄與工作區照新的可用範圍重排。
    private func relayout() {
        guard let display = activeDisplay else { return }
        measure(display)
        panel.move(to: sidebarFrame(in: display))
    }

    /// 螢幕睡眠或重新接線時，系統會把視窗挪到剩下的螢幕，回來後不一定全部挪回去，所以要重新收一次。
    private func screensChanged() {
        refreshDisplays()
        guard isActive, let activeDisplay else { return }
        guard let current = displays.first(where: { $0.uuid == activeDisplay.uuid }) else {
            waitForDisplay()
            return
        }
        displayLossTask?.cancel()
        displayLossTask = nil
        settlingUntil = .now + Self.displaySettling
        self.activeDisplay = current
        relayout()
        fit.reset()
        panel.setHidden(false)
        Task { await refresh() }
    }

    private func waitForDisplay() {
        guard displayLossTask == nil else { return }
        panel.setHidden(true)
        displayLossTask = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.displayGrace)
            } catch {
                return
            }
            self?.displayLossTask = nil
            await self?.deactivate()
        }
    }

    /// 以正在跑的 App 為準，不以讀得到的視窗為準：視窗被關掉收起來、或 App 忙到讀不到時仍留一格，點了叫它打開。
    /// 側欄依平台與名稱固定排序：依疊放順序排的話，每切換一次整排就跳一次。
    private func makeItems(pids: Set<pid_t>, unread: Set<pid_t>) -> [TaskSidebarView.Item] {
        guard let instances, let accounts else { return [] }
        let windowsByPID = Dictionary(grouping: windows, by: \.pid)
        let order = InstanceManager.groupOrder
        return instances.groups.flatMap(\.all).flatMap { instance -> [(platform: PlatformKind, item: TaskSidebarView.Item)] in
            let running = (instances.runningProcessIDs[instance.id] ?? []).filter(pids.contains)
            guard !running.isEmpty else { return [] }
            let account = instances.currentAccount(for: instance, accounts: accounts)
            let name = account?.label ?? (instances.isDefault(instance) ? instance.platform.clientName : instance.name)
            let quota = Self.quota(account)
            return Self.rows(pids: running, windows: windowsByPID, unread: unread).enumerated().map { index, row in
                var item = TaskSidebarView.Item(id: row.id, kind: .ai(instance.platform), name: name, quota: quota, title: row.title, state: row.state)
                // 同一個實例開好幾個視窗時，對話只列在第一張卡片，不重複。
                if index == 0 {
                    let list = TaskConversation.list(conversationRecords[instance.id] ?? [], viewed: viewedConversations, windowTitle: row.title)
                    item.conversations = list.visible
                    item.hiddenConversationCount = list.hiddenCount
                }
                return (instance.platform, item)
            }
        }
        .sorted {
            let lhs = (order.firstIndex(of: $0.platform) ?? 0, $0.item.name, $0.item.id)
            let rhs = (order.firstIndex(of: $1.platform) ?? 0, $1.item.name, $1.item.id)
            return lhs < rhs
        }
        .map(\.item)
    }

    /// 同一個螢幕上的其他視窗，一樣用名稱固定排序。
    private func makeOtherItems() -> [TaskSidebarView.Item] {
        otherWindows.compactMap { window in
            guard let app = NSRunningApplication(processIdentifier: window.pid), let path = app.bundleURL?.path else { return nil }
            return TaskSidebarView.Item(
                id: .window(window.id),
                kind: .other(appPath: path),
                name: app.localizedName ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                quota: [],
                title: window.title
            )
        }
        .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    /// 每個視窗一格；整個實例一個視窗都沒有時留一格。
    static func rows(pids: [pid_t], windows: [pid_t: [TaskWindow]], unread: Set<pid_t>) -> [Row] {
        let found = pids.flatMap { windows[$0] ?? [] }
        guard found.isEmpty else {
            return found.map { Row(id: .window($0.id), title: $0.title, state: $0.isParked ? .hidden : .visible) }
        }
        guard let pid = pids.first(where: unread.contains) ?? pids.first else { return [] }
        return [Row(id: .app(pid), title: "", state: unread.contains(pid) ? .loading : .hidden)]
    }

    struct Row: Equatable {
        let id: TaskSidebarView.Item.ID
        let title: String
        let state: TaskSidebarView.Item.State
    }

    /// 剛點過側欄時以點的為準；最上層已經是它、時限到了、或它被關掉了，才交還給疊放順序。
    static func resolveSelection(
        front: CGWindowID?,
        pending: (id: CGWindowID, until: ContinuousClock.Instant)?,
        now: ContinuousClock.Instant,
        current: Set<CGWindowID>
    ) -> (selection: CGWindowID?, keepsPending: Bool) {
        guard let pending, front != pending.id, now < pending.until, current.contains(pending.id) else {
            return (front, false)
        }
        return (pending.id, true)
    }

    static func quota(_ account: Account?) -> [TaskSidebarView.Quota] {
        (account?.quota?.primaryWindows ?? [])
            .filter { $0.kind != .other }
            .map { TaskSidebarView.Quota(title: $0.kind.shortTitle, remainingPercentage: $0.remainingPercentage, resetsAt: $0.resetsAt) }
    }

    // MARK: 共用

    private func fail(_ message: String) {
        errorMessage = message
    }

    private func save(_ value: some Encodable, forKey key: String) {
        do {
            defaults.set(try JSONEncoder().encode(value), forKey: key)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data?) -> T? {
        guard let data else { return nil }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            logger.error("讀取任務管理設定失敗：\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

extension TaskModeManager {
    @MainActor
    @Observable
    final class Thumbnail {
        var image: CGImage

        init(image: CGImage) {
            self.image = image
        }
    }
}

/// Accessibility 物件沒有標 Sendable，包一層交給背景掃描沿用。
private struct TaskElements: @unchecked Sendable {
    let elements: [CGWindowID: AXUIElement]
}

/// Accessibility 物件沒有標 Sendable，包一層交給背景拉到最前面。
private struct RaiseTarget: @unchecked Sendable {
    let element: AXUIElement
}

/// Accessibility 物件沒有標 Sendable，包一層交給背景搬動。
private struct TaskMoves: @unchecked Sendable {
    let moves: [(element: AXUIElement, from: CGRect, to: CGRect, id: CGWindowID)]
}
