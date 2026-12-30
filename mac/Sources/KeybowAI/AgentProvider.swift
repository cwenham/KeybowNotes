import Foundation
import KeybowKit

/// Something an AI feature can ask: Claude, or DeepSeek. Modules offer this
/// by conforming to it — `ClaudeModule` and `DeepSeekModule` do — and the
/// features that author things, in Data Sources and the tree editor, find
/// them through `AgentProviders`.
public protocol AgentProvider: AnyObject, Sendable {
    /// Stable and saved with the person's choice: "claude", "deepseek".
    var providerID: String { get }
    /// For menus and messages: "Claude", "DeepSeek".
    var providerName: String { get }
    /// Whether there's a key to ask with.
    var isReady: Bool { get }

    /// One reply, for other modules' work. With a `schema`, the reply is a
    /// JSON object that matches it.
    func ask(system: String, prompt: String, schema: [String: Any]?, effort: String?,
             maxTokens: Int?, timeout: TimeInterval?) async throws -> String

    /// A conversation: turns in order, the person's first, alternating.
    /// With `tools`, the agent may use them before it replies.
    func converse(system: String, turns: [(role: String, text: String)], tools: [AgentTool],
                  effort: String?, maxTokens: Int?, timeout: TimeInterval?) async throws -> String
}

/// A tool an agent may use while it works out its reply: its definition —
/// name, description and input schema — and what answers it. A thrown error's
/// text goes back to the agent as the tool's failure, for it to work around.
///
/// The definition is written as Anthropic takes it; `openAIDefinition` is the
/// same for a chat-completions API like DeepSeek's.
public struct AgentTool: @unchecked Sendable {
    public let definition: [String: Any]
    public let answer: @Sendable ([String: Any]) async throws -> String

    public init(_ definition: [String: Any], answer: @escaping @Sendable ([String: Any]) async throws -> String) {
        self.definition = definition
        self.answer = answer
    }

    var name: String { definition["name"] as? String ?? "" }

    var openAIDefinition: [String: Any] {
        var function: [String: Any] = ["name": name]
        if let description = definition["description"] as? String, !description.isEmpty {
            function["description"] = description
        }
        function["parameters"] = definition["input_schema"] ?? ["type": "object", "properties": [:] as [String: Any]]
        return ["type": "function", "function": function]
    }
}

/// The agent providers registered in the app, and the one chosen.
public enum AgentProviders {
    /// In the order they were registered: Claude first, then DeepSeek.
    public static var all: [any AgentProvider] {
        ModuleRegistry.shared.all.compactMap { $0 as? any AgentProvider }
    }

    public static func named(_ id: String) -> (any AgentProvider)? {
        all.first { $0.providerID == id }
    }

    /// The one chosen in the app, or the first with a key, or the first
    /// there is. A chosen provider without a key stays chosen, so the
    /// window can say what's missing rather than switching silently.
    public static func preferred() -> (any AgentProvider)? {
        let all = self.all
        if let id = AgentPreference.chosenID, let chosen = all.first(where: { $0.providerID == id }) {
            return chosen
        }
        return all.first(where: { $0.isReady }) ?? all.first
    }
}

/// Which agent is chosen, kept with the app's settings so every window
/// agrees. The provider's `providerID`; nothing until one is chosen.
public enum AgentPreference {
    public static let key = "agent.provider"

    public static var chosenID: String? {
        UserDefaults.standard.string(forKey: key)
    }

    public static func choose(_ id: String?) {
        if let id, !id.isEmpty {
            UserDefaults.standard.set(id, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}
