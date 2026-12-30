@testable import KeybowAI
import KeybowKit
import XCTest

/// Answers with canned chat-completions responses and keeps the requests:
/// nothing leaves the Mac.
private final class DeepSeekStubTransport: HTTPTransport, @unchecked Sendable {
    var status = 200
    var headers: [String: String] = [:]
    var body: Any = DeepSeekStubTransport.reply("Hello")
    /// Answered in turn, before `body`.
    var bodies: [Any] = []
    var error: Error?
    private(set) var requests: [URLRequest] = []

    static func reply(_ text: String, finish: String = "stop") -> [String: Any] {
        ["choices": [["index": 0, "message": ["role": "assistant", "content": text], "finish_reason": finish]]]
    }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        if let error { throw error }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        return (try JSONSerialization.data(withJSONObject: bodies.isEmpty ? body : bodies.removeFirst()), response)
    }
}

final class DeepSeekModuleTests: XCTestCase {
    private func module(key: String? = "sk-test", model: String? = nil) -> (DeepSeekModule, DeepSeekStubTransport) {
        let transport = DeepSeekStubTransport()
        let host = MemoryModuleHost()
        host.set(key, for: "apiKey", of: DeepSeekModule.id, secret: true)
        host.set(model, for: "model", of: DeepSeekModule.id)
        let module = DeepSeekModule(transport: transport)
        module.start(host: host)
        return (module, transport)
    }

    private func sent(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private func assertFails(_ ask: () async throws -> String, message: String, detail: String? = nil,
                             file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await ask()
            XCTFail("expected “\(message)”", file: file, line: line)
        } catch let error as ModuleError {
            XCTAssertEqual(error.message, message, file: file, line: line)
            if let detail { XCTAssertEqual(error.detail, detail, file: file, line: line) }
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
    }

    // MARK: - The request

    func testAskSendsTheSystemAndUserMessagesWithABearerKey() async throws {
        let (module, transport) = module()
        let reply = try await module.ask(system: "You write rules.", prompt: "Find the temperature",
                                         schema: nil, effort: nil, maxTokens: nil, timeout: nil)
        XCTAssertEqual(reply, "Hello")

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.deepseek.com/chat/completions")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"), "Bearer sk-test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "content-type"), "application/json")

        let body = try sent(request)
        XCTAssertEqual(body["model"] as? String, "deepseek-flash")
        XCTAssertEqual(body["max_tokens"] as? Int, 8_000)
        XCTAssertEqual(body["reasoning_effort"] as? String, "high", "the Settings window's effort")
        XCTAssertNil(body["thinking"], "thinking is left on, at that effort")
        XCTAssertEqual(body["stream"] as? Bool, false)
        XCTAssertNil(body["response_format"])
        XCTAssertNil(body["tools"])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["system", "user"])
        XCTAssertEqual(messages.first?["content"] as? String, "You write rules.")
        XCTAssertEqual(messages.last?["content"] as? String, "Find the temperature")
    }

    func testASchemaAsksForJSONAndDescribesItInTheSystemPrompt() async throws {
        let (module, transport) = module()
        transport.body = DeepSeekStubTransport.reply("```json\n{\"found\": true}\n```")
        let schema: [String: Any] = ["type": "object", "properties": ["found": ["type": "boolean"]],
                                     "required": ["found"], "additionalProperties": false]
        let reply = try await module.ask(system: "Write a rule.", prompt: "The temperature",
                                         schema: schema, effort: nil, maxTokens: nil, timeout: nil)
        XCTAssertEqual(reply, #"{"found": true}"#, "code fencing is taken off")

        let body = try sent(XCTUnwrap(transport.requests.first))
        XCTAssertEqual((body["response_format"] as? [String: String])?["type"], "json_object")
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let system = try XCTUnwrap(messages.first?["content"] as? String)
        XCTAssertTrue(system.contains("Reply with a single JSON object"))
        XCTAssertTrue(system.contains("\"found\""))
    }

    func testItsSettingsChooseTheModelAndTheEffort() async throws {
        let (module, transport) = module(model: "pro")
        _ = try await module.ask(system: "S", prompt: "P", schema: nil, effort: "medium", maxTokens: 500_000, timeout: nil)
        let body = try sent(XCTUnwrap(transport.requests.first))
        XCTAssertEqual(body["model"] as? String, "deepseek-v4-pro")
        XCTAssertEqual(body["max_tokens"] as? Int, 384_000, "the model's own limit")
        XCTAssertEqual(body["reasoning_effort"] as? String, "high", "a caller's medium is DeepSeek's high")
    }

    func testALowerSettingIsRaisedForACallerThatAsksForMore() async throws {
        let transport = DeepSeekStubTransport()
        let host = MemoryModuleHost()
        host.set("sk-test", for: "apiKey", of: DeepSeekModule.id, secret: true)
        host.set("low", for: "effort", of: DeepSeekModule.id)
        let module = DeepSeekModule(transport: transport)
        module.start(host: host)

        _ = try await module.ask(system: "S", prompt: "P", schema: nil, effort: "max", maxTokens: nil, timeout: nil)
        XCTAssertEqual(try sent(XCTUnwrap(transport.requests.first))["reasoning_effort"] as? String, "max")
        _ = try await module.ask(system: "S", prompt: "P", schema: nil, effort: nil, maxTokens: nil, timeout: nil)
        XCTAssertEqual(try sent(XCTUnwrap(transport.requests.last))["reasoning_effort"] as? String, "low")
    }

    // MARK: - Tools

    func testItUsesItsToolsThenReplies() async throws {
        let (module, transport) = module()
        transport.bodies = [
            ["choices": [["index": 0, "message": [
                "role": "assistant", "content": NSNull(),
                "tool_calls": [["id": "call_1", "type": "function",
                                "function": ["name": "music_library", "arguments": #"{"list":"genres"}"#]]],
            ], "finish_reason": "tool_calls"]]],
            DeepSeekStubTransport.reply("Here's your tree."),
        ]
        let heard = Heard()
        let tool = AgentTool(["name": "music_library", "description": "The library.",
                              "input_schema": ["type": "object"]]) { input in
            heard.list = input["list"] as? String
            return "1. Jazz"
        }
        let reply = try await module.converse(system: "Design trees.",
                                              turns: [("user", "My top genres, please")],
                                              tools: [tool], effort: nil, maxTokens: nil, timeout: nil)
        XCTAssertEqual(reply, "Here's your tree.")
        XCTAssertEqual(heard.list, "genres")
        XCTAssertEqual(transport.requests.count, 2)

        let first = try sent(transport.requests[0])
        XCTAssertEqual((first["thinking"] as? [String: String])?["type"], "disabled",
                       "tools go without thinking, whose reasoning the conversation doesn't keep")
        XCTAssertNil(first["reasoning_effort"])
        let tools = try XCTUnwrap(first["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.first?["type"] as? String, "function")
        let function = try XCTUnwrap(tools.first?["function"] as? [String: Any])
        XCTAssertEqual(function["name"] as? String, "music_library")
        XCTAssertNotNil(function["parameters"])

        let messages = try XCTUnwrap(try sent(transport.requests[1])["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["system", "user", "assistant", "tool"])
        let assistant = messages[2]
        XCTAssertEqual((assistant["tool_calls"] as? [[String: Any]])?.first?["id"] as? String, "call_1")
        XCTAssertTrue(assistant["content"] is NSNull)
        let result = messages[3]
        XCTAssertEqual(result["tool_call_id"] as? String, "call_1")
        XCTAssertEqual(result["content"] as? String, "1. Jazz")
    }

    func testAFailingToolIsToldOfAndAnEndlessOneStops() async throws {
        let (module, transport) = module()
        transport.body = ["choices": [["index": 0, "message": [
            "role": "assistant", "content": NSNull(),
            "tool_calls": [["id": "c", "type": "function", "function": ["name": "look", "arguments": "{}"]]],
        ], "finish_reason": "tool_calls"]]]
        let tool = AgentTool(["name": "look", "description": "", "input_schema": ["type": "object"]]) { _ in
            throw ModuleError("The library can't be read")
        }
        await assertFails({
            try await module.converse(system: "S", turns: [("user", "Hi")], tools: [tool],
                                      effort: nil, maxTokens: nil, timeout: nil)
        }, message: "DeepSeek kept looking things up without replying")
        XCTAssertEqual(transport.requests.count, DeepSeekModule.toolRounds)
        let messages = try XCTUnwrap(try sent(transport.requests[1])["messages"] as? [[String: Any]])
        let result = try XCTUnwrap(messages.last)
        XCTAssertEqual(result["role"] as? String, "tool")
        XCTAssertEqual(result["content"] as? String, "The library can't be read")
    }

    // MARK: - What can go wrong

    func testNoKeyAndServerErrorsSayWhatToDo() async {
        await assertFails({ try await self.module(key: nil).0.ask(system: "S", prompt: "P", schema: nil,
                                                                  effort: nil, maxTokens: nil, timeout: nil) },
                          message: "DeepSeek needs an API key")

        let transport = DeepSeekStubTransport()
        transport.status = 401
        transport.body = ["error": ["message": "Authentication Fails"]]
        let module = DeepSeekModule(transport: transport)
        let host = MemoryModuleHost()
        host.set("sk-test", for: "apiKey", of: DeepSeekModule.id, secret: true)
        module.start(host: host)
        await assertFails({ try await module.ask(system: "S", prompt: "P", schema: nil,
                                                 effort: nil, maxTokens: nil, timeout: nil) },
                          message: "DeepSeek didn't accept the API key", detail: "Check it in Settings → DeepSeek.")
    }

    func testACutOffReplyIsSaidToBe() async {
        let (module, transport) = module()
        transport.body = DeepSeekStubTransport.reply("Half a thought", finish: "length")
        await assertFails({ try await module.ask(system: "S", prompt: "P", schema: nil,
                                                 effort: nil, maxTokens: nil, timeout: nil) },
                          message: "DeepSeek's reply was cut off")
    }

    func testModelNames() {
        XCTAssertEqual(DeepSeekModule.model(named: "DeepSeek Flash")?.id, "deepseek-flash")
        XCTAssertEqual(DeepSeekModule.model(named: "flash")?.id, "deepseek-flash")
        XCTAssertEqual(DeepSeekModule.model(named: "pro")?.id, "deepseek-v4-pro")
        XCTAssertEqual(DeepSeekModule.model(named: "deepseek-v4-pro")?.id, "deepseek-v4-pro")
        XCTAssertEqual(DeepSeekModule.model(named: "deepseek-future-9")?.id, "deepseek-future-9", "passed through")
        XCTAssertNil(DeepSeekModule.model(named: "claude-opus-5"))
    }

    func testItIsAnAgentProvider() {
        let (module, _) = module()
        let providers = [module as any AgentProvider]
        XCTAssertEqual(providers.map { $0.providerID }, ["deepseek"])
        XCTAssertEqual(providers.map { $0.providerName }, ["DeepSeek"])
        XCTAssertTrue(module.isReady)
    }
}

/// What a tool was asked, from off the main actor.
private final class Heard: @unchecked Sendable {
    var list: String?
}
