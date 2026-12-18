import Foundation
import SQLite3

public enum MetricsTimeRange: String, Sendable, Codable, Equatable, Hashable, CaseIterable, Identifiable {
    case today = "today"
    case last7Days = "7d"
    case last30Days = "30d"

    public var id: String { rawValue }

    public func dateInterval(now: Date, calendar: Calendar = .current) -> (start: Date, end: Date) {
        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday)
            ?? startOfToday.addingTimeInterval(86_400)
        switch self {
        case .today:
            return (startOfToday, endOfToday)
        case .last7Days:
            let start = calendar.date(byAdding: .day, value: -6, to: startOfToday)
                ?? startOfToday.addingTimeInterval(-6 * 86_400)
            return (start, endOfToday)
        case .last30Days:
            let start = calendar.date(byAdding: .day, value: -29, to: startOfToday)
                ?? startOfToday.addingTimeInterval(-29 * 86_400)
            return (start, endOfToday)
        }
    }
}

public struct UpstreamMetricsBreakdown: Sendable, Codable, Equatable, Identifiable {
    public let upstreamType: UpstreamType
    public let requestCount: Int
    public let successCount: Int
    public let errorCount: Int
    public let inputTokens: Int
    public let outputTokens: Int
    public let cachedTokens: Int
    public let averageTTFTMs: Double?
    public let averageTokensPerSecond: Double?

    public var id: String { upstreamType.rawValue }

    public var totalTokens: Int {
        inputTokens + outputTokens
    }

    enum CodingKeys: String, CodingKey {
        case upstreamType = "upstream_type"
        case requestCount = "request_count"
        case successCount = "success_count"
        case errorCount = "error_count"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cachedTokens = "cached_tokens"
        case averageTTFTMs = "average_ttft_ms"
        case averageTokensPerSecond = "average_tokens_per_second"
    }

    public init(
        upstreamType: UpstreamType,
        requestCount: Int,
        successCount: Int,
        errorCount: Int,
        inputTokens: Int,
        outputTokens: Int,
        cachedTokens: Int,
        averageTTFTMs: Double?,
        averageTokensPerSecond: Double?
    ) {
        self.upstreamType = upstreamType
        self.requestCount = requestCount
        self.successCount = successCount
        self.errorCount = errorCount
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedTokens = cachedTokens
        self.averageTTFTMs = averageTTFTMs
        self.averageTokensPerSecond = averageTokensPerSecond
    }
}

public struct ModelMetricsBreakdown: Sendable, Codable, Equatable, Identifiable {
    public let modelName: String
    public let upstreamType: UpstreamType
    public let requestCount: Int
    public let successCount: Int
    public let errorCount: Int
    public let inputTokens: Int
    public let outputTokens: Int
    public let cachedTokens: Int
    public let averageTTFTMs: Double?
    public let averageTokensPerSecond: Double?

    public var id: String { "\(upstreamType.rawValue)::\(modelName)" }

    public var totalTokens: Int {
        inputTokens + outputTokens
    }

    enum CodingKeys: String, CodingKey {
        case modelName = "model_name"
        case upstreamType = "upstream_type"
        case requestCount = "request_count"
        case successCount = "success_count"
        case errorCount = "error_count"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cachedTokens = "cached_tokens"
        case averageTTFTMs = "average_ttft_ms"
        case averageTokensPerSecond = "average_tokens_per_second"
    }

    public init(
        modelName: String,
        upstreamType: UpstreamType,
        requestCount: Int,
        successCount: Int,
        errorCount: Int,
        inputTokens: Int,
        outputTokens: Int,
        cachedTokens: Int,
        averageTTFTMs: Double?,
        averageTokensPerSecond: Double?
    ) {
        self.modelName = modelName
        self.upstreamType = upstreamType
        self.requestCount = requestCount
        self.successCount = successCount
        self.errorCount = errorCount
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedTokens = cachedTokens
        self.averageTTFTMs = averageTTFTMs
        self.averageTokensPerSecond = averageTokensPerSecond
    }
}

public struct OverviewMetricsSummary: Sendable, Codable, Equatable {
    public let timeRange: MetricsTimeRange
    public let generatedAt: Date
    public let totals: TodayMetricsSummary
    public let byUpstream: [UpstreamMetricsBreakdown]
    public let byModel: [ModelMetricsBreakdown]

    enum CodingKeys: String, CodingKey {
        case timeRange = "time_range"
        case generatedAt = "generated_at"
        case totals
        case byUpstream = "by_upstream"
        case byModel = "by_model"
    }

    public init(
        timeRange: MetricsTimeRange,
        generatedAt: Date,
        totals: TodayMetricsSummary,
        byUpstream: [UpstreamMetricsBreakdown],
        byModel: [ModelMetricsBreakdown]
    ) {
        self.timeRange = timeRange
        self.generatedAt = generatedAt
        self.totals = totals
        self.byUpstream = byUpstream
        self.byModel = byModel
    }

    public static func empty(for timeRange: MetricsTimeRange, generatedAt: Date = Date()) -> OverviewMetricsSummary {
        OverviewMetricsSummary(
            timeRange: timeRange,
            generatedAt: generatedAt,
            totals: .empty,
            byUpstream: [],
            byModel: []
        )
    }
}

public enum RequestStatusFilter: String, Sendable, Codable, Equatable, Hashable, CaseIterable, Identifiable {
    case all = "all"
    case success = "success"
    case error = "error"

    public var id: String { rawValue }
}

public enum RequestLogTimeRange: String, Sendable, Codable, Equatable, Hashable, CaseIterable, Identifiable {
    case today = "today"
    case last7Days = "7d"
    case last30Days = "30d"
    case all = "all"

    public var id: String { rawValue }

    public func dateInterval(now: Date, calendar: Calendar = .current) -> (start: Date, end: Date)? {
        switch self {
        case .today:
            return MetricsTimeRange.today.dateInterval(now: now, calendar: calendar)
        case .last7Days:
            return MetricsTimeRange.last7Days.dateInterval(now: now, calendar: calendar)
        case .last30Days:
            return MetricsTimeRange.last30Days.dateInterval(now: now, calendar: calendar)
        case .all:
            return nil
        }
    }
}

public struct RequestLogFilter: Sendable, Codable, Equatable, Hashable {
    public var upstreamType: UpstreamType?
    public var modelQuery: String?
    public var status: RequestStatusFilter
    public var timeRange: RequestLogTimeRange
    public var limit: Int
    public var offset: Int

    public init(
        upstreamType: UpstreamType? = nil,
        modelQuery: String? = nil,
        status: RequestStatusFilter = .all,
        timeRange: RequestLogTimeRange = .all,
        limit: Int = 200,
        offset: Int = 0
    ) {
        self.upstreamType = upstreamType
        self.modelQuery = modelQuery
        self.status = status
        self.timeRange = timeRange
        self.limit = limit
        self.offset = offset
    }
}

public struct RequestHistoryQueryResult: Sendable, Codable, Equatable {
    public let records: [RequestMetricRecord]
    public let totalCount: Int
    public let availableModels: [String]

    public init(
        records: [RequestMetricRecord],
        totalCount: Int,
        availableModels: [String]
    ) {
        self.records = records
        self.totalCount = totalCount
        self.availableModels = availableModels
    }

    public static let empty = RequestHistoryQueryResult(records: [], totalCount: 0, availableModels: [])
}

extension SQLiteMetricsStore {
    private static let cachedTokensSQLExpr =
        "COALESCE(cached_tokens, COALESCE(cache_read_tokens, 0) + COALESCE(cache_creation_tokens, 0))"
    private static let successPredicateSQL =
        "error_summary IS NULL AND status_code >= 200 AND status_code < 400"

    func overviewMetrics(
        range: MetricsTimeRange,
        now: Date,
        calendar: Calendar
    ) throws -> OverviewMetricsSummary {
        let interval = range.dateInterval(now: now, calendar: calendar)
        let startTs = interval.start.timeIntervalSince1970
        let endTs = interval.end.timeIntervalSince1970

        return try withOpenDatabase { db in
            let totals = try queryTotals(db: db, startTs: startTs, endTs: endTs)
            let byUpstream = try queryUpstreamBreakdowns(db: db, startTs: startTs, endTs: endTs)
            let byModel = try queryModelBreakdowns(db: db, startTs: startTs, endTs: endTs)
            return OverviewMetricsSummary(
                timeRange: range,
                generatedAt: now,
                totals: totals,
                byUpstream: byUpstream,
                byModel: byModel
            )
        }
    }

    private func queryTotals(
        db: OpaquePointer,
        startTs: Double,
        endTs: Double
    ) throws -> TodayMetricsSummary {
        let sql = """
        SELECT
            COUNT(*),
            COALESCE(SUM(CASE WHEN \(Self.successPredicateSQL) THEN 1 ELSE 0 END), 0),
            COALESCE(SUM(input_tokens), 0),
            COALESCE(SUM(output_tokens), 0),
            COALESCE(SUM(\(Self.cachedTokensSQLExpr)), 0),
            AVG(ttft_ms),
            AVG(tokens_per_second)
        FROM request_metrics
        WHERE created_at >= ? AND created_at < ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, startTs)
        sqlite3_bind_double(stmt, 2, endTs)

        guard sqlite3_step(stmt) == SQLITE_ROW else {
            throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
        }

        let total = Int(sqlite3_column_int64(stmt, 0))
        let successes = Int(sqlite3_column_int64(stmt, 1))
        return TodayMetricsSummary(
            requestCount: total,
            successCount: successes,
            errorCount: max(0, total - successes),
            inputTokens: Int(sqlite3_column_int64(stmt, 2)),
            outputTokens: Int(sqlite3_column_int64(stmt, 3)),
            cachedTokens: Int(sqlite3_column_int64(stmt, 4)),
            averageTTFTMs: Self.columnOptionalDouble(stmt, index: 5),
            averageTokensPerSecond: Self.columnOptionalDouble(stmt, index: 6)
        )
    }

    private func queryUpstreamBreakdowns(
        db: OpaquePointer,
        startTs: Double,
        endTs: Double
    ) throws -> [UpstreamMetricsBreakdown] {
        let sql = """
        SELECT
            upstream_type,
            COUNT(*) AS req_count,
            COALESCE(SUM(CASE WHEN \(Self.successPredicateSQL) THEN 1 ELSE 0 END), 0) AS ok_count,
            COALESCE(SUM(input_tokens), 0) AS in_toks,
            COALESCE(SUM(output_tokens), 0) AS out_toks,
            COALESCE(SUM(\(Self.cachedTokensSQLExpr)), 0) AS cached_toks,
            AVG(ttft_ms) AS avg_ttft,
            AVG(tokens_per_second) AS avg_tps
        FROM request_metrics
        WHERE created_at >= ? AND created_at < ?
        GROUP BY upstream_type
        ORDER BY req_count DESC, (in_toks + out_toks) DESC, upstream_type ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, startTs)
        sqlite3_bind_double(stmt, 2, endTs)

        var results: [UpstreamMetricsBreakdown] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let upstreamRaw = Self.columnString(stmt, index: 0)
                let upstream = UpstreamType(rawValue: upstreamRaw) ?? .openAI
                let total = Int(sqlite3_column_int64(stmt, 1))
                let successes = Int(sqlite3_column_int64(stmt, 2))
                results.append(
                    UpstreamMetricsBreakdown(
                        upstreamType: upstream,
                        requestCount: total,
                        successCount: successes,
                        errorCount: max(0, total - successes),
                        inputTokens: Int(sqlite3_column_int64(stmt, 3)),
                        outputTokens: Int(sqlite3_column_int64(stmt, 4)),
                        cachedTokens: Int(sqlite3_column_int64(stmt, 5)),
                        averageTTFTMs: Self.columnOptionalDouble(stmt, index: 6),
                        averageTokensPerSecond: Self.columnOptionalDouble(stmt, index: 7)
                    )
                )
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
            }
        }
        return results
    }

    private func queryModelBreakdowns(
        db: OpaquePointer,
        startTs: Double,
        endTs: Double
    ) throws -> [ModelMetricsBreakdown] {
        let sql = """
        SELECT
            COALESCE(NULLIF(requested_model, ''), NULLIF(mapped_model, ''), 'unknown') AS model_key,
            upstream_type,
            COUNT(*) AS req_count,
            COALESCE(SUM(CASE WHEN \(Self.successPredicateSQL) THEN 1 ELSE 0 END), 0) AS ok_count,
            COALESCE(SUM(input_tokens), 0) AS in_toks,
            COALESCE(SUM(output_tokens), 0) AS out_toks,
            COALESCE(SUM(\(Self.cachedTokensSQLExpr)), 0) AS cached_toks,
            AVG(ttft_ms) AS avg_ttft,
            AVG(tokens_per_second) AS avg_tps
        FROM request_metrics
        WHERE created_at >= ? AND created_at < ?
        GROUP BY model_key, upstream_type
        ORDER BY req_count DESC, (in_toks + out_toks) DESC, model_key ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, startTs)
        sqlite3_bind_double(stmt, 2, endTs)

        var results: [ModelMetricsBreakdown] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let modelName = Self.columnString(stmt, index: 0)
                let upstreamRaw = Self.columnString(stmt, index: 1)
                let upstream = UpstreamType(rawValue: upstreamRaw) ?? .openAI
                let total = Int(sqlite3_column_int64(stmt, 2))
                let successes = Int(sqlite3_column_int64(stmt, 3))
                results.append(
                    ModelMetricsBreakdown(
                        modelName: modelName,
                        upstreamType: upstream,
                        requestCount: total,
                        successCount: successes,
                        errorCount: max(0, total - successes),
                        inputTokens: Int(sqlite3_column_int64(stmt, 4)),
                        outputTokens: Int(sqlite3_column_int64(stmt, 5)),
                        cachedTokens: Int(sqlite3_column_int64(stmt, 6)),
                        averageTTFTMs: Self.columnOptionalDouble(stmt, index: 7),
                        averageTokensPerSecond: Self.columnOptionalDouble(stmt, index: 8)
                    )
                )
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
            }
        }
        return results
    }

    func queryHistory(
        filter: RequestLogFilter,
        now: Date,
        calendar: Calendar
    ) throws -> RequestHistoryQueryResult {
        let clampedLimit = max(0, filter.limit)
        let clampedOffset = max(0, filter.offset)

        return try withOpenDatabase { db in
            var clauses: [String] = []
            enum BindValue {
                case text(String)
                case double(Double)
            }
            var bindings: [BindValue] = []

            if let upstream = filter.upstreamType {
                clauses.append("upstream_type = ?")
                bindings.append(.text(upstream.rawValue))
            }

            if let rawQuery = filter.modelQuery?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawQuery.isEmpty
            {
                let escaped = rawQuery
                    .lowercased()
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "%", with: "\\%")
                    .replacingOccurrences(of: "_", with: "\\_")
                let pattern = "%\(escaped)%"
                clauses.append(
                    "(LOWER(COALESCE(requested_model, '')) LIKE ? ESCAPE '\\' OR LOWER(COALESCE(mapped_model, '')) LIKE ? ESCAPE '\\')"
                )
                bindings.append(.text(pattern))
                bindings.append(.text(pattern))
            }

            switch filter.status {
            case .all:
                break
            case .success:
                clauses.append("(\(Self.successPredicateSQL))")
            case .error:
                clauses.append("NOT (\(Self.successPredicateSQL))")
            }

            if let interval = filter.timeRange.dateInterval(now: now, calendar: calendar) {
                clauses.append("created_at >= ? AND created_at < ?")
                bindings.append(.double(interval.start.timeIntervalSince1970))
                bindings.append(.double(interval.end.timeIntervalSince1970))
            }

            let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")

            func bindWhereValues(to stmt: OpaquePointer) -> Int32 {
                var idx: Int32 = 1
                for value in bindings {
                    switch value {
                    case .text(let s):
                        bindText(stmt, index: idx, value: s)
                    case .double(let d):
                        sqlite3_bind_double(stmt, idx, d)
                    }
                    idx += 1
                }
                return idx
            }

            // 1. Total count matching filter
            let countSQL = "SELECT COUNT(*) FROM request_metrics \(whereClause);"
            var countStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, countSQL, -1, &countStmt, nil) == SQLITE_OK, let countStmt else {
                throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
            }
            defer { sqlite3_finalize(countStmt) }
            _ = bindWhereValues(to: countStmt)
            guard sqlite3_step(countStmt) == SQLITE_ROW else {
                throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
            }
            let totalCount = Int(sqlite3_column_int64(countStmt, 0))

            // 2. Paginated rows
            var rows: [RequestMetricRecord] = []
            if clampedLimit > 0 {
                let rowsSQL = """
                SELECT
                    id, created_at, protocol, transport, is_streaming, route,
                    upstream_type, account_id, requested_model, mapped_model,
                    status_code, input_tokens, output_tokens, cached_tokens,
                    cache_creation_tokens, cache_read_tokens,
                    ttft_ms, duration_ms, tokens_per_second, tokens_per_second_basis, error_summary,
                    parameter_override_summary
                FROM request_metrics
                \(whereClause)
                ORDER BY created_at DESC, rowid DESC
                LIMIT ? OFFSET ?;
                """
                var rowsStmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, rowsSQL, -1, &rowsStmt, nil) == SQLITE_OK, let rowsStmt else {
                    throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
                }
                defer { sqlite3_finalize(rowsStmt) }

                let nextIdx = bindWhereValues(to: rowsStmt)
                sqlite3_bind_int64(rowsStmt, nextIdx, Int64(clampedLimit))
                sqlite3_bind_int64(rowsStmt, nextIdx + 1, Int64(clampedOffset))

                while true {
                    let rc = sqlite3_step(rowsStmt)
                    if rc == SQLITE_ROW {
                        rows.append(Self.decodeRow(rowsStmt))
                    } else if rc == SQLITE_DONE {
                        break
                    } else {
                        throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
                    }
                }
            }

            // 3. Distinct available model names for filter suggestions
            let modelsSQL = """
            SELECT DISTINCT COALESCE(NULLIF(requested_model, ''), NULLIF(mapped_model, '')) AS model_name
            FROM request_metrics
            WHERE COALESCE(NULLIF(requested_model, ''), NULLIF(mapped_model, '')) IS NOT NULL
            ORDER BY model_name ASC;
            """
            var modelsStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, modelsSQL, -1, &modelsStmt, nil) == SQLITE_OK, let modelsStmt else {
                throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
            }
            defer { sqlite3_finalize(modelsStmt) }

            var availableModels: [String] = []
            while true {
                let rc = sqlite3_step(modelsStmt)
                if rc == SQLITE_ROW {
                    let name = Self.columnString(modelsStmt, index: 0)
                    if !name.isEmpty {
                        availableModels.append(name)
                    }
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
                }
            }

            return RequestHistoryQueryResult(
                records: rows,
                totalCount: totalCount,
                availableModels: availableModels
            )
        }
    }
}
