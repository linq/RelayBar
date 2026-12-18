import CoreFoundation
import Foundation

struct InspectedRequestBody: Sendable {
    let model: String?
    let isStreaming: Bool
}

struct PreparedRequestBody: Sendable {
    let data: Data
    let parameterOverrideSummary: String?
}

enum RequestBodyInspector {
    static func inspect(body: Data) -> InspectedRequestBody {
        guard !body.isEmpty,
              let rawObject = try? JSONSerialization.jsonObject(with: body),
              let json = rawObject as? [String: Any]
        else {
            return InspectedRequestBody(model: nil, isStreaming: false)
        }

        let model = json["model"] as? String
        let isStreaming = isJSONBooleanTrue(json["stream"])
        return InspectedRequestBody(model: model, isStreaming: isStreaming)
    }

    static func prepareForwardedBody(
        body: Data,
        protocolKind: RelayProtocol,
        isCountTokens: Bool,
        upstreamType: UpstreamType,
        requestedModel: String?,
        rewrittenModel: String?,
        parameterOverrideRules: [ParameterOverrideRule] = []
    ) -> PreparedRequestBody {
        guard !body.isEmpty,
              let rawObject = try? JSONSerialization.jsonObject(with: body),
              var json = rawObject as? [String: Any]
        else {
            return PreparedRequestBody(data: body, parameterOverrideSummary: nil)
        }

        var needsRewrite = false

        if let rewrittenModel, !rewrittenModel.isEmpty {
            if (json["model"] as? String) != rewrittenModel {
                json["model"] = rewrittenModel
                needsRewrite = true
            }
        }

        var overrideSummary: String?
        if !isCountTokens, !parameterOverrideRules.isEmpty {
            let result = ParameterOverrideEngine.apply(
                rules: parameterOverrideRules,
                to: &json,
                requestedModel: requestedModel,
                effectiveModel: rewrittenModel ?? requestedModel,
                upstreamType: upstreamType,
                protocolKind: protocolKind
            )
            if result.modified {
                needsRewrite = true
                overrideSummary = result.summary
            }
        }

        if protocolKind == .openAIChatCompletions,
           !isCountTokens,
           isJSONBooleanTrue(json["stream"]),
           ChatCompletionsRequestInspector.injectStreamUsageIfNeeded(into: &json)
        {
            needsRewrite = true
        }

        guard needsRewrite,
              let rewritten = try? JSONSerialization.data(withJSONObject: json)
        else {
            return PreparedRequestBody(data: body, parameterOverrideSummary: nil)
        }

        return PreparedRequestBody(data: rewritten, parameterOverrideSummary: overrideSummary)
    }

    private static func isJSONBooleanTrue(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID() && number.boolValue
    }
}
