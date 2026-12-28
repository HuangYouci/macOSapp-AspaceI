import AppKit
import Observation
import os

/// 任務管理：在選定的螢幕上，左邊側欄列出所有正在跑的 AI 工具（即時縮圖、名稱、額度），
/// 右邊工作區放選中的那個。所有接手的視窗都調成工作區大小疊在一起，切換只是把那個拉到最前面；
/// 拖中間的縫調側欄寬度，視窗跟著填滿剩下的空間。結束時把視窗放回開始前的位置。
@MainActor
@Observable
final class TaskModeManager {
    private static let displayKey = "taskModeDisplay"
    private static let sidebarWidthKey = "taskModeSidebarWidth"
    /// 已拿掉的快捷鍵（2026-10-29），舊版存的值在啟動時清掉。
    private static let legacyShortcutKey = "taskModeShortcut"
    /// 新開的視窗、切換、關掉的視窗最慢這麼久會反映到側欄。
    private static let refreshInterval: Duration = .milliseconds(1500)
    private static let thumbnailPointWidth: CGFloat = 200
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
    private(set) var sidebarItems: [TaskSidebarView.Item] = []
    private(set) var selectedID: CGWindowID?
    /// 側欄目前的寬度，版面依它決定縮圖多大。
    private(set) var sidebarWidth: CGFloat = TaskModeLayout.defaultSidebarWidth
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
    @ObservationIgnored private var isResizing = false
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
        preferredWidth = (defaults.object(forKey: Self.sidebarWidthKey) as? Double).map { CGFloat($0) }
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
        sidebarWidth = TaskModeLayout.sidebarWidth(in: target.visibleFrame, preferred: preferredWidth)
        await instances?.refreshRunning()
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
        sidebarItems = []
        thumbnails = [:]
        elements = [:]
        originalFrames = [:]
        selectedID = nil
        activeDisplay = nil
    }

    /// 把視窗拉到最前面並把它的 App 叫到前景，鍵盤輸入才會進去。
    /// 選取框先換過去；拉視窗走 Accessibility，App 回應慢時會等，放到背景做，側欄才不會凍住。
    func select(_ id: CGWindowID) {
        guard let display = activeDisplay, let element = elements[id], let window = windows.first(where: { $0.id == id }) else { return }
        selectedID = id
        fit.recall(id)
        // 拖到別的螢幕的也一起叫回工作區。
        let target = window.isFullScreen ? nil : workspace(in: display)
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
        isResizing = true
        applySidebarWidth(width)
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
        if let preferredWidth {
            defaults.set(Double(preferredWidth), forKey: Self.sidebarWidthKey)
        }
        Task {
            await liveTask?.value
            await refresh()
        }
    }

    private func resetSidebarWidth() {
        defaults.removeObject(forKey: Self.sidebarWidthKey)
        isResizing = false
        applySidebarWidth(nil)
        Task { await refresh() }
    }

    /// 只改版面，不存檔。
    private func applySidebarWidth(_ preferred: CGFloat?) {
        guard let display = activeDisplay else { return }
        let width = TaskModeLayout.sidebarWidth(in: display.visibleFrame, preferred: preferred)
        preferredWidth = preferred.map { _ in width }
        guard width != sidebarWidth else { return }
        sidebarWidth = width
        panel.move(to: sidebarFrame(in: display))
        fit.targetChanged()
    }

    private func fitFrontWindow(to target: CGRect) async {
        guard isActive, let id = selectedID, let element = elements[id],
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
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.refreshInterval)
                guard !Task.isCancelled else { return }
                await self?.refresh()
            }
        }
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
        let previousElements = TaskElements(elements: elements)
        let scan = await Task.detached {
            let fresh = service.scan(pids: pids, known: Set(previous.map(\.pid)))
            let candidates = previous.compactMap { window -> (id: CGWindowID, pid: pid_t, element: AXUIElement)? in
                guard fresh.elements[window.id] == nil, fresh.listed[window.id] == nil,
                      let element = previousElements.elements[window.id] else { return nil }
                return (window.id, window.pid, element)
            }
            let parked = service.parked(candidates, pids: pids)
            return fresh.carryingOver(previous, elements: previousElements.elements, parked: parked)
        }.value
        guard isActive, displayLossTask == nil else { return }

        // 關掉又打開的視窗會離開清單再回來，還原位置以第一次看到的為準，不能換成工作區。
        for window in scan.windows where originalFrames[window.id] == nil {
            originalFrames[window.id] = window.frame
        }
        elements = scan.elements
        // 內容沒變就不重設：觀察到的屬性一被寫入，整個側欄就會重畫。
        if windows != scan.windows {
            windows = scan.windows
        }
        let current = Set(scan.windows.map(\.id))
        if thumbnails.keys.contains(where: { !current.contains($0) }) {
            thumbnails = thumbnails.filter { current.contains($0.key) }
        }
        await fitWindows()
        guard isActive else { return }

        // 視窗清單由前到後排，第一個就是使用者現在看的那個，不論是點側欄還是自己點視窗切過去的。
        // 剛點過側欄時，疊放順序還沒跟上就維持點的那個；跟上了或過了時限才交還給清單。
        let front = windows.first(where: { !$0.isParked })?.id ?? windows.first?.id
        let resolved = Self.resolveSelection(front: front, pending: pendingSelection, now: .now, current: current)
        if !resolved.keepsPending {
            pendingSelection = nil
        }
        let selection = resolved.selection
        if selectedID != selection {
            selectedID = selection
        }
        let items = makeItems(pids: pids, unread: scan.unreadPIDs)
        if sidebarItems != items {
            sidebarItems = items
        }
        if canCaptureScreen {
            // 看不到的視窗截不到新畫面，停掉串流、留著最後一張縮圖。
            let visible = Set(windows.filter { !$0.isParked }.map(\.id))
            let width = max(Self.thumbnailPointWidth, TaskSidebarView.previewWidth(sidebarWidth: sidebarWidth))
            await capturer?.update(windowIDs: visible, pixelWidth: Int(width * display.scale))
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
        guard let selectedID, fit.aligned.contains(selectedID),
              let window = windows.first(where: { $0.id == selectedID }), !window.isParked, !window.isFullScreen,
              let width = TaskModeLayout.sidebarWidth(following: window.frame, workspace: workspace(in: display), in: display.visibleFrame) else { return }
        applySidebarWidth(width)
        if let preferredWidth {
            defaults.set(Double(preferredWidth), forKey: Self.sidebarWidthKey)
        }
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
        sidebarWidth = TaskModeLayout.sidebarWidth(in: display.visibleFrame, preferred: preferredWidth)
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
        return instances.groups.flatMap(\.all).flatMap { instance -> [TaskSidebarView.Item] in
            let running = (instances.runningProcessIDs[instance.id] ?? []).filter(pids.contains)
            guard !running.isEmpty else { return [] }
            let account = instances.currentAccount(for: instance, accounts: accounts)
            let name = account?.label ?? (instances.isDefault(instance) ? instance.platform.clientName : instance.name)
            let quota = Self.quota(account)
            return Self.rows(pids: running, windows: windowsByPID, unread: unread).map { row in
                TaskSidebarView.Item(id: row.id, platform: instance.platform, name: name, quota: quota, title: row.title, state: row.state)
            }
        }
        .sorted {
            let lhs = (order.firstIndex(of: $0.platform) ?? 0, $0.name, $0.id)
            let rhs = (order.firstIndex(of: $1.platform) ?? 0, $1.name, $1.id)
            return lhs < rhs
        }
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
