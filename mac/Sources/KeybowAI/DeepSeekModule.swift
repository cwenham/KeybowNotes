import Foundation
import KeybowKit

/// DeepSeek as an agent provider: Data Sources' Find It and the tree
/// editor can ask it instead of Claude. It uses DeepSeek's chat-completions
/// API — a Bearer key, JSON mode for structured replies, and tools.
public final class DeepSeekModule: KeybowModule, AgentProvider, @unchecked Sendable {
    public static let id = "deepseek"
    public var providerID: String { Self.id }
    public var providerName: String { "DeepSeek" }

    static let endpoint = URL(string: "https://api.deepseek.com/chat/completions")!
    static let maxTokens = 8_000
    static let timeout: TimeInterval = 300
    /// How many times it may turn to its tools for one reply.
    static let toolRounds = 12

    struct Model: Equatable {
        let id: String
        let alias: String
        let title: String
        /// How much of a reply the model may write.
        let maxOutputTokens: Int
    }

    static let models = [
        Model(id: "deepseek-flash", alias: "flash", title: "DeepSeek Flash", maxOutputTokens: 384_000),
        Model(id: "deepseek-v4-pro", alias: "pro", title: "DeepSeek V4 Pro", maxOutputTokens: 384_000),
    ]
    static let defaultModel = "flash"
    /// As DeepSeek takes it: low, high or max. A caller's `medium` is the
    /// high DeepSeek maps it to.
    static let efforts = ["low", "high", "max"]
    static let defaultEffort = "high"

    public let manifest = ModuleManifest(
        id: id, name: "DeepSeek",
        settings: [
            ModuleSetting(key: "apiKey", title: "API key", kind: .secret, help: """
                Your DeepSeek API key, kept in the Keychain. Make one on the DeepSeek platform, in an account \
                with a spending limit, so a mistake can't run up a bill.
                """),
            ModuleSetting(key: "model", title: "Model",
                          kind: .choice(models.map { .init($0.alias, $0.title) }), defaultValue: defaultModel, help: """
                The model used for Data Sources' Find It and drafting trees. Flash is quickest; V4 Pro suits \
                harder writing.
                """),
            ModuleSetting(key: "effort", title: "Effort",
                          kind: .choice(efforts.map { .init($0, $0 == "max" ? "Max" : $0.capitalized) }),
                          defaultValue: defaultEffort, help: """
                How hard it thinks before replying. Higher suits harder writing; low is quicker and cheaper.
                """),
        ],
        symbol: "sparkles")

    private let transport: HTTPTransport
    private var host: ModuleHost?

    public init(transport: HTTPTransport = SameHostTransport()) {
        self.transport = transport
    }

    public func start(host: ModuleHost) {
        self.host = host
    }

    public func summary(of request: ModuleRequest, now: Date) -> ModuleSummary {
        ModuleSummary(verb: "Ask DeepSeek", subject: request.leaf)
    }

    public func run(_ request: ModuleRequest, now: Date) async -> ActionOutcome {
        .failure("DeepSeek answers AI features that ask for it; it isn't an action of its own.")
    }

    /// Whether there's a key to ask with.
    public var isReady: Bool {
        !(host?.secret("apiKey", for: Self.id) ?? "").isEmpty
    }

    // MARK: - Replying

    public func ask(system: String, prompt: String, schema: [String: Any]? = nil, effort: String? = nil,
                    maxTokens: Int? = nil, timeout: TimeInterval? = nil) async throws -> String {
        var system = system
        if let schema {
            // JSON mode needs the word "json" in the prompt, and DeepSeek has
            // no structured-output schema of its own.
            system += "\n\nReply with a single JSON object, and nothing else, that matches this JSON Schema:\n"
                + (Self.json(schema) ?? "\(schema)")
        }
        let messages: [[String: Any]] = [
            ["role": "system", "content": system],
            ["role": "user", "content": prompt],
        ]
        return try await send(try request(model: selectedModel, messages: messages, schema: schema,
                                          effort: selectedEffort(atLeast: effort),
                                          maxTokens: maxTokens ?? Self.maxTokens, timeout: timeout ?? Self.timeout))
    }

    public func converse(system: String, turns: [(role: String, text: String)], tools: [AgentTool] = [],
                         effort: String? = nil, maxTokens: Int? = nil,
                         timeout: TimeInterval? = nil) async throws -> String {
        let model = selectedModel
        var messages: [[String: Any]] = [["role": "system", "content": system]]
        messages += turns.map { ["role": $0.role, "content": $0.text] }
        for _ in 0..<Self.toolRounds {
            let reply = try await reply(to: try request(model: model, messages: messages, schema: nil, tools: tools,
                                                        effort: selectedEffort(atLeast: effort),
                                                        maxTokens: maxTokens ?? Self.maxTokens,
                                                        timeout: timeout ?? Self.timeout))
            guard let choice = (reply["choices"] as? [[String: Any]])?.first,
                  let message = choice["message"] as? [String: Any] else {
                throw ModuleError("DeepSeek's reply couldn't be read")
            }
            let calls = message["tool_calls"] as? [[String: Any]] ?? []
            guard !calls.isEmpty, !tools.isEmpty else {
                return try Self.text(of: reply)
            }
            // Its turn as it came, then every answer in one turn of the
            // person's — a role of its own, as chat completions has it.
            var assistant: [String: Any] = ["role": "assistant", "tool_calls": calls]
            assistant["content"] = message["content"] ?? NSNull()
            // Thinking mode wants its reasoning back with the turn that used
            // tools; without it the next request is refused.
            if let reasoning = message["reasoning_content"] as? String {
                assistant["reasoning_content"] = reasoning
            }
            messages.append(assistant)
            for call in calls {
                let function = call["function"] as? [String: Any] ?? [:]
                let name = function["name"] as? String ?? ""
                var answer: String
                if let tool = tools.first(where: { $0.name == name }) {
                    do {
                        answer = try await tool.answer(Self.input(function["arguments"]))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        answer = "\(error)"
                    }
                } else {
                    answer = "There's no tool called \(name)."
                }
                messages.append(["role": "tool", "tool_call_id": call["id"] as? String ?? "", "content": answer])
            }
        }
        throw ModuleError("DeepSeek kept looking things up without replying", "Ask again, perhaps more simply.")
    }

    // MARK: - Sending

    private var selectedModel: Model {
        let name = host?.setting("model", for: Self.id) ?? Self.defaultModel
        return Self.model(named: name) ?? Self.model(named: Self.defaultModel)!
    }

    /// The Settings window's effort, raised to what a caller asks for at
    /// least. DeepSeek maps `medium` to its `high`.
    private func selectedEffort(atLeast requested: String?) -> String {
        var effort = host?.setting("effort", for: Self.id) ?? Self.defaultEffort
        if !Self.efforts.contains(effort) { effort = Self.defaultEffort }
        if let requested, let wanted = Self.level(requested), let set = Self.efforts.firstIndex(of: effort),
           wanted > set {
            effort = Self.efforts[min(wanted, Self.efforts.count - 1)]
        }
        return effort
    }

    /// "minimal" and "low" are 0, "medium" and "high" 1, the rest 2.
    static func level(_ name: String) -> Int? {
        switch name.lowercased() {
        case "minimal", "low": return 0
        case "medium", "high": return 1
        case "xhigh", "max", "ultra": return 2
        default: return nil
        }
    }

    private func send(_ request: URLRequest) async throws -> String {
        try Self.text(of: try await reply(to: request))
    }

    private func reply(to request: URLRequest) async throws -> [String: Any] {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost:
                throw ModuleError("Can't reach DeepSeek", "There's no internet connection.")
            case .timedOut:
                throw ModuleError("DeepSeek took too long to reply",
                                  "Nothing came back in \(Int(request.timeoutInterval)) seconds.")
            default:
                throw ModuleError("Can't reach DeepSeek", error.localizedDescription)
            }
        }
        return try Self.reply(from: data, response: response)
    }

    func request(model: Model, messages: [[String: Any]], schema: [String: Any]? = nil, tools: [AgentTool] = [],
                 effort: String, maxTokens: Int, timeout: TimeInterval) throws -> URLRequest {
        guard let key = host?.secret("apiKey", for: Self.id), !key.isEmpty else {
            throw ModuleError("DeepSeek needs an API key",
                              "Make one on the DeepSeek platform, then add it in Settings → DeepSeek.")
        }
        var body: [String: Any] = [
            "model": model.id,
            "messages": messages,
            "max_tokens": max(1, min(maxTokens, model.maxOutputTokens)),
            "stream": false,
        ]
        if tools.isEmpty {
            body["reasoning_effort"] = effort
        } else {
            // With tools, thinking mode wants every earlier turn's reasoning
            // sent back with it. A conversation here keeps its turns as text,
            // so tools go without thinking rather than be refused.
            body["thinking"] = ["type": "disabled"]
        }
        if !tools.isEmpty { body["tools"] = tools.map { $0.openAIDefinition } }
        if schema != nil {
            // JSON mode: well-formed JSON, shaped by the schema in the system
            // prompt.
            body["response_format"] = ["type": "json_object"]
        }
        var request = URLRequest(url: Self.endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    // MARK: - Reading replies

    /// The reply as it came, or why it couldn't be had.
    static func reply(from data: Data, response: URLResponse) throws -> [String: Any] {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = ((json?["error"] as? [String: Any])?["message"] as? String)
            switch status {
            case 400: throw ModuleError("DeepSeek didn't accept the request", message)
            case 401: throw ModuleError("DeepSeek didn't accept the API key", "Check it in Settings → DeepSeek.")
            case 402: throw ModuleError("The DeepSeek account is out of balance", "Top it up on the DeepSeek platform.")
            case 404: throw ModuleError("DeepSeek doesn't recognise that model", message)
            case 422: throw ModuleError("That isn't something DeepSeek can send", message)
            case 429:
                let wait = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after")
                throw ModuleError("Too many requests to DeepSeek just now",
                                  wait.map { "Try again in \($0) seconds." } ?? message)
            case 500...: throw ModuleError("DeepSeek is busy or unavailable", message ?? "Try again shortly.")
            default: throw ModuleError("DeepSeek couldn't reply (HTTP \(status))", message)
            }
        }
        guard let json else { throw ModuleError("DeepSeek's reply couldn't be read") }
        return json
    }

    /// The reply's text: its message's content, without any code fencing.
    static func text(of json: [String: Any]) throws -> String {
        guard let choice = (json["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: Any] else {
            throw ModuleError("DeepSeek's reply couldn't be read")
        }
        let finish = choice["finish_reason"] as? String
        if finish == "length" {
            throw ModuleError("DeepSeek's reply was cut off",
                              "It ran past its length limit; ask for something shorter.")
        }
        if finish == "content_filter" {
            throw ModuleError("DeepSeek declined this request", "Its safety filter stopped the reply.")
        }
        let text = stripFence(message["content"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ModuleError("DeepSeek's reply was empty") }
        return text
    }

    /// "```json\n{…}\n```" → "{…}", which models return even in JSON mode.
    static func stripFence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```"), let end = trimmed.range(of: "```", options: .backwards),
              end.lowerBound > trimmed.startIndex else { return text }
        var inner = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 3)..<end.lowerBound])
        if let newline = inner.firstIndex(of: "\n") { inner = String(inner[inner.index(after: newline)...]) }
        return inner
    }

    /// "DeepSeek Flash", "flash", "deepseek-flash" — or any other
    /// `deepseek-…` ID, passed through as written. "pro" is V4 Pro.
    static func model(named name: String) -> Model? {
        func key(_ text: String) -> String {
            text.lowercased()
                .replacingOccurrences(of: "deepseek", with: "")
                .replacingOccurrences(of: "v4", with: "")
                .filter { $0.isLetter || $0.isNumber }
        }
        let wanted = key(name)
        if let known = models.first(where: { key($0.id) == wanted || key($0.alias) == wanted }) { return known }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("deepseek-"), !trimmed.contains(" ") {
            return Model(id: trimmed, alias: trimmed, title: trimmed, maxOutputTokens: 384_000)
        }
        return nil
    }

    private static func json(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func input(_ arguments: Any?) -> [String: Any] {
        if let object = arguments as? [String: Any] { return object }
        guard let text = arguments as? String, let data = text.data(using: .utf8) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}
