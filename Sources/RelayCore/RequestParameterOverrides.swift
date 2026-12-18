import Foundation

public enum JSONValue: Sendable, Equatable, Hashable, Codable {
    case bool(Bool)
    case integer(Int64)
    case number(Double)
    case string(String)
    case null
    case object([String: JSONValue])
    case array([JSONValue])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolValue = try? container.decode(Bool.self) {
            self = .bool(boolValue)
        } else if let intValue = try? container.decode(Int64.self) {
            self = .integer(intValue)
        } else if let doubleValue = try? container.decode(Double.self) {
            self = .number(doubleValue)
        } else if let stringValue = try? container.decode(String.self) {
            self = .string(stringValue)
        } else if let arrayValue = try? container.decode([JSONValue].self) {
            self = .array(arrayValue)
        } else if let objectValue = try? container.decode([String: JSONValue].self) {
            self = .object(objectValue)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value):
            try container.encode(value)
        case .integer(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        case .object(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        }
    }

    public func toFoundationObject() -> Any {
        switch self {
        case .bool(let value):
            return value
        case .integer(let value):
            return NSNumber(value: value)
        case .number(let value):
            return NSNumber(value: value)
        case .string(let value):
            return value
        case .null:
            return NSNull()
        case .object(let dict):
            return dict.mapValues { $0.toFoundationObject() }
        case .array(let items):
            return items.map { $0.toFoundationObject() }
        }
    }

    public var typeLabel: String {
        switch self {
        case .bool: return "Bool"
        case .integer, .number: return "Number"
        case .string: return "String"
        case .null: return "Null"
        case .object: return "Object"
        case .array: return "Array"
        }
    }

    public var compactJSONString: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode([self]),
              let encoded = String(data: data, encoding: .utf8),
              encoded.count >= 2,
              encoded.first == "[",
              encoded.last == "]"
        else {
            return "null"
        }
        return String(encoded.dropFirst().dropLast())
    }

    public static func parseJSONFragment(_ rawText: String) throws -> JSONValue {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ParameterOverrideValidationError.invalidJSONValue("Value cannot be empty")
        }
        let wrapped = "[\(trimmed)]"
        guard let data = wrapped.data(using: .utf8) else {
            throw ParameterOverrideValidationError.invalidJSONValue("Invalid UTF-8 text")
        }
        let decoded: [JSONValue]
        do {
            decoded = try JSONDecoder().decode([JSONValue].self, from: data)
        } catch {
            throw ParameterOverrideValidationError.invalidJSONValue(
                "Invalid JSON literal (examples: false, 0.2, \"low\", {\"type\":\"disabled\"})"
            )
        }
        guard decoded.count == 1, let first = decoded.first else {
            throw ParameterOverrideValidationError.invalidJSONValue("Expected a single JSON value")
        }
        return first
    }
}

public enum ParameterMatchTarget: String, Sendable, Equatable, Hashable, Codable, CaseIterable, Identifiable {
    case effectiveModel = "effective_model"
    case requestedModel = "requested_model"

    public var id: String { rawValue }
}

public enum ParameterOperationKind: String, Sendable, Equatable, Hashable, Codable, CaseIterable, Identifiable {
    case set = "set"
    case setIfAbsent = "set_if_absent"
    case remove = "remove"

    public var id: String { rawValue }
}

public struct ParameterOverrideOperation: Sendable, Equatable, Hashable, Codable, Identifiable {
    public var id: String
    public var path: String
    public var kind: ParameterOperationKind
    public var value: JSONValue?

    public init(
        id: String = UUID().uuidString,
        path: String,
        kind: ParameterOperationKind = .set,
        value: JSONValue? = nil
    ) {
        self.id = id
        self.path = path
        self.kind = kind
        self.value = kind == .remove ? nil : value
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case path
        case kind
        case value
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        let path = try container.decode(String.self, forKey: .path)
        let kind = try container.decodeIfPresent(ParameterOperationKind.self, forKey: .kind) ?? .set
        let value = try container.decodeIfPresent(JSONValue.self, forKey: .value)
        self.init(id: id, path: path, kind: kind, value: value)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(path, forKey: .path)
        try container.encode(kind, forKey: .kind)
        if kind != .remove {
            try container.encodeIfPresent(value, forKey: .value)
        }
    }

    public var compactDescription: String {
        let cleanPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .set:
            let val = value?.compactJSONString ?? "null"
            return "\(cleanPath)=\(Self.truncateValue(val))"
        case .setIfAbsent:
            let val = value?.compactJSONString ?? "null"
            return "\(cleanPath)?=\(Self.truncateValue(val))"
        case .remove:
            return "-\(cleanPath)"
        }
    }

    private static func truncateValue(_ value: String, maxLength: Int = 36) -> String {
        guard value.count > maxLength else { return value }
        return String(value.prefix(maxLength - 1)) + "…"
    }
}

public struct ParameterOverrideRule: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var name: String?
    public var pattern: String
    public var matchTarget: ParameterMatchTarget
    public var upstreamType: UpstreamType?
    public var protocolKind: RelayProtocol?
    public var bodyOperations: [ParameterOverrideOperation]
    public var isEnabled: Bool

    public init(
        id: String = UUID().uuidString,
        name: String? = nil,
        pattern: String,
        matchTarget: ParameterMatchTarget = .effectiveModel,
        upstreamType: UpstreamType? = nil,
        protocolKind: RelayProtocol? = nil,
        bodyOperations: [ParameterOverrideOperation] = [],
        isEnabled: Bool = true
    ) {
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.name = (trimmedName?.isEmpty == false) ? trimmedName : nil
        self.pattern = pattern
        self.matchTarget = matchTarget
        self.upstreamType = upstreamType
        self.protocolKind = protocolKind
        self.bodyOperations = bodyOperations
        self.isEnabled = isEnabled
    }

    public var displayLabel: String {
        if let name, !name.isEmpty {
            return name
        }
        return pattern
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case pattern
        case matchTarget
        case upstreamType
        case protocolKind
        case bodyOperations
        case isEnabled
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        let name = try container.decodeIfPresent(String.self, forKey: .name)
        let pattern = try container.decode(String.self, forKey: .pattern)
        let matchTarget = try container.decodeIfPresent(ParameterMatchTarget.self, forKey: .matchTarget) ?? .effectiveModel
        let upstreamType = try container.decodeIfPresent(UpstreamType.self, forKey: .upstreamType)
        let protocolKind = try container.decodeIfPresent(RelayProtocol.self, forKey: .protocolKind)
        let bodyOperations = try container.decodeIfPresent([ParameterOverrideOperation].self, forKey: .bodyOperations) ?? []
        let isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.init(
            id: id,
            name: name,
            pattern: pattern,
            matchTarget: matchTarget,
            upstreamType: upstreamType,
            protocolKind: protocolKind,
            bodyOperations: bodyOperations,
            isEnabled: isEnabled
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encode(pattern, forKey: .pattern)
        try container.encode(matchTarget, forKey: .matchTarget)
        try container.encodeIfPresent(upstreamType, forKey: .upstreamType)
        try container.encodeIfPresent(protocolKind, forKey: .protocolKind)
        try container.encode(bodyOperations, forKey: .bodyOperations)
        try container.encode(isEnabled, forKey: .isEnabled)
    }
}

public enum ParameterOverrideValidationError: Error, Sendable, Equatable, LocalizedError {
    case emptyPath
    case invalidPathSyntax(String)
    case reservedPath(String)
    case missingValue(path: String)
    case invalidJSONValue(String)

    public var errorDescription: String? {
        switch self {
        case .emptyPath:
            return "Parameter path cannot be empty"
        case .invalidPathSyntax(let path):
            return "Invalid parameter path '\(path)'"
        case .reservedPath(let key):
            return "Parameter '\(key)' is reserved by the gateway and cannot be overridden"
        case .missingValue(let path):
            return "Parameter '\(path)' requires a JSON value"
        case .invalidJSONValue(let detail):
            return detail
        }
    }
}

public struct AppliedParameterOverride: Sendable, Equatable, Hashable, Codable {
    public let ruleID: String
    public let ruleLabel: String
    public let path: String
    public let kind: ParameterOperationKind
    public let valueSummary: String?

    public init(
        ruleID: String,
        ruleLabel: String,
        path: String,
        kind: ParameterOperationKind,
        valueSummary: String?
    ) {
        self.ruleID = ruleID
        self.ruleLabel = ruleLabel
        self.path = path
        self.kind = kind
        self.valueSummary = valueSummary
    }

    public var compactToken: String {
        switch kind {
        case .set:
            return "\(path)=\(valueSummary ?? "null")"
        case .setIfAbsent:
            return "\(path)?=\(valueSummary ?? "null")"
        case .remove:
            return "-\(path)"
        }
    }
}

public struct ParameterOverrideApplicationResult: Sendable, Equatable {
    public let modified: Bool
    public let applied: [AppliedParameterOverride]
    public let summary: String?

    public static let unchanged = ParameterOverrideApplicationResult(
        modified: false,
        applied: [],
        summary: nil
    )

    public init(
        modified: Bool,
        applied: [AppliedParameterOverride],
        summary: String?
    ) {
        self.modified = modified
        self.applied = applied
        self.summary = summary
    }
}

public struct ParameterOverridePreset: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let suggestedPattern: String?
    public let suggestedUpstreamType: UpstreamType?
    public let suggestedProtocolKind: RelayProtocol?
    public let operations: [ParameterOverrideOperation]

    public static let builtIn: [ParameterOverridePreset] = [
        ParameterOverridePreset(
            id: "disable-bailian-thinking",
            title: "Disable Bailian thinking (enable_thinking=false)",
            suggestedPattern: "qwen3*",
            suggestedUpstreamType: .bailian,
            suggestedProtocolKind: .openAIChatCompletions,
            operations: [
                ParameterOverrideOperation(
                    path: "enable_thinking",
                    kind: .set,
                    value: .bool(false)
                )
            ]
        ),
        ParameterOverridePreset(
            id: "disable-anthropic-thinking",
            title: "Disable Anthropic thinking",
            suggestedPattern: nil,
            suggestedUpstreamType: nil,
            suggestedProtocolKind: .anthropicMessages,
            operations: [
                ParameterOverrideOperation(
                    path: "thinking",
                    kind: .set,
                    value: .object(["type": .string("disabled")])
                )
            ]
        ),
        ParameterOverridePreset(
            id: "responses-reasoning-low",
            title: "Responses reasoning effort = low",
            suggestedPattern: nil,
            suggestedUpstreamType: nil,
            suggestedProtocolKind: .openAIResponses,
            operations: [
                ParameterOverrideOperation(
                    path: "reasoning.effort",
                    kind: .set,
                    value: .string("low")
                )
            ]
        ),
        ParameterOverridePreset(
            id: "strip-reasoning-effort",
            title: "Remove reasoning_effort",
            suggestedPattern: nil,
            suggestedUpstreamType: nil,
            suggestedProtocolKind: nil,
            operations: [
                ParameterOverrideOperation(
                    path: "reasoning_effort",
                    kind: .remove,
                    value: nil
                )
            ]
        ),
    ]
}

public enum ParameterOverrideEngine {
    public static let reservedRootKeys: Set<String> = [
        "model",
        "stream",
        "type",
    ]

    private static let maxSummaryValueChars = 48
    private static let maxSummaryTotalChars = 240

    public static func validatePath(_ rawPath: String) -> Result<[String], ParameterOverrideValidationError> {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.emptyPath)
        }
        let segments = trimmed.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard !segments.isEmpty else {
            return .failure(.emptyPath)
        }
        for segment in segments {
            let clean = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty || clean != segment {
                return .failure(.invalidPathSyntax(trimmed))
            }
        }
        let rootLower = segments[0].lowercased()
        if reservedRootKeys.contains(rootLower) {
            return .failure(.reservedPath(segments[0]))
        }
        return .success(segments)
    }

    public static func validateOperation(_ operation: ParameterOverrideOperation) -> ParameterOverrideValidationError? {
        switch validatePath(operation.path) {
        case .failure(let error):
            return error
        case .success:
            break
        }
        if operation.kind != .remove, operation.value == nil {
            return .missingValue(path: operation.path.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    public static func matchingRules(
        in rules: [ParameterOverrideRule],
        requestedModel: String?,
        effectiveModel: String?,
        upstreamType: UpstreamType,
        protocolKind: RelayProtocol
    ) -> [ParameterOverrideRule] {
        rules.filter { rule in
            guard rule.isEnabled else { return false }
            if let expectedUpstream = rule.upstreamType, expectedUpstream != upstreamType {
                return false
            }
            if let expectedProtocol = rule.protocolKind, expectedProtocol != protocolKind {
                return false
            }
            let modelToMatch: String?
            switch rule.matchTarget {
            case .effectiveModel:
                modelToMatch = (effectiveModel?.isEmpty == false) ? effectiveModel : requestedModel
            case .requestedModel:
                modelToMatch = requestedModel
            }
            guard let model = modelToMatch, !model.isEmpty else {
                return false
            }
            return RelayRouter.patternMatches(rule.pattern, model: model)
        }
    }

    public static func apply(
        rules: [ParameterOverrideRule],
        to json: inout [String: Any],
        requestedModel: String?,
        effectiveModel: String?,
        upstreamType: UpstreamType,
        protocolKind: RelayProtocol
    ) -> ParameterOverrideApplicationResult {
        let matched = matchingRules(
            in: rules,
            requestedModel: requestedModel,
            effectiveModel: effectiveModel,
            upstreamType: upstreamType,
            protocolKind: protocolKind
        )
        guard !matched.isEmpty else {
            return .unchanged
        }

        var modified = false
        var appliedByOrder: [AppliedParameterOverride] = []

        for rule in matched {
            for op in rule.bodyOperations {
                guard case .success(let segments) = validatePath(op.path) else {
                    continue
                }
                let normalizedPath = segments.joined(separator: ".")
                let didChange: Bool
                let valueSummary: String?

                switch op.kind {
                case .set:
                    guard let value = op.value else { continue }
                    didChange = setValue(value.toFoundationObject(), at: segments[...], in: &json)
                    valueSummary = truncate(value.compactJSONString, limit: maxSummaryValueChars)

                case .setIfAbsent:
                    guard let value = op.value else { continue }
                    didChange = setValueIfAbsent(value.toFoundationObject(), at: segments[...], in: &json)
                    valueSummary = truncate(value.compactJSONString, limit: maxSummaryValueChars)

                case .remove:
                    didChange = removeValue(at: segments[...], in: &json)
                    valueSummary = nil
                }

                if didChange {
                    modified = true
                    let entry = AppliedParameterOverride(
                        ruleID: rule.id,
                        ruleLabel: rule.displayLabel,
                        path: normalizedPath,
                        kind: op.kind,
                        valueSummary: valueSummary
                    )
                    if let existingIdx = appliedByOrder.firstIndex(where: { $0.path == normalizedPath }) {
                        appliedByOrder[existingIdx] = entry
                    } else {
                        appliedByOrder.append(entry)
                    }
                }
            }
        }

        guard modified, !appliedByOrder.isEmpty else {
            return .unchanged
        }

        let summary = buildSummary(from: appliedByOrder)
        return ParameterOverrideApplicationResult(
            modified: true,
            applied: appliedByOrder,
            summary: summary
        )
    }

    private static func setValue(
        _ value: Any,
        at segments: ArraySlice<String>,
        in dict: inout [String: Any]
    ) -> Bool {
        guard let key = segments.first else { return false }
        if segments.count == 1 {
            dict[key] = value
            return true
        }
        var child = (dict[key] as? [String: Any]) ?? [:]
        let changed = setValue(value, at: segments.dropFirst(), in: &child)
        dict[key] = child
        return changed
    }

    private static func setValueIfAbsent(
        _ value: Any,
        at segments: ArraySlice<String>,
        in dict: inout [String: Any]
    ) -> Bool {
        guard let key = segments.first else { return false }
        if segments.count == 1 {
            guard dict[key] == nil else { return false }
            dict[key] = value
            return true
        }
        if dict[key] == nil {
            var child: [String: Any] = [:]
            let changed = setValueIfAbsent(value, at: segments.dropFirst(), in: &child)
            if changed {
                dict[key] = child
            }
            return changed
        }
        guard var child = dict[key] as? [String: Any] else {
            return false
        }
        let changed = setValueIfAbsent(value, at: segments.dropFirst(), in: &child)
        if changed {
            dict[key] = child
        }
        return changed
    }

    private static func removeValue(
        at segments: ArraySlice<String>,
        in dict: inout [String: Any]
    ) -> Bool {
        guard let key = segments.first else { return false }
        if segments.count == 1 {
            return dict.removeValue(forKey: key) != nil
        }
        guard var child = dict[key] as? [String: Any] else {
            return false
        }
        let changed = removeValue(at: segments.dropFirst(), in: &child)
        if changed {
            dict[key] = child
        }
        return changed
    }

    private static func buildSummary(from applied: [AppliedParameterOverride]) -> String? {
        guard !applied.isEmpty else { return nil }
        let joined = applied.map(\.compactToken).joined(separator: ", ")
        return truncate(joined, limit: maxSummaryTotalChars)
    }

    private static func truncate(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit - 1)) + "…"
    }
}
