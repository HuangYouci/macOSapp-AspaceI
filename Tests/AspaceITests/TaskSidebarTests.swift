import Foundation
import Testing
@testable import AspaceI

struct TaskSidebarTests {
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
