import CoreFoundation
import Foundation

struct InspectedChatRequest: Sendable {
    let model: String?
    let isStreaming: Bool
    let forwardedBody: Data
}

enum ChatCompletionsRequestInspector {
    static func inspectAndPrepare(body: Data) -> InspectedChatRequest {
        guard !body.isEmpty,
              let rawObject = try? JSONSerialization.jsonObject(with: body),
              var json = rawObject as? [String: Any]
        else {
            return InspectedChatRequest(model: nil, isStreaming: false, forwardedBody: body)
        }

        let model = json["model"] as? String
        let isStreaming = isJSONBooleanTrue(json["stream"])

        guard isStreaming else {
            return InspectedChatRequest(model: model, isStreaming: false, forwardedBody: body)
        }

        var needsRewrite = false
        if var existingOptions = json["stream_options"] as? [String: Any] {
            if existingOptions["include_usage"] == nil || existingOptions["include_usage"] is NSNull {
                existingOptions["include_usage"] = true
                json["stream_options"] = existingOptions
                needsRewrite = true
            }
        } else {
            json["stream_options"] = ["include_usage": true]
            needsRewrite = true
        }

        guard needsRewrite,
              let rewritten = try? JSONSerialization.data(withJSONObject: json)
        else {
            return InspectedChatRequest(model: model, isStreaming: true, forwardedBody: body)
        }

        return InspectedChatRequest(model: model, isStreaming: true, forwardedBody: rewritten)
    }

    private static func isJSONBooleanTrue(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID() && number.boolValue
    }
}
