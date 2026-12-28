import SwiftUI

/// 把 `TaskModeManager` 的狀態接到純展示的側欄上，放進側欄面板。
struct TaskSidebarHost: View {
    let manager: TaskModeManager

    var body: some View {
        TaskSidebarView(
            items: manager.sidebarItems,
            selectedID: manager.selectedID.map { .window($0) },
            width: manager.sidebarWidth,
            thumbnail: { id in
                guard case .window(let window) = id else { return nil }
                return manager.thumbnails[window]?.image
            },
            onSelect: { id in
                switch id {
                case .window(let window): manager.select(window)
                case .app(let pid): manager.reopen(pid: pid)
                }
            },
            onExit: { Task { await manager.deactivate() } }
        )
    }
}
