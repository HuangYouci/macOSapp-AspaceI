import SwiftUI

/// 任務管理側欄：每個 AI 視窗一張卡片（縮圖、帳號、額度、正在做的事），同一個螢幕上的其他視窗接在下面。
/// 點卡片切到那個視窗，點某個對話直接開到那個對話。縮圖照視窗的比例，在一次看得到全部的前提下盡量大。
/// 拖到很窄時收成一條，只留圖示、簡稱、狀態與額度線。
struct TaskSidebarView: View {
    struct Item: Identifiable, Equatable {
        enum ID: Hashable, Comparable {
            case window(CGWindowID)
            /// 沒有視窗可以對應的 App，記程序編號。
            case app(pid_t)
        }

        enum Kind: Equatable {
            case ai(PlatformKind)
            /// 其他 App 的視窗，圖示從 App 的路徑取。
            case other(appPath: String)
        }

        enum State {
            case visible
            /// 被隱藏、最小化、關掉收起來或在別的桌面空間，點了叫回來。
            case hidden
            /// 視窗在，但 App 忙到還沒回應。
            case loading
        }

        let id: ID
        let kind: Kind
        let name: String
        let quota: [Quota]
        let title: String
        var state = State.visible
        var conversations: [TaskConversation] = []
        /// 還有幾個對話沒列出來。
        var hiddenConversationCount = 0
        /// ⌃ 加這個數字切過去；第十個起、或按鍵被別的 App 占用時是 nil。
        var shortcutNumber: Int?

        var isOther: Bool {
            if case .other = kind { true } else { false }
        }

        /// 收起來時用。圖示已經說明是哪個平台，名稱開頭的平台名拿掉才放得下，也才分得出是哪個帳號。
        var shortName: String {
            guard case .ai(let platform) = kind else { return name }
            let account = name.prefix { $0 != "@" }
            for prefix in [platform.rawValue, platform.clientName.lowercased(), "chatgpt"] where account.lowercased().hasPrefix(prefix) {
                let rest = account.dropFirst(prefix.count).drop { "-_ ".contains($0) }
                if !rest.isEmpty { return String(rest) }
            }
            return String(account)
        }
    }

    struct Quota: Equatable {
        enum Level {
            case normal
            case low
            case critical
        }

        let title: String
        let remainingPercentage: Int
        let resetsAt: Date?

        var level: Level {
            switch remainingPercentage {
            case ...10: .critical
            case ...25: .low
            default: .normal
            }
        }
    }

    static let headerHeight: CGFloat = 34

    /// 縮圖要多大由卡片內容與側欄大小決定；管理器用同一份結果決定要截多大的畫面。
    static func metrics(items: [Item], size: CGSize, aspect: CGFloat) -> TaskCardMetrics {
        TaskCardMetrics.fit(items.map(card), sidebarWidth: size.width, height: size.height - headerHeight, aspect: aspect)
    }

    private static func card(_ item: Item) -> TaskCardMetrics.Card {
        TaskCardMetrics.Card(
            conversations: item.conversations.count + (item.hiddenConversationCount > 0 ? 1 : 0),
            quotas: item.quota.count,
            isOther: item.isOther
        )
    }

    let items: [Item]
    let selectedID: Item.ID?
    /// 側欄的大小與工作區的高寬比。
    let size: CGSize
    let aspect: CGFloat
    let thumbnail: (Item.ID) -> CGImage?
    let onSelect: (Item.ID) -> Void
    let onOpen: (Item.ID, TaskConversation) -> Void
    let onToggleCollapsed: () -> Void
    let onExit: () -> Void

    var body: some View {
        if TaskModeLayout.isCollapsed(size.width) {
            TaskSidebarStrip(items: items, selectedID: selectedID, onSelect: onSelect, onExpand: onToggleCollapsed)
        } else {
            VStack(spacing: 0) {
                header
                if items.isEmpty {
                    Text("沒有開著的 AI 視窗")
                        .font(.scaled(.caption))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    cards
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("任務管理")
                .font(.scaled(.caption, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Button("收起側欄", systemImage: "sidebar.left", action: onToggleCollapsed)
                .help("收成一條，往右拖或再按一次展開")
            Button("結束任務管理", systemImage: "xmark", action: onExit)
                .help("結束任務管理，視窗放回原來的位置")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .frame(height: Self.headerHeight)
    }

    @ViewBuilder
    private var cards: some View {
        let metrics = Self.metrics(items: items, size: size, aspect: aspect)
        let stack = VStack(spacing: TaskCardMetrics.cardSpacing) {
            ForEach(items.filter { !$0.isOther }) { card($0, metrics) }
            let others = items.filter(\.isOther)
            if !others.isEmpty {
                Text("這個螢幕的其他視窗")
                    .font(.scaled(.caption2, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .frame(height: TaskCardMetrics.sectionLabelHeight, alignment: .bottom)
                ForEach(others) { card($0, metrics) }
            }
        }
        .padding(.horizontal, TaskCardMetrics.outerPadding)
        .padding(.bottom, TaskCardMetrics.outerPadding)

        if metrics.totalHeight(items.map(Self.card)) <= size.height - Self.headerHeight {
            stack.frame(maxHeight: .infinity, alignment: .top)
        } else {
            ScrollView { stack }
        }
    }

    private func card(_ item: Item, _ metrics: TaskCardMetrics) -> some View {
        TaskSidebarCard(
            item: item,
            isSelected: item.id == selectedID,
            metrics: metrics,
            height: metrics.height(of: Self.card(item)),
            thumbnail: { thumbnail(item.id) },
            onSelect: { onSelect(item.id) },
            onOpen: { onOpen(item.id, $0) }
        )
    }
}

extension TaskSidebarView.Quota.Level {
    /// 沒事時是灰的，快用完才有顏色，掃一眼就看得到是哪個。
    var color: Color? {
        switch self {
        case .normal: nil
        case .low: .quotaLow
        case .critical: .quotaCritical
        }
    }
}

extension Color {
    /// 系統的黃色放在淺色底上看不清楚，淺色改用深一點的。
    fileprivate static let quotaLow = adaptive(light: NSColor(srgbRed: 0.72, green: 0.48, blue: 0, alpha: 1), dark: NSColor(srgbRed: 0.96, green: 0.77, blue: 0.26, alpha: 1))
    fileprivate static let quotaCritical = adaptive(light: NSColor(srgbRed: 0.82, green: 0.16, blue: 0.13, alpha: 1), dark: NSColor(srgbRed: 1, green: 0.45, blue: 0.4, alpha: 1))
    static let taskWorking = adaptive(light: NSColor(srgbRed: 0.1, green: 0.42, blue: 0.85, alpha: 1), dark: NSColor(srgbRed: 0.5, green: 0.71, blue: 0.98, alpha: 1))
    static let taskYourTurn = adaptive(light: NSColor(srgbRed: 0.1, green: 0.52, blue: 0.25, alpha: 1), dark: NSColor(srgbRed: 0.42, green: 0.8, blue: 0.51, alpha: 1))

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
}
