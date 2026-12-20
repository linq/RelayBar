import Foundation
import os
import SQLite3

public enum SQLiteMetricsStoreError: Error, Sendable {
    case openFailed(message: String)
    case statementFailed(message: String)
}

final class SQLiteMetricsStore: @unchecked Sendable {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private struct DBHandleBox: @unchecked Sendable {
        var handle: OpaquePointer?
    }

    private let dbURL: URL
    private let connection = OSAllocatedUnfairLock<DBHandleBox>(initialState: DBHandleBox())

    init(databaseURL: URL) throws {
        self.dbURL = databaseURL
        try openAndMigrate()
    }

    deinit {
        close()
    }

    func close() {
        connection.withLock { box in
            if let existing = box.handle {
                sqlite3_close_v2(existing)
                box.handle = nil
            }
        }
    }

    func insert(_ record: RequestMetricRecord) throws {
        try connection.withLock { box in
            let db = try requireOpenDB(box.handle)
            let sql = """
            INSERT OR REPLACE INTO request_metrics (
                id, created_at, protocol, transport, is_streaming, route,
                upstream_type, account_id, requested_model, mapped_model,
                status_code, input_tokens, output_tokens, cached_tokens,
                cache_creation_tokens, cache_read_tokens, reasoning_tokens,
                ttft_ms, duration_ms, tokens_per_second, tokens_per_second_basis, error_summary,
                parameter_override_summary
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
            }
            defer { sqlite3_finalize(stmt) }

            bindText(stmt, index: 1, value: record.id)
            sqlite3_bind_double(stmt, 2, record.createdAt.timeIntervalSince1970)
            bindText(stmt, index: 3, value: record.protocolKind.rawValue)
            bindText(stmt, index: 4, value: record.transport.rawValue)
            sqlite3_bind_int(stmt, 5, record.isStreaming ? 1 : 0)
            bindText(stmt, index: 6, value: record.route)
            bindText(stmt, index: 7, value: record.upstreamType.rawValue)
            bindText(stmt, index: 8, value: record.accountID)
            bindOptionalText(stmt, index: 9, value: record.requestedModel)
            bindOptionalText(stmt, index: 10, value: record.mappedModel)
            bindOptionalInt(stmt, index: 11, value: record.statusCode)
            bindOptionalInt(stmt, index: 12, value: record.inputTokens)
            bindOptionalInt(stmt, index: 13, value: record.outputTokens)
            bindOptionalInt(stmt, index: 14, value: record.cachedTokens)
            bindOptionalInt(stmt, index: 15, value: record.cacheCreationTokens)
            bindOptionalInt(stmt, index: 16, value: record.cacheReadTokens)
            bindOptionalInt(stmt, index: 17, value: record.reasoningTokens)
            bindOptionalDouble(stmt, index: 18, value: record.ttftMs)
            sqlite3_bind_double(stmt, 19, record.durationMs)
            bindOptionalDouble(stmt, index: 20, value: record.tokensPerSecond)
            bindOptionalText(stmt, index: 21, value: record.tokensPerSecondBasis?.rawValue)
            bindOptionalText(stmt, index: 22, value: record.errorSummary)
            bindOptionalText(stmt, index: 23, value: record.parameterOverrideSummary)

            let stepResult = sqlite3_step(stmt)
            guard stepResult == SQLITE_DONE else {
                throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
            }
        }
    }

    func fetchRecent(limit: Int) throws -> [RequestMetricRecord] {
        let clampedLimit = max(0, limit)
        guard clampedLimit > 0 else { return [] }

        return try connection.withLock { box in
            let db = try requireOpenDB(box.handle)
            let sql = """
            SELECT
                id, created_at, protocol, transport, is_streaming, route,
                upstream_type, account_id, requested_model, mapped_model,
                status_code, input_tokens, output_tokens, cached_tokens,
                cache_creation_tokens, cache_read_tokens, reasoning_tokens,
                ttft_ms, duration_ms, tokens_per_second, tokens_per_second_basis, error_summary,
                parameter_override_summary
            FROM request_metrics
            ORDER BY created_at DESC, rowid DESC
            LIMIT ?;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int64(stmt, 1, Int64(clampedLimit))

            var rows: [RequestMetricRecord] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    rows.append(Self.decodeRow(stmt))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
                }
            }
            return rows
        }
    }

    func todaySummary(startOfDay: Date, endOfDay: Date) throws -> TodayMetricsSummary {
        try todaySummaries(startOfDay: startOfDay, endOfDay: endOfDay).overall
    }

    func todaySummaries(
        startOfDay: Date,
        endOfDay: Date
    ) throws -> (overall: TodayMetricsSummary, byUpstream: [UpstreamType: TodayMetricsSummary]) {
        try connection.withLock { box in
            let db = try requireOpenDB(box.handle)
            return try queryMetricsSummaries(
                db: db,
                startTs: startOfDay.timeIntervalSince1970,
                endTs: endOfDay.timeIntervalSince1970
            )
        }
    }

    func queryMetricsSummary(
        db: OpaquePointer,
        startTs: Double,
        endTs: Double
    ) throws -> TodayMetricsSummary {
        try queryMetricsSummaries(db: db, startTs: startTs, endTs: endTs).overall
    }

    private struct MetricsSummaryAccumulator {
        var requestCount = 0
        var successCount = 0
        var rawInputTokens = 0
        var totalOutputTokens = 0
        var legacyCachedTokens = 0
        var uncachedInputTokens = 0
        var cacheReadTokens = 0
        var cacheWriteTokens = 0
        var reasoningTokens = 0
        var ttftValues: [Double] = []
        var ttftSum = 0.0
        var allSpeedSum = 0.0
        var allSpeedCount = 0
        var streamingGenSpeedSum = 0.0
        var streamingGenSpeedCount = 0
        var estimatedCostSum = 0.0
        var pricedRequestCount = 0
        var unpricedRequestCount = 0

        mutating func record(
            protocolKind: RelayProtocol,
            requestedModel: String?,
            mappedModel: String?,
            statusCode: Int?,
            errorSummary: String?,
            inputTokens: Int?,
            outputTokens: Int?,
            cachedTokens: Int?,
            cacheCreationTokens: Int?,
            cacheReadCol: Int?,
            reasoningCol: Int?,
            ttftMs: Double?,
            tokensPerSecond: Double?,
            basis: TokensPerSecondBasis?
        ) {
            requestCount += 1

            if errorSummary == nil, let statusCode, (200..<400).contains(statusCode) {
                successCount += 1
            }

            rawInputTokens += max(0, inputTokens ?? 0)
            totalOutputTokens += max(0, outputTokens ?? 0)
            if let cachedTokens {
                legacyCachedTokens += max(0, cachedTokens)
            } else {
                legacyCachedTokens += max(0, cacheReadCol ?? 0) + max(0, cacheCreationTokens ?? 0)
            }

            let normalized = NormalizedTokenUsage.normalize(
                protocolKind: protocolKind,
                inputTokens: inputTokens,
                outputTokens: outputTokens,
                cachedTokens: cachedTokens,
                cacheCreationTokens: cacheCreationTokens,
                cacheReadTokens: cacheReadCol,
                reasoningTokens: reasoningCol
            )
            uncachedInputTokens += normalized.uncachedInputTokens
            cacheReadTokens += normalized.cacheReadTokens
            cacheWriteTokens += normalized.cacheWriteTokens
            reasoningTokens += normalized.reasoningTokens

            if normalized.totalTokens > 0 {
                if let cost = ModelPricingCatalog.estimateCostUSD(
                    mappedModel: mappedModel,
                    requestedModel: requestedModel,
                    usage: normalized
                ) {
                    estimatedCostSum += cost
                    pricedRequestCount += 1
                } else {
                    unpricedRequestCount += 1
                }
            }

            if let ttftMs {
                ttftValues.append(ttftMs)
                ttftSum += ttftMs
            }

            if let tokensPerSecond {
                allSpeedSum += tokensPerSecond
                allSpeedCount += 1
                if basis == .generationWindow {
                    streamingGenSpeedSum += tokensPerSecond
                    streamingGenSpeedCount += 1
                }
            }
        }

        func build() -> TodayMetricsSummary {
            let avgTTFT: Double? = ttftValues.isEmpty ? nil : (ttftSum / Double(ttftValues.count))
            let medianTTFT: Double? = {
                guard !ttftValues.isEmpty else { return nil }
                let sorted = ttftValues.sorted()
                let mid = sorted.count / 2
                if sorted.count % 2 == 1 {
                    return sorted[mid]
                }
                return (sorted[mid - 1] + sorted[mid]) / 2.0
            }()

            let avgTPS: Double? = allSpeedCount > 0 ? (allSpeedSum / Double(allSpeedCount)) : nil
            let streamingAvgTPS: Double? = streamingGenSpeedCount > 0
                ? (streamingGenSpeedSum / Double(streamingGenSpeedCount))
                : nil

            let estimatedCostUSD: Double? = {
                if requestCount == 0 {
                    return 0.0
                }
                if pricedRequestCount > 0 {
                    return estimatedCostSum
                }
                if unpricedRequestCount > 0 {
                    return nil
                }
                return 0.0
            }()

            return TodayMetricsSummary(
                requestCount: requestCount,
                successCount: successCount,
                errorCount: max(0, requestCount - successCount),
                inputTokens: rawInputTokens,
                outputTokens: totalOutputTokens,
                cachedTokens: legacyCachedTokens,
                uncachedInputTokens: uncachedInputTokens,
                cacheReadTokens: cacheReadTokens,
                cacheWriteTokens: cacheWriteTokens,
                reasoningTokens: reasoningTokens,
                estimatedCostUSD: estimatedCostUSD,
                pricedRequestCount: pricedRequestCount,
                unpricedRequestCount: unpricedRequestCount,
                averageTTFTMs: avgTTFT,
                medianTTFTMs: medianTTFT,
                ttftSampleCount: ttftValues.count,
                averageTokensPerSecond: avgTPS,
                streamingAverageTokensPerSecond: streamingAvgTPS,
                streamingSpeedSampleCount: streamingGenSpeedCount
            )
        }
    }

    private func queryMetricsSummaries(
        db: OpaquePointer,
        startTs: Double,
        endTs: Double
    ) throws -> (overall: TodayMetricsSummary, byUpstream: [UpstreamType: TodayMetricsSummary]) {
        let sql = """
        SELECT
            upstream_type,
            protocol,
            requested_model,
            mapped_model,
            status_code,
            error_summary,
            input_tokens,
            output_tokens,
            cached_tokens,
            cache_creation_tokens,
            cache_read_tokens,
            reasoning_tokens,
            ttft_ms,
            tokens_per_second,
            tokens_per_second_basis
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

        var overall = MetricsSummaryAccumulator()
        var byUpstreamAcc: [UpstreamType: MetricsSummaryAccumulator] = [:]

        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let upstreamRaw = Self.columnString(stmt, index: 0)
                let upstreamType = UpstreamType(rawValue: upstreamRaw) ?? .openAI
                let protocolRaw = Self.columnString(stmt, index: 1)
                let protocolKind = RelayProtocol(rawValue: protocolRaw) ?? .openAIChatCompletions
                let requestedModel = Self.columnOptionalString(stmt, index: 2)
                let mappedModel = Self.columnOptionalString(stmt, index: 3)
                let statusCode = Self.columnOptionalInt(stmt, index: 4)
                let errorSummary = Self.columnOptionalString(stmt, index: 5)
                let inputTokens = Self.columnOptionalInt(stmt, index: 6)
                let outputTokens = Self.columnOptionalInt(stmt, index: 7)
                let cachedTokens = Self.columnOptionalInt(stmt, index: 8)
                let cacheCreationTokens = Self.columnOptionalInt(stmt, index: 9)
                let cacheReadCol = Self.columnOptionalInt(stmt, index: 10)
                let reasoningCol = Self.columnOptionalInt(stmt, index: 11)
                let ttftMs = Self.columnOptionalDouble(stmt, index: 12)
                let tokensPerSecond = Self.columnOptionalDouble(stmt, index: 13)
                let basisRaw = Self.columnOptionalString(stmt, index: 14)
                let basis = basisRaw.flatMap(TokensPerSecondBasis.init(rawValue:))

                overall.record(
                    protocolKind: protocolKind,
                    requestedModel: requestedModel,
                    mappedModel: mappedModel,
                    statusCode: statusCode,
                    errorSummary: errorSummary,
                    inputTokens: inputTokens,
                    outputTokens: outputTokens,
                    cachedTokens: cachedTokens,
                    cacheCreationTokens: cacheCreationTokens,
                    cacheReadCol: cacheReadCol,
                    reasoningCol: reasoningCol,
                    ttftMs: ttftMs,
                    tokensPerSecond: tokensPerSecond,
                    basis: basis
                )
                byUpstreamAcc[upstreamType, default: MetricsSummaryAccumulator()].record(
                    protocolKind: protocolKind,
                    requestedModel: requestedModel,
                    mappedModel: mappedModel,
                    statusCode: statusCode,
                    errorSummary: errorSummary,
                    inputTokens: inputTokens,
                    outputTokens: outputTokens,
                    cachedTokens: cachedTokens,
                    cacheCreationTokens: cacheCreationTokens,
                    cacheReadCol: cacheReadCol,
                    reasoningCol: reasoningCol,
                    ttftMs: ttftMs,
                    tokensPerSecond: tokensPerSecond,
                    basis: basis
                )
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
            }
        }

        let byUpstream = byUpstreamAcc.mapValues { $0.build() }
        return (overall.build(), byUpstream)
    }

    @discardableResult
    func deleteOlderThan(_ cutoff: Date) throws -> Int {
        try connection.withLock { box in
            let db = try requireOpenDB(box.handle)
            let sql = "DELETE FROM request_metrics WHERE created_at < ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_double(stmt, 1, cutoff.timeIntervalSince1970)
            let rc = sqlite3_step(stmt)
            guard rc == SQLITE_DONE else {
                throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
            }
            return Int(sqlite3_changes(db))
        }
    }

    func deleteAll() throws {
        try connection.withLock { box in
            let db = try requireOpenDB(box.handle)
            try executeSimple(db, sql: "DELETE FROM request_metrics;")
        }
    }

    private func openAndMigrate() throws {
        let directory = dbURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        try connection.withLock { box in
            var handle: OpaquePointer?
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
            let rc = sqlite3_open_v2(dbURL.path, &handle, flags, nil)
            guard rc == SQLITE_OK, let opened = handle else {
                let message = handle.map { lastErrorMessage($0) } ?? "sqlite3_open_v2 failed (\(rc))"
                if let handle { sqlite3_close_v2(handle) }
                throw SQLiteMetricsStoreError.openFailed(message: message)
            }

            do {
                try executeSimple(opened, sql: "PRAGMA journal_mode = WAL;")
                try executeSimple(opened, sql: "PRAGMA synchronous = NORMAL;")
                try executeSimple(opened, sql: "PRAGMA busy_timeout = 5000;")
                try executeSimple(opened, sql: """
                CREATE TABLE IF NOT EXISTS request_metrics (
                    id TEXT PRIMARY KEY,
                    created_at REAL NOT NULL,
                    protocol TEXT NOT NULL,
                    transport TEXT NOT NULL,
                    is_streaming INTEGER NOT NULL,
                    route TEXT NOT NULL,
                    upstream_type TEXT NOT NULL,
                    account_id TEXT NOT NULL,
                    requested_model TEXT,
                    mapped_model TEXT,
                    status_code INTEGER,
                    input_tokens INTEGER,
                    output_tokens INTEGER,
                    cached_tokens INTEGER,
                    cache_creation_tokens INTEGER,
                    cache_read_tokens INTEGER,
                    reasoning_tokens INTEGER,
                    ttft_ms REAL,
                    duration_ms REAL NOT NULL,
                    tokens_per_second REAL,
                    tokens_per_second_basis TEXT,
                    error_summary TEXT,
                    parameter_override_summary TEXT
                );
                CREATE INDEX IF NOT EXISTS idx_request_metrics_created_at
                    ON request_metrics(created_at DESC);
                CREATE INDEX IF NOT EXISTS idx_request_metrics_upstream_model
                    ON request_metrics(upstream_type, requested_model);
                """)
                try ensureOptionalColumns(opened)
            } catch {
                sqlite3_close_v2(opened)
                throw error
            }

            box.handle = opened
        }
    }

    private func ensureOptionalColumns(_ db: OpaquePointer) throws {
        var existingColumns = Set<String>()
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(request_metrics);", -1, &stmt, nil) == SQLITE_OK,
              let stmt
        else {
            throw SQLiteMetricsStoreError.statementFailed(message: lastErrorMessage(db))
        }
        defer { sqlite3_finalize(stmt) }

        while sqlite3_step(stmt) == SQLITE_ROW {
            let colName = Self.columnString(stmt, index: 1)
            existingColumns.insert(colName)
        }

        if !existingColumns.contains("cache_creation_tokens") {
            try executeSimple(db, sql: "ALTER TABLE request_metrics ADD COLUMN cache_creation_tokens INTEGER;")
        }
        if !existingColumns.contains("cache_read_tokens") {
            try executeSimple(db, sql: "ALTER TABLE request_metrics ADD COLUMN cache_read_tokens INTEGER;")
        }
        if !existingColumns.contains("reasoning_tokens") {
            try executeSimple(db, sql: "ALTER TABLE request_metrics ADD COLUMN reasoning_tokens INTEGER;")
        }
        if !existingColumns.contains("parameter_override_summary") {
            try executeSimple(db, sql: "ALTER TABLE request_metrics ADD COLUMN parameter_override_summary TEXT;")
        }
    }

    func withOpenDatabase<T: Sendable>(_ body: @Sendable (OpaquePointer) throws -> T) throws -> T {
        try connection.withLock { box in
            let db = try requireOpenDB(box.handle)
            return try body(db)
        }
    }

    private func requireOpenDB(_ db: OpaquePointer?) throws -> OpaquePointer {
        guard let db else {
            throw SQLiteMetricsStoreError.openFailed(message: "Database connection is closed")
        }
        return db
    }

    private func executeSimple(_ db: OpaquePointer, sql: String) throws {
        var errorPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errorPtr)
        if rc != SQLITE_OK {
            let message: String
            if let errorPtr {
                message = String(cString: errorPtr)
                sqlite3_free(errorPtr)
            } else {
                message = lastErrorMessage(db)
            }
            throw SQLiteMetricsStoreError.statementFailed(message: message)
        }
    }

    func lastErrorMessage(_ db: OpaquePointer) -> String {
        sqlite3_errmsg(db).map { String(cString: $0) } ?? "Unknown SQLite error"
    }

    func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, Self.sqliteTransient)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, Self.sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalInt(_ stmt: OpaquePointer, index: Int32, value: Int?) {
        if let value {
            sqlite3_bind_int64(stmt, index, Int64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalDouble(_ stmt: OpaquePointer, index: Int32, value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    static func columnString(_ stmt: OpaquePointer, index: Int32) -> String {
        sqlite3_column_text(stmt, index).map { String(cString: $0) } ?? ""
    }

    static func columnOptionalString(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_text(stmt, index).map { String(cString: $0) }
    }

    static func columnOptionalInt(_ stmt: OpaquePointer, index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(stmt, index))
    }

    static func columnOptionalDouble(_ stmt: OpaquePointer, index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, index)
    }

    static func decodeRow(_ stmt: OpaquePointer) -> RequestMetricRecord {
        let id = columnString(stmt, index: 0)
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
        let protocolRaw = columnString(stmt, index: 2)
        let transportRaw = columnString(stmt, index: 3)
        let isStreaming = sqlite3_column_int(stmt, 4) != 0
        let route = columnString(stmt, index: 5)
        let upstreamRaw = columnString(stmt, index: 6)
        let accountID = columnString(stmt, index: 7)
        let requestedModel = columnOptionalString(stmt, index: 8)
        let mappedModel = columnOptionalString(stmt, index: 9)
        let statusCode = columnOptionalInt(stmt, index: 10)
        let inputTokens = columnOptionalInt(stmt, index: 11)
        let outputTokens = columnOptionalInt(stmt, index: 12)
        let cachedTokens = columnOptionalInt(stmt, index: 13)
        let cacheCreationTokens = columnOptionalInt(stmt, index: 14)
        let cacheReadTokens = columnOptionalInt(stmt, index: 15)
        let reasoningTokens = columnOptionalInt(stmt, index: 16)
        let ttftMs = columnOptionalDouble(stmt, index: 17)
        let durationMs = sqlite3_column_double(stmt, 18)
        let tokensPerSecond = columnOptionalDouble(stmt, index: 19)
        let tokensPerSecondBasisRaw = columnOptionalString(stmt, index: 20)
        let errorSummary = columnOptionalString(stmt, index: 21)
        let parameterOverrideSummary = columnOptionalString(stmt, index: 22)

        return RequestMetricRecord(
            id: id,
            createdAt: createdAt,
            protocolKind: RelayProtocol(rawValue: protocolRaw) ?? .openAIChatCompletions,
            transport: RelayTransport(rawValue: transportRaw) ?? .http,
            isStreaming: isStreaming,
            route: route,
            upstreamType: UpstreamType(rawValue: upstreamRaw) ?? .openAI,
            accountID: accountID,
            requestedModel: requestedModel,
            mappedModel: mappedModel,
            statusCode: statusCode,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cachedTokens: cachedTokens,
            cacheCreationTokens: cacheCreationTokens,
            cacheReadTokens: cacheReadTokens,
            reasoningTokens: reasoningTokens,
            ttftMs: ttftMs,
            durationMs: durationMs,
            tokensPerSecond: tokensPerSecond,
            tokensPerSecondBasis: tokensPerSecondBasisRaw.flatMap(TokensPerSecondBasis.init(rawValue:)),
            errorSummary: errorSummary,
            parameterOverrideSummary: parameterOverrideSummary
        )
    }
}
