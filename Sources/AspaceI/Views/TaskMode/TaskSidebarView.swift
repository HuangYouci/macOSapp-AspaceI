import SwiftUI

/// 任務管理側欄：每個 AI 視窗一張即時縮圖，加上名稱、額度與重置倒數。點了就切到那個視窗。
/// 縮圖高度會自己讓，盡量所有格子一次看得到，不用捲；側欄拉寬後文字移到縮圖旁邊，縮圖才大得起來。
struct TaskSidebarView: View {
    struct Item: Identifiable, Equatable {
        enum ID: Hashable, Comparable {
            case window(CGWindowID)
            /// 沒有視窗可以對應的 App，記程序編號。
            case app(pid_t)
        }

        enum State {
            case visible
            /// 被隱藏、最小化、關掉收起來或在別的桌面空間，點了叫回來。
            case hidden
            /// 視窗在，但 App 忙到還沒回應。
            case loading
        }

        let id: ID
        let platform: PlatformKind
        let name: String
        let quota: [Quota]
        let title: String
        var state = State.visible
    }

    struct Quota: Equatable {
        let title: String
        let remainingPercentage: Int
        let resetsAt: Date?
    }

    private static let padding: CGFloat = 10
    private static let previewRatio: CGFloat = 16 / 10
    private static let minPreviewHeight: CGFloat = 56
    /// 名稱、額度擺在縮圖旁邊時的欄寬，與縮圖的間距。
    private static let sideTextWidth: CGFloat = 130
    private static let sideSpacing: CGFloat = 8
    /// 從這個寬度起文字移到旁邊；取在兩種排法縮圖一樣大的地方，拖過去時縮圖不會突然變小。
    private static let sideBySideWidth = TaskModeLayout.defaultSidebarWidth + sideTextWidth + sideSpacing

    static func previewWidth(sidebarWidth: CGFloat) -> CGFloat {
        let content = sidebarWidth - padding * 2
        return sidebarWidth >= sideBySideWidth ? content - sideTextWidth - sideSpacing : content
    }

    let items: [Item]
    let selectedID: Item.ID?
    let width: CGFloat
    let thumbnail: (Item.ID) -> CGImage?
    let onSelect: (Item.ID) -> Void
    let onExit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("任務管理")
                    .font(.scaled(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("結束任務管理", systemImage: "xmark", action: onExit)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 4)

            if items.isEmpty {
                Text("沒有開著的 AI 視窗")
                    .font(.scaled(.caption))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 縮圖縮到最小還放不下才捲。
                ViewThatFits(in: .vertical) {
                    rows.frame(maxHeight: .infinity, alignment: .top)
                    ScrollView { rows }
                }
            }
        }
    }

    private var rows: some View {
        VStack(spacing: 12) {
            ForEach(items) { item in
                row(item)
            }
        }
        .padding(Self.padding)
    }

    private func row(_ item: Item) -> some View {
        let isSelected = item.id == selectedID
        return Button {
            onSelect(item.id)
        } label: {
            Group {
                if width >= Self.sideBySideWidth {
                    HStack(alignment: .top, spacing: Self.sideSpacing) {
                        preview(item, isSelected: isSelected)
                        VStack(alignment: .leading, spacing: 5) {
                            name(item)
                            quota(item)
                            stateLabel(item)
                        }
                        .frame(width: Self.sideTextWidth, alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        preview(item, isSelected: isSelected)
                        HStack(spacing: 4) {
                            name(item)
                            Spacer(minLength: 0)
                            stateLabel(item)
                        }
                        quota(item)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.title)
    }

    private func name(_ item: Item) -> some View {
        HStack(spacing: 5) {
            PlatformBadge(platform: item.platform, size: 14)
            Text(item.name)
                .font(.scaled(.caption, weight: .semibold))
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func stateLabel(_ item: Item) -> some View {
        switch item.state {
        case .visible:
            EmptyView()
        case .hidden:
            Text("已隱藏").font(.scaled(.caption2)).foregroundStyle(.secondary).fixedSize()
        case .loading:
            Text("讀取中").font(.scaled(.caption2)).foregroundStyle(.secondary).fixedSize()
        }
    }

    /// 只有這一段每秒重畫，縮圖與選取框不受影響。
    private func quota(_ item: Item) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            quota(item.quota, now: context.date)
        }
    }

    @ViewBuilder
    private func quota(_ lines: [Quota], now: Date) -> some View {
        if lines.isEmpty {
            Text("--")
                .font(.scaled(.caption2))
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(lines, id: \.title) { line in
                    HStack(spacing: 4) {
                        Text("\(line.title) \(line.remainingPercentage)%")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        if let resetsAt = line.resetsAt, let countdown = QuotaCountdown.text(until: resetsAt, now: now) {
                            Text(countdown)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .font(.scaled(.caption2))
                    .monospacedDigit()
                    .lineLimit(1)
                }
            }
        }
    }

    private func preview(_ item: Item, isSelected: Bool) -> some View {
        ZStack {
            Color.black.opacity(0.08)
            Preview(platform: item.platform) { thumbnail(item.id) }
                .opacity(item.state == .visible ? 1 : 0.45)
        }
        .frame(maxWidth: .infinity)
        .frame(
            minHeight: Self.minPreviewHeight,
            idealHeight: Self.minPreviewHeight,
            maxHeight: Self.previewWidth(sidebarWidth: width) / Self.previewRatio
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2.5)
        }
    }
}
