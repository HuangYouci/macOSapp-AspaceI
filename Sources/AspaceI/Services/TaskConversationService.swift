import Foundation

/// 要讀哪個實例的對話。
struct TaskConversationSource: Equatable, Sendable {
    let instanceID: UUID
    let platform: PlatformKind
    /// Claude 是實例的資料夾，Codex 是 `CODEX_HOME`，Antigravity 是 `~/.gemini/antigravity`。
    let directory: URL
    /// App 這次是什麼時候開的，用來認出當掉留下的「進行中」。
    let launchedAt: Date?
}

/// 讀三個平台的對話狀態。全部只讀本機檔案，不連網、不碰 App 本身。
actor TaskConversationService {
    static let shared = TaskConversationService()

    private let claude = ClaudeConversationReader()

    func read(_ sources: [TaskConversationSource]) -> [UUID: [TaskConversationRecord]] {
        let live = sources.contains { $0.platform == .claude } ? claude.liveSessions() : [:]
        var result: [UUID: [TaskConversationRecord]] = [:]
        for source in sources {
            result[source.instanceID] = switch source.platform {
            case .claude: claude.read(dataDirectory: source.directory, live: live)
            case .codex: CodexConversationReader.read(home: source.directory, launchedAt: source.launchedAt)
            case .antigravity: AntigravityConversationReader.read(directory: source.directory)
            }
        }
        return result
    }
}
