import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 結束前要做完的收尾。登出與關機也走這裡，所以有時間上限，App 沒回應時不能卡住系統。
    var beforeTerminate: (() async -> Void)?
    private static let terminateTimeout: Duration = .seconds(5)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let beforeTerminate else { return .terminateNow }
        self.beforeTerminate = nil
        Task {
            await beforeTerminate()
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task {
            try? await Task.sleep(for: Self.terminateTimeout)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct AspaceIApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var accountManager: AccountManager
    @State private var instanceManager = InstanceManager()
    @State private var settingsManager = SettingsManager()
    @State private var usageManager = UsageManager()
    @State private var displaySwapManager = DisplaySwapManager()
    @State private var taskModeManager = TaskModeManager()
    @State private var blackoutManager = BlackoutManager()
    @State private var loginManager: AccountLoginManager

    init() {
        let accounts = AccountManager()
        _accountManager = State(initialValue: accounts)
        _loginManager = State(initialValue: AccountLoginManager { credential in
            await accounts.addOAuthCredential(credential)
        })
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView()
                .environment(accountManager)
                .environment(instanceManager)
                .environment(settingsManager)
                .environment(loginManager)
                .environment(usageManager)
                .environment(displaySwapManager)
                .environment(taskModeManager)
                .environment(blackoutManager)
        } label: {
            MenuBarLabel(items: MenuBarQuotaItem.items(
                accounts: accountManager.accounts,
                selectedIDs: settingsManager.menuBarAccountIDs,
                mode: settingsManager.menuBarQuotaMode
            ))
                .onChange(of: accountManager.accounts.map(\.label)) {
                    Task { await instanceManager.refreshCloneIcons(accounts: accountManager) }
                }
                .onChange(of: instanceManager.instances) {
                    Task { await instanceManager.refreshCloneIcons(accounts: accountManager) }
                }
                .onChange(of: instanceManager.signedInAccountUUIDs) {
                    Task {
                        await instanceManager.refreshCloneIcons(accounts: accountManager)
                        // 實例換了登入的帳號，不等下一輪五分鐘。
                        await accountManager.refreshAllQuotas()
                    }
                }
                .task {
                    let instances = instanceManager
                    let taskMode = taskModeManager
                    // 任務管理開著時直接結束 App，接手的視窗會全部疊在工作區，要先放回原位。
                    appDelegate.beforeTerminate = { await taskMode.deactivate() }
                    accountManager.instanceSourcesProvider = { instances.credentialSources() }
                    displaySwapManager.start(taskMode: taskModeManager)
                    instanceManager.startMonitoring(accounts: accountManager)
                    taskModeManager.start(instances: instanceManager, accounts: accountManager)
                    await accountManager.autoImportLocalAccounts()
                    accountManager.startAutomaticRefresh()
                    usageManager.startAutomaticRefresh(instances: instanceManager)
                }
        }
        .menuBarExtraStyle(.window)
    }
}
