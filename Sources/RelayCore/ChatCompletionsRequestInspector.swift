import Foundation

enum ChatCompletionsRequestInspector {
    /// Injects `stream_options.include_usage = true` into a streaming Chat Completions JSON
    /// payload without overwriting an explicit client choice. Returns `true` if `json` was modified.
    static func injectStreamUsageIfNeeded(into json: inout [String: Any]) -> Bool {
        if var existingOptions = json["stream_options"] as? [String: Any] {
            if existingOptions["include_usage"] == nil || existingOptions["include_usage"] is NSNull {
                existingOptions["include_usage"] = true
                json["stream_options"] = existingOptions
                return true
            }
            return false
        }
        json["stream_options"] = ["include_usage": true]
        return true
    }
}
