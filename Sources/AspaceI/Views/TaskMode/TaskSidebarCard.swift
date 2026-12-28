import SwiftUI

/// 側欄的一張卡片。底下整張是一個按鈕（切到這個視窗），每個對話各自是一個按鈕疊在上面。
/// 每一行固定高度，跟 `TaskCardMetrics` 算的一致，縮圖才能剛好放滿又不會被擠出去。
struct TaskSidebarCard: View {
    private static let cornerRadius: CGFloat = 11

    let item: TaskSidebarView.Item
    let isSelected: Bool
    let metrics: TaskCardMetrics
    let height: CGFloat
    let thumbnail: () -> CGImage?
    let onSelect: () -> Void
    let onOpen: (TaskConversation) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        ZStack(alignment: .top) {
            Button(action: onSelect) {
                shape.fill(Color.primary.opacity(isSelected ? 0.13 : 0.07))
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
            .help(item.title)
            .accessibilityLabel(accessibilityLabel)

            content
                .padding(TaskCardMetrics.cardPadding)
        }
        .frame(height: height)
        .overlay {
            shape.strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2.5)
                .allowsHitTesting(false)
        }
    }

    private var accessibilityLabel: String {
        item.isOther || item.title.isEmpty ? "\(item.name) \(item.title)" : item.name
    }

    @ViewBuilder
    private var content: some View {
        if item.isOther {
            HStack(alignment: .top, spacing: TaskCardMetrics.columnSpacing) {
                preview(width: metrics.otherPreviewWidth, height: metrics.otherPreviewHeight)
                VStack(alignment: .leading, spacing: 0) {
                    nameRow
                    Text(item.title)
                        .font(.scaled(.caption2))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(height: TaskCardMetrics.otherTitleHeight)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
        } else {
            switch metrics.arrangement {
            case .stacked:
                VStack(spacing: TaskCardMetrics.sectionGap) {
                    nameRow.allowsHitTesting(false)
                    preview(width: metrics.previewWidth, height: metrics.previewHeight).allowsHitTesting(false)
                    quotaColumns
                    conversations
                }
            case .inline:
                VStack(spacing: TaskCardMetrics.sectionGap) {
                    HStack(alignment: .top, spacing: TaskCardMetrics.columnSpacing) {
                        preview(width: metrics.previewWidth, height: metrics.previewHeight)
                        VStack(spacing: 0) {
                            nameRow
                            ForEach(item.quota, id: \.title) { TaskQuotaMeter(quota: $0) }
                        }
                    }
                    .allowsHitTesting(false)
                    conversations
                }
            case .beside:
                HStack(alignment: .top, spacing: TaskCardMetrics.columnSpacing) {
                    preview(width: metrics.previewWidth, height: metrics.previewHeight).allowsHitTesting(false)
                    VStack(spacing: 0) {
                        nameRow.allowsHitTesting(false)
                        quotaColumns
                            .padding(.bottom, item.quota.isEmpty ? 0 : TaskCardMetrics.sectionGap)
                        conversations
                    }
                }
            }
        }
    }

    private var nameRow: some View {
        HStack(spacing: 5) {
            TaskItemIcon(kind: item.kind, size: 15)
            Text(item.name)
                .font(.scaled(.caption, weight: .semibold))
                .lineLimit(1)
                // 帳號名只差在最後面，從中間截才分得出是哪個。
                .truncationMode(item.isOther ? .tail : .middle)
            Spacer(minLength: 0)
            stateLabel
        }
        .frame(height: TaskCardMetrics.nameHeight)
    }

    @ViewBuilder
    private var stateLabel: some View {
        switch item.state {
        case .visible:
            EmptyView()
        case .hidden:
            Text("已隱藏").font(.scaled(.caption2)).foregroundStyle(.secondary).fixedSize()
        case .loading:
            Text("讀取中").font(.scaled(.caption2)).foregroundStyle(.secondary).fixedSize()
        }
    }

    @ViewBuilder
    private var quotaColumns: some View {
        if !item.quota.isEmpty {
            HStack(spacing: 10) {
                ForEach(item.quota, id: \.title) { TaskQuotaMeter(quota: $0) }
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var conversations: some View {
        if !item.conversations.isEmpty {
            VStack(spacing: 0) {
                ForEach(item.conversations) { conversation in
                    TaskConversationRow(conversation: conversation) { onOpen(conversation) }
                }
                if item.hiddenConversationCount > 0 {
                    Text("還有 \(item.hiddenConversationCount) 個")
                        .font(.scaled(.caption2))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, TaskConversationRow.textInset)
                        .frame(height: TaskCardMetrics.rowHeight)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func preview(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            Color.black.opacity(0.1)
            TaskSidebarView.Preview(kind: item.kind, image: thumbnail)
                .opacity(item.state == .visible ? 1 : 0.45)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        }
        .overlay(alignment: .topLeading) {
            if let number = item.shortcutNumber {
                Text("⌃\(number)")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .padding(4)
            }
        }
    }
}

/// 一個對話：進行中是藍圈加做了多久，輪到使用者是綠點加粗體，看過的是灰點。目前開著的淡底標示。
struct TaskConversationRow: View {
    static let textInset: CGFloat = 20

    let conversation: TaskConversation
    let onOpen: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 6) {
                TaskStatusMark(status: conversation.status)
                    .frame(width: 10)
                Text(conversation.title)
                    .fontWeight(conversation.status == .yourTurn ? .semibold : .regular)
                    .foregroundStyle(conversation.status == .idle ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                TimelineView(.periodic(from: .now, by: 20)) { context in
                    Text(TaskConversation.elapsedText(since: conversation.since, status: conversation.status, now: context.date))
                        .font(.scaled(.caption2))
                        .foregroundStyle(timeStyle)
                        .monospacedDigit()
                        .fixedSize()
                }
            }
            .font(.scaled(.caption))
            .padding(.horizontal, 4)
            .frame(height: TaskCardMetrics.rowHeight)
            .background {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(isHovering ? 0.14 : conversation.isOpen ? 0.08 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(conversation.title)
        .accessibilityLabel("\(conversation.title)，\(statusText)")
    }

    private var timeStyle: AnyShapeStyle {
        switch conversation.status {
        case .working: AnyShapeStyle(Color.taskWorking)
        case .yourTurn: AnyShapeStyle(Color.taskYourTurn)
        case .idle: AnyShapeStyle(.tertiary)
        }
    }

    private var statusText: String {
        switch conversation.status {
        case .working: "進行中"
        case .yourTurn: "輪到你"
        case .idle: "已看過"
        }
    }
}

struct TaskStatusMark: View {
    let status: TaskConversation.Status

    var body: some View {
        switch status {
        case .working:
            Circle()
                .trim(from: 0, to: 0.76)
                .stroke(Color.taskWorking, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(45))
                .frame(width: 8, height: 8)
        case .yourTurn:
            Circle().fill(Color.taskYourTurn).frame(width: 8, height: 8)
        case .idle:
            Circle().fill(Color.secondary.opacity(0.45)).frame(width: 6, height: 6)
        }
    }
}

/// 一個額度時窗：名稱、剩餘、重置倒數，下面一條細線。欄位窄時倒數只寫最大的單位。
struct TaskQuotaMeter: View {
    let quota: TaskSidebarView.Quota

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Text("\(quota.title) \(quota.remainingPercentage)%")
                    .foregroundStyle(quota.level.color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                    .fontWeight(quota.level == .normal ? .regular : .semibold)
                    .fixedSize()
                Spacer(minLength: 2)
                if let resetsAt = quota.resetsAt {
                    TimelineView(.periodic(from: .now, by: 20)) { context in
                        ViewThatFits(in: .horizontal) {
                            Text(QuotaCountdown.calmText(until: resetsAt, now: context.date) ?? "")
                            Text(QuotaCountdown.calmText(until: resetsAt, now: context.date, isShort: true) ?? "")
                        }
                        .foregroundStyle(.tertiary)
                    }
                }
            }
            .font(.scaled(.caption2))
            .monospacedDigit()
            .lineLimit(1)
            .frame(height: 15)
            TaskQuotaLine(quota: quota)
        }
        .frame(height: TaskCardMetrics.quotaHeight)
    }
}

struct TaskQuotaLine: View {
    let quota: TaskSidebarView.Quota

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(Color.primary.opacity(0.13))
            Capsule()
                .fill(quota.level.color ?? Color.primary.opacity(0.5))
                .frame(width: geometry.size.width * CGFloat(min(max(quota.remainingPercentage, 0), 100)) / 100)
        }
        .frame(height: 3)
    }
}

struct TaskItemIcon: View {
    let kind: TaskSidebarView.Item.Kind
    let size: CGFloat

    var body: some View {
        switch kind {
        case .ai(let platform):
            PlatformBadge(platform: platform, size: size)
        case .other(let path):
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                // 系統的 App 圖示四周留了一圈空白，放大一點才跟平台圖示一樣大。
                .frame(width: size * 1.15, height: size * 1.15)
                .frame(width: size, height: size)
        }
    }
}
