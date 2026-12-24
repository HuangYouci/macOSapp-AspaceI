import Foundation
import Observation

@MainActor
@Observable
final class AccountManager {
    static let refreshInterval: Duration = .seconds(300)

    private static let defaultClientKey = "defaultClientAccountIDs"
    private static let dismissedLocalKey = "dismissedLocalPlatforms"
    private static let dismissedInstanceKey = "dismissedInstanceAccounts"

    /// 實例登入的帳號用哪份憑證查額度。`expired`：實例有登入，但手上的 token 已過期。
    enum InstanceBacking: Equatable, Sendable {
        case usable(Data)
        case expired
    }

    private(set) var accounts: [Account] = []
    private(set) var isRefreshing = false
    /// 目前寫在官方 App 預設位置的帳號；沒有紀錄時就是本機匯入的那個帳號。
    private(set) var defaultClientAccountIDs: [PlatformKind: UUID] = [:]
    var errorMessage: String?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var didAutoImport = false
    @ObservationIgnored private var quotaRefreshInFlight = false
    @ObservationIgnored private var quotaRefreshPending = false
    /// 被限流的帳號暫停到伺服器允許的時間，期間再問只會再被擋。
    @ObservationIgnored private var quotaBackoff = QuotaBackoff()
    /// 每輪從實例資料夾重算；不存檔、不寫進 Keychain。
    @ObservationIgnored private var instanceBacking: [UUID: InstanceBacking] = [:]
    /// 各實例存放登入的資料夾，App 啟動時接上 `InstanceManager`。
    @ObservationIgnored var instanceSourcesProvider: (@MainActor () -> [InstanceCredentialSource])?

    private let accountStore: AccountStore
    private let instanceDetector = InstanceAccountDetector()
    private let importService = CredentialImportService.shared
    private let keychainService = KeychainService.shared
    private let quotaService = QuotaService.shared
    @ObservationIgnored private let defaults: UserDefaults

    init(accountStore: AccountStore = .shared, defaults: UserDefaults = .standard) {
        self.accountStore = accountStore
        self.defaults = defaults
        if let stored = defaults.dictionary(forKey: Self.defaultClientKey) as? [String: String] {
            for (platform, id) in stored {
                if let kind = PlatformKind(rawValue: platform), let uuid = UUID(uuidString: id) {
                    defaultClientAccountIDs[kind] = uuid
                }
            }
        }
        loadAccounts()
    }

    func defaultClientAccount(for platform: PlatformKind) -> Account? {
        Self.resolveDefaultClientAccount(for: platform, accounts: accounts, mapping: defaultClientAccountIDs)
    }

    static func resolveDefaultClientAccount(for platform: PlatformKind, accounts: [Account], mapping: [PlatformKind: UUID]) -> Account? {
        if let id = mapping[platform], let account = accounts.first(where: { $0.id == id && $0.platform == platform }) {
            return account
        }
        return accounts.first { $0.platform == platform && $0.origin == .local }
    }

    /// 把帳號寫進官方 App 的預設位置並設為目前帳號；關閉與重開 App 由 `InstanceManager` 負責。
    func switchDefaultClient(to account: Account) async throws {
        guard let reference = account.credentialReference,
              let stored = try keychainService.load(account: reference) else {
            throw CredentialProjectionError.credentialMissing
        }
        // 官方 App 讀的是可用的 access token，切換前先換一份完整憑證；換不到就用手上這份試。
        var data = stored
        if account.platform == .antigravity {
            do {
                let refreshed = try await OAuthService.shared.refreshAntigravity(stored)
                data = refreshed
                try keychainService.save(refreshed, account: reference)
                adoptIdentity(from: refreshed, for: account)
            } catch {
                // 手上的 access token 還沒過期就照舊寫出去，過期了就把換發失敗的原因帶出去，不寫半份憑證。
                guard Self.antigravityTokenUsable(stored) else { throw error }
            }
        }
        try CredentialProjectionService.shared.projectToDefaultClient(account: account, credentialData: data)
        defaultClientAccountIDs[account.platform] = account.id
        persistDefaultClientAccounts()
        activate(account)
    }

    /// 換不到新 token 時，手上的 access token 還沒過期才值得寫出去。
    nonisolated static func antigravityTokenUsable(_ data: Data, now: Date = .now) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let token = root["token"] as? [String: Any] ?? root
        guard let accessToken = token["access_token"] as? String, !accessToken.isEmpty else { return false }
        guard let expiry = token["expiry"] as? String, let date = OAuthService.isoDate(expiry) else { return false }
        return date > now
    }

    /// 換發回來的 id_token 帶著登入身分，順手補進帳號，之後才判斷得出官方檔案屬於誰。
    private func adoptIdentity(from credential: Data, for account: Account) {
        guard let email = Self.credentialEmail(credential, platform: account.platform),
              let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[index].email = email
        persistAccounts()
    }

    func importLocalAccounts(includeKeychain: Bool = true, platforms: Set<PlatformKind> = Set(PlatformKind.allCases)) async {
        if includeKeychain {
            let remaining = (defaults.stringArray(forKey: Self.dismissedLocalKey) ?? []).filter { raw in
                !platforms.contains { $0.rawValue == raw }
            }
            defaults.set(remaining, forKey: Self.dismissedLocalKey)
            let remainingInstances = (defaults.stringArray(forKey: Self.dismissedInstanceKey) ?? []).filter { key in
                !platforms.contains { key.hasPrefix("\($0.rawValue):") }
            }
            defaults.set(remainingInstances, forKey: Self.dismissedInstanceKey)
        }
        isRefreshing = true
        defer { isRefreshing = false }
        let imported = await Task.detached(priority: .userInitiated) { [importService] in
            importService.importAvailable(includeKeychain: includeKeychain, platforms: platforms)
        }.value
        guard !Task.isCancelled else { return }
        for item in imported {
            if let switched = defaultClientAccountIDs[item.platform],
               let target = accounts.first(where: { $0.id == switched && $0.origin != .local }) {
                if let data = item.data, let reference = target.credentialReference {
                    do {
                        let stored = try keychainService.load(account: reference)
                        if Self.localFile(data, belongsTo: target, credential: stored) {
                            try keychainService.save(data, account: reference)
                        }
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                continue
            }
            let existing = accounts.firstIndex { $0.platform == item.platform && $0.origin == .local }
            let id = existing.map { accounts[$0].id } ?? UUID()
            let reference = "\(item.platform.rawValue).\(id.uuidString)"
            do {
                guard let data = item.data else { continue }
                try keychainService.save(data, account: reference)
                if let existing {
                    accounts[existing].credentialReference = reference
                    accounts[existing].sourcePath = item.sourcePath
                    accounts[existing].lastError = nil
                } else {
                    accounts.append(Account(
                        id: id,
                        platform: item.platform,
                        displayName: item.displayName,
                        credentialReference: reference,
                        sourcePath: item.sourcePath,
                        isActive: !accounts.contains { $0.platform == item.platform && $0.isActive },
                        origin: .local
                    ))
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        persistAccounts()
        await refreshAllQuotas()
    }

    /// 使用者刪掉的本機帳號不在啟動時自動加回；按「讀取這台 Mac」才會重新加入。
    func autoImportLocalAccounts() async {
        guard !didAutoImport else { return }
        didAutoImport = true
        let dismissed = Set((defaults.stringArray(forKey: Self.dismissedLocalKey) ?? []).compactMap(PlatformKind.init(rawValue:)))
        await importLocalAccounts(includeKeychain: false, platforms: Set(PlatformKind.allCases).subtracting(dismissed))
    }

    func importFile(at url: URL, platform: PlatformKind) async {
        do {
            let item = try importService.importFile(at: url, platform: platform)
            guard let data = item.data else { throw CredentialImportError.emptyFile }
            let id = UUID()
            let reference = "\(platform.rawValue).\(id.uuidString)"
            try keychainService.save(data, account: reference)
            accounts.append(Account(
                id: id,
                platform: platform,
                displayName: item.displayName,
                credentialReference: reference,
                sourcePath: item.sourcePath,
                isActive: !accounts.contains { $0.platform == platform && $0.isActive },
                origin: .file
            ))
            errorMessage = nil
            persistAccounts()
            await refreshAllQuotas()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func addCredential(platform: PlatformKind, displayName: String, value: String) async {
        do {
            let item = try importService.importText(value, platform: platform, displayName: displayName)
            guard let data = item.data else { throw CredentialImportError.emptyFile }
            let resolvedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = UUID()
            let reference = "\(platform.rawValue).\(id.uuidString)"
            try keychainService.save(data, account: reference)
            accounts.append(Account(
                id: id,
                platform: platform,
                displayName: resolvedName.isEmpty ? platform.displayName : resolvedName,
                credentialReference: reference,
                sourcePath: item.sourcePath,
                isActive: !accounts.contains { $0.platform == platform && $0.isActive },
                origin: .manual
            ))
            errorMessage = nil
            persistAccounts()
            await refreshAllQuotas()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func addOAuthCredential(_ credential: OAuthCredential) async {
        await storeAccount(
            platform: credential.platform,
            displayName: credential.email ?? credential.platform.displayName,
            email: credential.email,
            data: credential.data,
            sourcePath: "OAuth",
            origin: .oauth
        )
    }

    func exportData(accountIDs: [UUID]? = nil) throws -> Data {
        let selected = accounts.filter { accountIDs?.contains($0.id) ?? true }
        let items = try selected.compactMap { account -> AccountTransferItem? in
            guard let reference = account.credentialReference, let data = try keychainService.load(account: reference) else { return nil }
            return AccountTransferItem(platform: account.platform, displayName: account.displayName, email: account.email, credential: data)
        }
        guard !items.isEmpty else { throw AccountTransferError.noAccounts }
        return try AccountTransferService.encode(items)
    }

    /// 先當作帳號匯出檔解析；不是的話視為指定平台的單一憑證檔。
    func importFile(at url: URL, fallbackPlatform platform: PlatformKind) async {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        let isTransferFile = (try? Data(contentsOf: url)).map { (try? AccountTransferService.decode($0)) != nil } ?? false
        if isTransferFile {
            await importAccounts(from: url)
        } else {
            await importFile(at: url, platform: platform)
        }
    }

    func importAccounts(from url: URL) async {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            await importAccounts(data: try Data(contentsOf: url), sourceName: url.lastPathComponent)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func importAccounts(data: Data, sourceName: String) async {
        do {
            let items = try AccountTransferService.decode(data)
            for item in items {
                await storeAccount(
                    platform: item.platform,
                    displayName: item.displayName,
                    email: item.email,
                    data: item.credential,
                    sourcePath: sourceName,
                    origin: .file,
                    refreshAfterward: false
                )
            }
            errorMessage = nil
            await refreshAllQuotas()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 同平台同 email 的帳號視為同一人，覆寫憑證而不重複新增。本機匯入的帳號也算在內：
    /// 同一個 Google／OpenAI 帳號在官方客戶端登入過、又在 AspaceI 用瀏覽器登入一次，
    /// 排除 `.local` 會讓它變成兩列、額度數字一模一樣，而且互相切換看起來沒作用。
    /// 合併到 `.local` 那列時保留 `.local`，官方客戶端仍然負責換新 token。
    private func storeAccount(
        platform: PlatformKind,
        displayName: String,
        email: String?,
        data: Data,
        sourcePath: String,
        origin: Account.Origin,
        refreshAfterward: Bool = true
    ) async {
        do {
            let existing = email.flatMap { email in
                accounts.firstIndex { $0.platform == platform && $0.email?.caseInsensitiveCompare(email) == .orderedSame }
            }
            let id = existing.map { accounts[$0].id } ?? UUID()
            let reference = "\(platform.rawValue).\(id.uuidString)"
            try keychainService.save(data, account: reference)
            quotaBackoff.reset(id)
            if let existing {
                accounts[existing].credentialReference = reference
                accounts[existing].sourcePath = sourcePath
                if accounts[existing].origin != .local { accounts[existing].origin = origin }
                accounts[existing].lastError = nil
            } else {
                accounts.append(Account(
                    id: id,
                    platform: platform,
                    displayName: displayName,
                    email: email,
                    credentialReference: reference,
                    sourcePath: sourcePath,
                    isActive: !accounts.contains { $0.platform == platform && $0.isActive },
                    origin: origin
                ))
            }
            errorMessage = nil
            persistAccounts()
            if refreshAfterward { await refreshAllQuotas() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func activate(_ account: Account) {
        for index in accounts.indices where accounts[index].platform == account.platform {
            accounts[index].isActive = accounts[index].id == account.id
        }
        persistAccounts()
    }

    func remove(_ account: Account) {
        if let reference = account.credentialReference {
            do {
                try keychainService.delete(account: reference)
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        accounts.removeAll { $0.id == account.id }
        // 實例還登入著，不記下來的話下一輪又會自動加回來；按「讀取這台 Mac」才重新加入。
        if account.origin == .instance || instanceBacking[account.id] != nil, let key = Self.identityKey(for: account) {
            let dismissed = Set(defaults.stringArray(forKey: Self.dismissedInstanceKey) ?? []).union([key])
            defaults.set(Array(dismissed).sorted(), forKey: Self.dismissedInstanceKey)
        }
        instanceBacking[account.id] = nil
        if account.origin == .local {
            let dismissed = Set(defaults.stringArray(forKey: Self.dismissedLocalKey) ?? []).union([account.platform.rawValue])
            defaults.set(Array(dismissed).sorted(), forKey: Self.dismissedLocalKey)
        }
        if defaultClientAccountIDs[account.platform] == account.id {
            defaultClientAccountIDs[account.platform] = nil
            persistDefaultClientAccounts()
        }
        if !accounts.contains(where: { $0.platform == account.platform && $0.isActive }),
           let index = accounts.firstIndex(where: { $0.platform == account.platform }) {
            accounts[index].isActive = true
        }
        persistAccounts()
    }

    func credentialData(for accountID: UUID) throws -> Data? {
        guard let account = accounts.first(where: { $0.id == accountID }), let reference = account.credentialReference else { return nil }
        return try keychainService.load(account: reference)
    }

    /// 同一時間只跑一輪；Codex／Claude 的 refresh token 用過即失效，兩輪同時換發會把帳號弄壞。
    /// `retryingDeniedAccess`：使用者手動按更新時，重問先前沒拿到的鑰匙圈授權。
    func refreshAllQuotas(retryingDeniedAccess: Bool = false) async {
        if retryingDeniedAccess { instanceDetector.allowRetry() }
        guard !quotaRefreshInFlight else {
            quotaRefreshPending = true
            return
        }
        quotaRefreshInFlight = true
        isRefreshing = true
        defer {
            quotaRefreshInFlight = false
            isRefreshing = false
        }
        repeat {
            quotaRefreshPending = false
            // 這則訊息描述的是最近一輪的結果。不在開頭清掉，一次暫時性失敗會永遠留在畫面上，
            // 後面每輪都成功也不會消失。
            errorMessage = nil
            await syncLocalCredentials()
            await syncInstanceAccounts()
            await refreshQuotasOnce()
        } while quotaRefreshPending && !Task.isCancelled
    }

    /// 官方客戶端會自己換新 token；每輪先從它們的檔案同步最新憑證，避免 AspaceI 手上的副本過期。只讀檔案，不讀 Keychain。
    private func syncLocalCredentials() async {
        let imported = await Task.detached(priority: .utility) { [importService] in
            importService.importAvailable(includeKeychain: false)
        }.value
        for item in imported {
            guard let data = item.data,
                  let account = defaultClientAccount(for: item.platform),
                  let reference = account.credentialReference else { continue }
            do {
                let stored = try keychainService.load(account: reference)
                guard stored != data, Self.localFile(data, belongsTo: account, credential: stored) else { continue }
                try keychainService.save(data, account: reference)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 實例登入的帳號一律用實例的登入查額度：同一個帳號在兩處各自換新，伺服器會在幾小時後作廢其中一份
    /// （畫面上就是「授權碼無效或已過期」）。沒在清單上的帳號自動加入，使用者移除過的不加回。
    private func syncInstanceAccounts() async {
        let sources = instanceSourcesProvider?() ?? []
        let result = await Task.detached(priority: .utility) { [instanceDetector] in
            instanceDetector.detect(sources)
        }.value
        guard !Task.isCancelled else { return }
        if let message = result.errors.first { errorMessage = message }
        let dismissed = Set(defaults.stringArray(forKey: Self.dismissedInstanceKey) ?? [])
        let reconciled = Self.reconcileInstanceAccounts(accounts, detected: result.accounts, dismissed: dismissed)
        instanceBacking = reconciled.backing
        if reconciled.accounts != accounts {
            accounts = reconciled.accounts
            persistAccounts()
        }
        syncInstanceCredentialsToKeychain()
    }

    nonisolated static func reconcileInstanceAccounts(
        _ accounts: [Account],
        detected: [DetectedInstanceAccount],
        dismissed: Set<String>
    ) -> (accounts: [Account], backing: [UUID: InstanceBacking]) {
        var result = accounts
        var backing: [UUID: InstanceBacking] = [:]
        for item in detected {
            guard let key = item.identityKey else { continue }
            let id: UUID
            if let existing = result.first(where: { identityKey(for: $0) == key }) {
                id = existing.id
            } else {
                guard !dismissed.contains(key) else { continue }
                let account = Account(
                    platform: item.platform,
                    displayName: item.email ?? item.instanceName,
                    email: item.email,
                    accountUUID: item.accountUUID?.lowercased(),
                    sourcePath: item.instanceName,
                    isActive: !result.contains { $0.platform == item.platform && $0.isActive },
                    origin: .instance
                )
                result.append(account)
                id = account.id
            }
            backing[id] = item.credential.map(InstanceBacking.usable) ?? .expired
        }
        return (result, backing)
    }

    nonisolated static func identityKey(for account: Account) -> String? {
        DetectedInstanceAccount.identityKey(platform: account.platform, accountUUID: account.accountUUID, email: account.email)
    }

    /// Codex 實例換新後，把最新的 auth.json 寫回 Keychain 裡的副本，之後綁定或切換才不會拿到已作廢的舊 token。
    private func syncInstanceCredentialsToKeychain() {
        for account in accounts where account.platform == .codex {
            guard case .usable(let data) = instanceBacking[account.id], let reference = account.credentialReference else { continue }
            do {
                if try keychainService.load(account: reference) != data {
                    try keychainService.save(data, account: reference)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 使用者可能在官方 App 裡自己換了帳號：能從檔案取得身分就比對身分，取不到就比對 refresh token，
    /// 兩者都判斷不出來時只信任本機匯入的帳號，否則會把官方 App 的帳號蓋到切換進來的帳號上。
    static func localFile(_ data: Data, belongsTo account: Account, credential: Data? = nil) -> Bool {
        if let fileEmail = credentialEmail(data, platform: account.platform) {
            if let email = account.email {
                return fileEmail.caseInsensitiveCompare(email) == .orderedSame
            }
            if let credential, let storedEmail = credentialEmail(credential, platform: account.platform) {
                return fileEmail.caseInsensitiveCompare(storedEmail) == .orderedSame
            }
        }
        if let credential,
           let fileToken = credentialRefreshToken(data, platform: account.platform),
           let storedToken = credentialRefreshToken(credential, platform: account.platform) {
            return fileToken == storedToken
        }
        return account.origin == .local
    }

    /// 憑證裡的登入身分：Codex 與 Antigravity 都帶 id_token，Claude 的憑證看不出身分。
    nonisolated static func credentialEmail(_ data: Data, platform: PlatformKind) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let idToken: String?
        switch platform {
        case .codex:
            idToken = (root["tokens"] as? [String: Any])?["id_token"] as? String ?? root["id_token"] as? String
        case .antigravity:
            idToken = root["id_token"] as? String ?? (root["token"] as? [String: Any])?["id_token"] as? String
        case .claude:
            idToken = nil
        }
        guard let idToken, let email = OAuthService.jwtClaims(idToken)?["email"] as? String, !email.isEmpty else { return nil }
        return email
    }

    /// Antigravity（Google）的 refresh token 不輪替，可以用來確認檔案與帳號是同一個登入。
    static func credentialRefreshToken(_ data: Data, platform: PlatformKind) -> String? {
        guard platform == .antigravity,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let token = root["token"] as? [String: Any] ?? root
        let value = token["refresh_token"] as? String ?? token["refreshToken"] as? String
        return (value?.isEmpty == false) ? value : nil
    }

    private func refreshQuotasOnce() async {
        for account in accounts where !quotaBackoff.isPaused(account.id) {
            guard !Task.isCancelled else { return }
            do {
                let snapshot = try await quotaSnapshot(for: account)
                quotaBackoff.reset(account.id)
                guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { continue }
                accounts[index].quota = snapshot
                if let identity = snapshot.identity { accounts[index].email = identity }
                if let plan = snapshot.plan { accounts[index].planName = plan }
                if let accountUUID = snapshot.accountUUID { accounts[index].accountUUID = accountUUID }
                if let tierID = snapshot.tierID { accounts[index].tierID = tierID }
                accounts[index].lastError = nil
            } catch is CancellationError {
                return
            } catch {
                if let retryAfter = Self.rateLimitDelay(error) {
                    quotaBackoff.rateLimited(account.id, retryAfter: retryAfter)
                }
                guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { continue }
                accounts[index].lastError = error.localizedDescription
            }
        }
        persistAccounts()
    }

    /// 被限流時伺服器要求等的秒數；查額度與換發登入都可能被擋。不是限流的錯誤回傳 nil。
    nonisolated static func rateLimitDelay(_ error: any Error) -> TimeInterval? {
        switch error {
        case QuotaError.rateLimited(let retryAfter), OAuthError.rateLimited(let retryAfter): retryAfter
        default: nil
        }
    }

    /// 實例登入著的帳號只用實例的 token，過期也不自己換新（換了會讓實例被登出）；其他帳號走 Keychain 裡的憑證。
    private func quotaSnapshot(for account: Account) async throws -> QuotaSnapshot {
        switch instanceBacking[account.id] {
        case .usable(let credential):
            do {
                return try await quotaService.fetch(for: account, credentialData: credential)
            } catch QuotaError.tokenExpired {
                throw QuotaError.instanceTokenExpired
            }
        case .expired:
            throw QuotaError.instanceTokenExpired
        case nil:
            guard account.origin != .instance else { throw QuotaError.instanceSignedOut }
            guard let reference = account.credentialReference,
                  let data = try keychainService.load(account: reference) else {
                throw QuotaError.missingToken
            }
            return try await fetchQuota(for: account, data: data, reference: reference)
        }
    }

    /// 正在官方 App 裡使用的帳號由官方 App 換新 token，AspaceI 再換會讓官方 App 被登出；其他帳號才由 AspaceI 換新。
    private func fetchQuota(for account: Account, data: Data, reference: String) async throws -> QuotaSnapshot {
        let inOfficialClient = account.platform.supportsDefaultSwitch
            ? defaultClientAccount(for: account.platform)?.id == account.id
            : account.origin == .local
        let canRotate = !inOfficialClient && account.origin != .local && (account.platform == .codex || account.platform == .claude)
        var credential = data
        let expiresSoon = account.platform == .claude
            ? OAuthService.claudeTokenExpired(credential)
            : OAuthService.codexNeedsRefresh(credential)
        if canRotate, expiresSoon {
            credential = try await rotate(account, credential: credential, reference: reference)
        }
        do {
            return try await quotaService.fetch(for: account, credentialData: credential)
        } catch QuotaError.tokenExpired where canRotate {
            do {
                credential = try await rotate(account, credential: credential, reference: reference)
            } catch OAuthError.missingRefreshToken {
                throw account.platform == .claude ? QuotaError.tokenCannotReadUsage : QuotaError.tokenExpired
            }
            return try await quotaService.fetch(for: account, credentialData: credential)
        }
    }

    private func rotate(_ account: Account, credential: Data, reference: String) async throws -> Data {
        let refreshed = account.platform == .codex
            ? try await OAuthService.shared.refreshCodex(credential)
            : try await OAuthService.shared.refreshClaude(credential)
        try keychainService.save(refreshed, account: reference)
        return refreshed
    }

    func startAutomaticRefresh() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: Self.refreshInterval)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                await self?.refreshAllQuotas()
            }
        }
    }

    private func loadAccounts() {
        do {
            let loaded = try accountStore.load()
            let (kept, dropped) = Self.collapsingDuplicateLocalAccounts(loaded.accounts)
            accounts = kept
            for account in dropped {
                if let reference = account.credentialReference { try keychainService.delete(account: reference) }
            }
            // 已不支援的平台（GitHub Copilot）的帳號：連同 Keychain 裡的 token 一起清掉。
            for reference in loaded.retiredCredentialReferences {
                try keychainService.delete(account: reference)
            }
            if !dropped.isEmpty || !loaded.retiredCredentialReferences.isEmpty { persistAccounts() }
            alignActiveWithDefaultClient()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 每個平台只保留一個本機匯入帳號；優先保留有憑證、再來是目前帳號。
    static func collapsingDuplicateLocalAccounts(_ accounts: [Account]) -> (kept: [Account], dropped: [Account]) {
        var keeperByPlatform: [PlatformKind: UUID] = [:]
        for platform in PlatformKind.allCases {
            let locals = accounts.filter { $0.platform == platform && $0.origin == .local }
            let keeper = locals.first { $0.credentialReference != nil && $0.isActive }
                ?? locals.first { $0.credentialReference != nil }
                ?? locals.first
            keeperByPlatform[platform] = keeper?.id
        }
        var kept: [Account] = []
        var dropped: [Account] = []
        for account in accounts {
            if account.origin == .local, keeperByPlatform[account.platform] != account.id {
                dropped.append(account)
            } else {
                kept.append(account)
            }
        }
        for platform in PlatformKind.allCases where !kept.contains(where: { $0.platform == platform && $0.isActive }) {
            if let index = kept.firstIndex(where: { $0.platform == platform }) { kept[index].isActive = true }
        }
        return (kept, dropped)
    }

    private func alignActiveWithDefaultClient() {
        for platform in PlatformKind.allCases where platform.supportsDefaultSwitch {
            guard let current = defaultClientAccount(for: platform) else { continue }
            for index in accounts.indices where accounts[index].platform == platform {
                accounts[index].isActive = accounts[index].id == current.id
            }
        }
    }

    private func persistDefaultClientAccounts() {
        defaults.set(Dictionary(uniqueKeysWithValues: defaultClientAccountIDs.map { ($0.key.rawValue, $0.value.uuidString) }), forKey: Self.defaultClientKey)
    }

    private func persistAccounts() {
        do {
            try accountStore.save(accounts)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
