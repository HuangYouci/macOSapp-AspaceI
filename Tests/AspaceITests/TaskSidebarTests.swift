import CoreGraphics
import Foundation
import Testing
@testable import AspaceI

struct TaskSidebarTests {
    private let aspect: CGFloat = 0.6
    private func cards(_ count: Int, conversations: Int = 2) -> [TaskCardMetrics.Card] {
        Array(repeating: TaskCardMetrics.Card(conversations: conversations, quotas: 2), count: count)
    }

    @Test("視窗少時縮圖佔滿寬度，多了移到左邊縮小，全部仍一次看得到")
    func fitsWithoutScrolling() {
        let few = TaskCardMetrics.fit(cards(3), sidebarWidth: 300, height: 1360, aspect: aspect)
        #expect(few.arrangement == .stacked)
        #expect(few.previewWidth == TaskCardMetrics.contentWidth(sidebarWidth: 300))

        let many = cards(7) + [TaskCardMetrics.Card(isOther: true), TaskCardMetrics.Card(isOther: true)]
        let metrics = TaskCardMetrics.fit(many, sidebarWidth: 300, height: 1360, aspect: aspect)
        #expect(metrics.arrangement == .inline)
        #expect(metrics.totalHeight(many) <= 1360)
        #expect(metrics.previewWidth < few.previewWidth)
        #expect(metrics.previewWidth >= 100)
    }

    @Test("側欄拉寬，縮圖只會變大或不變，不會突然變小")
    func widerNeverShrinks() {
        let content = cards(7)
        var last: CGFloat = 0
        for width in stride(from: TaskModeLayout.minSidebarWidth, through: TaskModeLayout.maxSidebarWidth, by: 4) {
            let metrics = TaskCardMetrics.fit(content, sidebarWidth: width, height: 1360, aspect: aspect)
            #expect(metrics.previewWidth >= last)
            last = metrics.previewWidth
        }
    }

    @Test("真的放不下才捲，這時縮圖維持看得清楚的大小、文字也放得下")
    func scrollsWhenTooMany() {
        let content = cards(20, conversations: 5)
        for width in [TaskModeLayout.minSidebarWidth, 300] {
            let metrics = TaskCardMetrics.fit(content, sidebarWidth: width, height: 700, aspect: aspect)
            #expect(metrics.totalHeight(content) > 700)
            #expect(metrics.previewWidth >= TaskCardMetrics.minPreviewWidth)
            #expect(metrics.previewWidth + TaskCardMetrics.columnSpacing + TaskCardMetrics.inlineTextWidth <= TaskCardMetrics.contentWidth(sidebarWidth: width))
        }
    }

    @Test("額度剩 25% 以下變黃，10% 以下變紅")
    func quotaLevels() {
        func level(_ percentage: Int) -> TaskSidebarView.Quota.Level {
            TaskSidebarView.Quota(title: "段", remainingPercentage: percentage, resetsAt: nil).level
        }
        #expect(level(26) == .normal)
        #expect(level(25) == .low)
        #expect(level(11) == .low)
        #expect(level(10) == .critical)
        #expect(level(0) == .critical)
    }

    @Test("收起來時的簡稱拿掉平台名，名稱只有平台名時照留")
    func shortNames() {
        func short(_ name: String, _ platform: PlatformKind) -> String {
            TaskSidebarView.Item(id: .app(1), kind: .ai(platform), name: name, quota: [], title: "").shortName
        }
        #expect(short("claude-max-1", .claude) == "max-1")
        #expect(short("support", .claude) == "support")
        #expect(short("codex-0509", .codex) == "0509")
        #expect(short("someone@example.com", .antigravity) == "someone")
        #expect(short("Antigravity", .antigravity) == "Antigravity")
    }

    @Test("側欄的倒數不寫秒，欄位窄時只留最大的單位")
    func calmCountdown() {
        let units = QuotaCountdown.Units(day: "天", hour: "時", minute: "分", second: "秒", separator: "")
        let now = Date(timeIntervalSince1970: 0)
        func text(_ seconds: TimeInterval, isShort: Bool = false) -> String? {
            QuotaCountdown.calmText(until: now.addingTimeInterval(seconds), now: now, isShort: isShort, units: units)
        }
        #expect(text(93_600) == "1天2時")
        #expect(text(93_600, isShort: true) == "1天")
        #expect(text(4_000) == "1時6分")
        #expect(text(4_000, isShort: true) == "1時")
        #expect(text(130) == "2分")
        #expect(text(20) == "1分")
        #expect(text(-1) == nil)
    }
}
