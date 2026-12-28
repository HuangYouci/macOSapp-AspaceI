import CoreGraphics

/// 側欄卡片的排法與縮圖大小：縮圖照視窗的比例、盡量大，但所有卡片要一次看得到，放不下才捲。
/// 每一行的高度固定，總高度才算得準。
struct TaskCardMetrics: Equatable {
    enum Arrangement {
        /// 縮圖佔滿卡片寬度，文字在下面。視窗少的時候用。
        case stacked
        /// 名稱與額度在縮圖右邊，對話在下面。
        case inline
        /// 文字全部在縮圖右邊。側欄夠寬才用，對話標題才不會被切掉。
        case beside
    }

    /// 一張卡片有幾行對話、幾個額度時窗。
    struct Card: Equatable {
        var conversations = 0
        var quotas = 0
        /// 不是 AI 工具的視窗：只有名稱與視窗標題，永遠放在縮圖右邊。
        var isOther = false
    }

    static let outerPadding: CGFloat = 8
    static let cardPadding: CGFloat = 8
    static let cardSpacing: CGFloat = 7
    static let columnSpacing: CGFloat = 9
    static let sectionGap: CGFloat = 5
    static let nameHeight: CGFloat = 20
    static let rowHeight: CGFloat = 21
    static let quotaHeight: CGFloat = 24
    static let otherTitleHeight: CGFloat = 18
    static let sectionLabelHeight: CGFloat = 26

    /// 名稱與額度最少要這麼寬，倒數才不會被切掉。
    static let inlineTextWidth: CGFloat = 116
    static let besideTextWidth: CGFloat = 178
    static let minPreviewWidth: CGFloat = 64
    /// 放不下、要捲的時候縮圖用這個寬度，太小就看不出是什麼。
    static let scrollingPreviewWidth: CGFloat = 104

    let arrangement: Arrangement
    let previewWidth: CGFloat
    /// 視窗的高除以寬。
    let aspect: CGFloat

    var previewHeight: CGFloat { (previewWidth * aspect).rounded() }

    static func contentWidth(sidebarWidth: CGFloat) -> CGFloat {
        sidebarWidth - (outerPadding + cardPadding) * 2
    }

    /// 三種排法各自算能放多大，取縮圖最大的；一樣大時取前面的。
    static func fit(_ cards: [Card], sidebarWidth: CGFloat, height: CGFloat, aspect: CGFloat) -> TaskCardMetrics {
        let content = contentWidth(sidebarWidth: sidebarWidth)
        let limits: [(arrangement: Arrangement, smallest: CGFloat, largest: CGFloat)] = [
            (.stacked, content, content),
            (.inline, minPreviewWidth, content - columnSpacing - inlineTextWidth),
            (.beside, minPreviewWidth, content - columnSpacing - besideTextWidth)
        ]
        var best: TaskCardMetrics?
        for limit in limits where limit.largest >= limit.smallest {
            var width = limit.largest.rounded(.down)
            while width >= limit.smallest.rounded(.down) {
                let metrics = TaskCardMetrics(arrangement: limit.arrangement, previewWidth: width, aspect: aspect)
                if metrics.totalHeight(cards) <= height {
                    if width > best?.previewWidth ?? 0 {
                        best = metrics
                    }
                    break
                }
                width -= 1
            }
        }
        return best ?? TaskCardMetrics(
            arrangement: .inline,
            previewWidth: max(min(scrollingPreviewWidth, content - columnSpacing - inlineTextWidth), minPreviewWidth),
            aspect: aspect
        )
    }

    func totalHeight(_ cards: [Card]) -> CGFloat {
        guard !cards.isEmpty else { return 0 }
        let content = cards.reduce(0) { $0 + height(of: $1) }
        let label = cards.contains(where: \.isOther) ? Self.sectionLabelHeight + Self.cardSpacing : 0
        return content + Self.cardSpacing * CGFloat(cards.count - 1) + label + Self.outerPadding
    }

    func height(of card: Card) -> CGFloat {
        let rows = CGFloat(card.conversations) * Self.rowHeight
        let rowsGap = card.conversations > 0 ? Self.sectionGap : 0
        let body: CGFloat
        if card.isOther {
            body = max(otherPreviewHeight, Self.nameHeight + Self.otherTitleHeight)
        } else {
            switch arrangement {
            case .stacked:
                let quota = card.quotas > 0 ? Self.sectionGap + Self.quotaHeight : 0
                body = Self.nameHeight + Self.sectionGap + previewHeight + rowsGap + rows + quota
            case .inline:
                body = max(previewHeight, Self.nameHeight + CGFloat(card.quotas) * Self.quotaHeight) + rowsGap + rows
            case .beside:
                let quota = card.quotas > 0 ? Self.sectionGap + Self.quotaHeight : 0
                body = max(previewHeight, Self.nameHeight + rows + quota)
            }
        }
        return body + Self.cardPadding * 2
    }

    /// 其他 App 的縮圖不跟著佔滿整張卡片，右邊要留位置寫是哪個視窗。
    static func otherPreviewWidth(previewWidth: CGFloat, arrangement: Arrangement) -> CGFloat {
        arrangement == .stacked ? (previewWidth - columnSpacing - inlineTextWidth) : previewWidth
    }

    var otherPreviewWidth: CGFloat { Self.otherPreviewWidth(previewWidth: previewWidth, arrangement: arrangement) }
    var otherPreviewHeight: CGFloat { (otherPreviewWidth * aspect).rounded() }
}
