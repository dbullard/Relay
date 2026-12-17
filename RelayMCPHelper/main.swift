//
//  main.swift
//  relay-mcp
//
//  The small program an AI app starts to ask Relay questions. It speaks MCP with the AI app on
//  standard input and output, and passes each question to the open Relay. It has no dashboard
//  code of its own. Every use of the MCP SDK is in this file.
//

import Foundation
import MCP

let relay = RelayConnection()
let server = Server(
    info: Implementation(name: "relay", version: relay.version, title: "Relay"),
    instructions: AIToolCatalog.instructions
)

for tool in AIToolCatalog.tools {
    let schema = try JSONDecoder().decode(Value.self, from: Data(tool.inputSchemaJSON.utf8))
    let description = Tool(
        name: tool.name, description: tool.summary, inputSchema: schema, title: tool.title,
        annotations: .init(title: tool.title, readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)
    )
    await server.addTool(description) { [name = tool.name] arguments, context in
        do {
            let json = String(decoding: try JSONEncoder().encode(arguments), as: UTF8.self)
            let client = context.clientInfo.map { $0.title ?? $0.name } ?? "An AI app"
            return .text(try await relay.ask(name, argumentsJSON: json, client: client))
        } catch let problem as RelayConnection.Problem {
            return .text(problem.message, isError: true)
        }
    }
}

do {
    try await server.start(transport: StdioTransport())
    // Returns when the AI app closes.
    try await server.waitUntilFinished()
    exit(0)
} catch {
    FileHandle.standardError.write(Data("relay-mcp: \(error)\n".utf8))
    exit(1)
}
