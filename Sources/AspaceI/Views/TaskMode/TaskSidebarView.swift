import SwiftUI

/// 任務管理側欄：每個 AI 視窗一張卡片（帳號、額度、正在做的事），同一個螢幕上的其他視窗接在同一排。
/// 點卡片切到那個視窗，點某個對話直接開到那個對話。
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

    let items: [Item]
    let selectedID: Item.ID?
    let isCollapsed: Bool
    let onSelect: (Item.ID) -> Void
    let onOpen: (Item.ID, TaskConversation) -> Void
    let onToggleCollapsed: () -> Void
    let onExit: () -> Void

    var body: some View {
        if isCollapsed {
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

    private var cards: some View {
        ScrollView {
            VStack(spacing: 7) {
                ForEach(items) { item in
                    TaskSidebarCard(
                        item: item,
                        isSelected: item.id == selectedID,
                        onSelect: { onSelect(item.id) },
                        onOpen: { onOpen(item.id, $0) }
                    )
                }
            }
            .padding([.horizontal, .bottom], 8)
        }
        .scrollBounceBehavior(.basedOnSize)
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
