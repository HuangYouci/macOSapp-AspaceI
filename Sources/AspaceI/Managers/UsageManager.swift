import Foundation
import Observation

/// 本機用量統計。掃描在背景跑，結果與快取都在 `UsageScanService`。
@MainActor
@Observable
final class UsageManager {
    static let refreshInterval: Duration = .seconds(300)

    private(set) var records: [UsageRecord] = []
    private(set) var isScanning = false
    private(set) var hasScanned = false
    private(set) var scannedAt: Date?
    /// 目前用來估費用的價格表，關於頁顯示它的日期。
    private(set) var pricing = UsagePricing.bundled
    var errorMessage: String?

    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var scanQueued = false
    private let service = UsageScanService.shared
    private let pricingService = UsagePricingService.shared

    /// 使用者會定期刪對話紀錄，要趁檔案還在時讀進用量歷史，所以 popup 沒打開也要定時掃。
    func startAutomaticRefresh(instances: InstanceManager) {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh(instances: instances)
                await self?.refreshPricing(instances: instances)
                try? await Task.sleep(for: Self.refreshInterval)
            }
        }
    }

    /// 放在掃描之後：網路慢或斷線時，用量照樣先用手上的價格表顯示。
    private func refreshPricing(instances: InstanceManager) async {
        let changed = await pricingService.refreshIfNeeded()
        pricing = await pricingService.current()
        if changed { await refresh(instances: instances) }
    }

    func refresh(instances: InstanceManager) async {
        guard !isScanning else {
            scanQueued = true
            return
        }
        isScanning = true
        defer { isScanning = false }
        repeat {
            scanQueued = false
            do {
                let pricing = await pricingService.current()
                records = try await service.scan(Self.context(instances: instances), pricing: pricing)
                self.pricing = pricing
                scannedAt = Date()
                errorMessage = nil
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
            hasScanned = true
        } while scanQueued
    }

    /// 所有 Claude 桌面實例共用 `~/.claude`；Codex 實例以 `CODEX_HOME` 指到各自的資料夾。
    private static func context(instances: InstanceManager) throws -> UsageScanContext {
        let manager = FileManager.default
        let home = manager.homeDirectoryForCurrentUser
        let support = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return UsageScanContext(
            claudeProjectRoots: [home.appending(path: ".claude/projects"), home.appending(path: ".config/claude/projects")],
            codexHomes: [home.appending(path: ".codex")]
                + instances.instances.filter { $0.platform == .codex }.map { URL(fileURLWithPath: $0.profileDirectory) },
            storeDirectory: support.appending(path: "AspaceI", directoryHint: .isDirectory)
        )
    }
}
