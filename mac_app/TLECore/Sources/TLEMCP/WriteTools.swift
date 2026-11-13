// Opt-in write tools. They are registered only when the host passes them in (`tle mcp
// --allow-writes`), and each call also checks a switch the user controls in the app's Settings,
// so turning it off there takes effect at once, without restarting the agent.

import Foundation
import MCP
import TLEModels

public enum TravelMCPWriteTools {
    /// Settings key (in the library's `settings` table) holding a JSON bool: may agents write?
    public static let allowWritesSettingKey = MCPSettings.allowWritesKey

    /// - Parameters:
    ///   - writesEnabled: read on every call; false makes the tool refuse.
    ///   - renamePlace: sets a manual place name; returns false when no place has that id.
    public static func tools(
        writesEnabled: @escaping @Sendable () -> Bool,
        renamePlace: @escaping @Sendable (_ id: Int64, _ name: String) throws -> Bool
    ) -> [MCPToolDefinition] {
        let annotations = Tool.Annotations(readOnlyHint: false, destructiveHint: false,
                                           idempotentHint: true, openWorldHint: false)
        let rename = Tool(
            name: "rename_place", title: "Rename a place",
            description: "Give a place a name of your choosing (stored as a manual name, so the app's "
                + "automatic place naming never overwrites it). Only changes the app's library, never the "
                + "photo files. Place ids change when places are rebuilt by a scan, so take the id from a "
                + "fresh list_places call. Only works while 'Allow agents to rename places' is on in the "
                + "app's Settings.",
            inputSchema: Schema.object([
                "place_id": Schema.integer("Place id from list_places."),
                "name": Schema.string("New name, 1-200 characters, e.g. 'Grandma's house'."),
            ], required: ["place_id", "name"]),
            annotations: annotations)

        return [MCPToolDefinition(tool: rename) { raw in
            guard writesEnabled() else {
                return TravelMCPServer.errorResult(
                    "Writing is turned off. The user can allow it in Travel Location Extractor → Settings → "
                    + "AI Agents → 'Allow agents to rename places'.")
            }
            let a = ToolArguments(raw)
            guard let id = try a.int("place_id") else { throw ToolArgumentError.missing("place_id") }
            guard let rawName = try a.string("name") else { throw ToolArgumentError.missing("name") }
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw ToolArgumentError("'name' must not be empty.") }
            guard name.count <= 200 else { throw ToolArgumentError("'name' must be at most 200 characters.") }
            guard try renamePlace(Int64(id), name) else {
                return TravelMCPServer.errorResult("No place with id \(id). Ids change after a scan; call list_places again.")
            }
            return try TravelMCPServer.jsonResult(RenameResult(placeID: Int64(id), name: name, renamed: true))
        }]
    }

    struct RenameResult: Encodable {
        let placeID: Int64
        let name: String
        let renamed: Bool
    }
}
