import CoreGraphics

/// 決定這一輪哪些視窗要調回工作區，讓右邊隨時剛好填滿側欄以外的空間。
/// 兩種不調：使用者拖到別的螢幕的（當作拿出去用，點側欄才叫回來）、試過幾次 App 都不肯照做的（例如有最小尺寸）。
struct TaskWorkspaceFit {
    /// 同一個目標試幾次就放棄，不然每輪都去改它，畫面會一直閃。
    static let maxAttempts = 3

    /// 確實待過工作區的視窗。沒待過的還在別的螢幕上，代表還沒搬成功，不是使用者拿出去的。
    private(set) var settled: Set<CGWindowID> = []
    /// 上一輪已經貼齊目前工作區的視窗。只有這些離開位置才可能是使用者拖的；
    /// 剛調完側欄、還沒跟上新大小的不算。
    private(set) var aligned: Set<CGWindowID> = []
    private var attempts: [CGWindowID: Int] = [:]

    /// `marksSettled` 是 false 時不記「待過」：螢幕剛變動，系統還會自己挪視窗，那不是使用者拿出去的。
    mutating func windowsToFit(
        _ windows: [TaskWindow],
        target: CGRect,
        marksSettled: Bool = true,
        isElsewhere: (CGRect) -> Bool
    ) -> [TaskWindow] {
        windows.filter { window in
            guard !window.isParked, !window.isFullScreen else { return false }
            if TaskModeLayout.isSame(window.frame, target) {
                attempts[window.id] = nil
                aligned.insert(window.id)
                if marksSettled {
                    settled.insert(window.id)
                }
                return false
            }
            aligned.remove(window.id)
            if settled.contains(window.id), isElsewhere(window.frame) {
                return false
            }
            return attempts[window.id, default: 0] < Self.maxAttempts
        }
    }

    /// 只記 App 有回應的那些；忙到沒回應的不算試過，下一輪再搬。
    mutating func recordAttempt(_ ids: some Sequence<CGWindowID>) {
        for id in ids {
            attempts[id, default: 0] += 1
        }
    }

    /// 側欄寬度變了，工作區大小跟著變，先前不肯照做的重新試。
    mutating func targetChanged() {
        aligned = []
        attempts = [:]
    }

    /// 螢幕變動後系統會自己挪視窗，全部重新收回來。
    mutating func reset() {
        settled = []
        aligned = []
        attempts = [:]
    }

    /// 使用者點了它，要它回到工作區。
    mutating func recall(_ id: CGWindowID) {
        settled.remove(id)
        attempts[id] = nil
    }
}
