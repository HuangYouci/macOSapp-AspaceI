import SwiftUI

/// 側欄收起來的樣子：每個視窗一格圖示與簡稱，右上角是狀態（綠色數字＝幾個輪到使用者，藍圈＝還在做），下面是額度線。
struct TaskSidebarStrip: View {
    private static let iconSize: CGFloat = 26

    let items: [TaskSidebarView.Item]
    let selectedID: TaskSidebarView.Item.ID?
    let onSelect: (TaskSidebarView.Item.ID) -> Void
    let onExpand: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button("展開側欄", systemImage: "sidebar.left", action: onExpand)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("展開側欄，往右拖也可以")
                .frame(height: TaskSidebarView.headerHeight)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(items.filter { !$0.isOther }) { cell($0) }
                    let others = items.filter(\.isOther)
                    if !others.isEmpty {
                        Divider().padding(.horizontal, 8).padding(.vertical, 4)
                        ForEach(others) { cell($0) }
                    }
                }
                .padding(.horizontal, 5)
                .padding(.bottom, 8)
            }
            .scrollIndicators(.never)
        }
    }

    private func cell(_ item: TaskSidebarView.Item) -> some View {
        let isSelected = item.id == selectedID
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button {
            onSelect(item.id)
        } label: {
            VStack(spacing: 4) {
                TaskItemIcon(kind: item.kind, size: Self.iconSize)
                    .opacity(item.state == .visible ? 1 : 0.45)
                    .overlay(alignment: .topTrailing) {
                        badge(item).offset(x: 9, y: -5)
                    }
                Text(item.shortName)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if !item.quota.isEmpty {
                    VStack(spacing: 2.5) {
                        ForEach(item.quota, id: \.title) { TaskQuotaLine(quota: $0) }
                    }
                    .padding(.horizontal, 3)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(Color.primary.opacity(isSelected ? 0.13 : 0), in: shape)
            .overlay { shape.strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(Self.help(item))
        .accessibilityLabel(Self.help(item))
    }

    @ViewBuilder
    private func badge(_ item: TaskSidebarView.Item) -> some View {
        let waiting = item.conversations.count { $0.status == .yourTurn }
        if waiting > 0 {
            Text("\(waiting)")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(minWidth: 15, minHeight: 15)
                .background(Color(red: 0.16, green: 0.58, blue: 0.3), in: Circle())
        } else if item.conversations.contains(where: { $0.status == .working }) {
            TaskStatusMark(status: .working)
                .padding(3)
                .background(.background, in: Circle())
        }
    }

    private static func help(_ item: TaskSidebarView.Item) -> String {
        let quota = item.quota.map { "\($0.title) \($0.remainingPercentage)%" }.joined(separator: "、")
        let shortcut = item.shortcutNumber.map { "⌃\($0)" } ?? ""
        return [item.name, item.isOther ? item.title : quota, shortcut].filter { !$0.isEmpty }.joined(separator: "　")
    }
}
