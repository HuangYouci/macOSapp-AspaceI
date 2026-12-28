import SwiftUI

/// 把 `TaskModeManager` 的狀態接到純展示的側欄上，放進側欄面板。
struct TaskSidebarHost: View {
    let manager: TaskModeManager

    var body: some View {
        TaskSidebarView(
            items: manager.sidebarItems,
            selectedID: manager.selectedID.map { .window($0) },
            isCollapsed: manager.isCollapsed,
            onSelect: { manager.open($0) },
            onOpen: { manager.open($0, conversation: $1) },
            onToggleCollapsed: { manager.toggleCollapsed() },
            onExit: { Task { await manager.deactivate() } }
        )
    }
}
