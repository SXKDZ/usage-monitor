import Foundation
import UsageKit

/// Token totals and API-equivalent cost estimates from each tool's local session logs; nothing leaves the Mac.
/// Each file's records are kept in memory and a file is re-read only when its size or date changes.
actor TokenScanner {
    static let shared = TokenScanner()

    private struct Record {
        let key: Int      // dedupe key (0 = none)
        let time: Date
        let tokens: Int
        let cost: Double?
    }

    private struct FileRecords {
        let size: Int
        let modified: Date
        let records: [Record]
    }

    private var claudeFiles: [URL: FileRecords] = [:]
    private var codexFiles: [URL: FileRecords] = [:]
    private var geminiFiles: [URL: FileRecords] = [:]

    /// Claude Code: assistant messages in ~/.claude/projects/**/*.jsonl, priced per model.
    func claude() -> TokenHistory? {
        claudeFiles = scan(homeFile(".claude/projects"), extensions: ["jsonl"], cache: claudeFiles, parse: Self.claudeRecords)
        return claudeFiles.isEmpty ? nil : Self.history(claudeFiles.values)
    }

    /// Codex: token_count events in ~/.codex/sessions (plain or zstd-compressed rollouts), priced per model.
    func codex() -> TokenHistory? {
        codexFiles = scan(homeFile(".codex/sessions"), extensions: ["jsonl", "zst"], cache: codexFiles, parse: Self.codexRecords)
        return codexFiles.isEmpty ? nil : Self.history(codexFiles.values)
    }

    /// Gemini (Antigravity CLI): planner responses in ~/.gemini/antigravity-cli/brain/*/.system_generated/logs/transcript.jsonl.
    func gemini() -> TokenHistory? {
        geminiFiles = scan(homeFile(".gemini/antigravity-cli/brain"), extensions: ["jsonl"], filename: "transcript.jsonl",
                           cache: geminiFiles, parse: Self.geminiRecords)
        return geminiFiles.isEmpty ? nil : Self.history(geminiFiles.values)
    }

    // MARK: - Files

    private func scan(_ root: URL, extensions: Set<String>, filename: String? = nil, cache: [URL: FileRecords],
                      parse: (Data) -> [Record]) -> [URL: FileRecords] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [:] }
        var result: [URL: FileRecords] = [:]
        for case let url as URL in walker where extensions.contains(url.pathExtension) {
            if let filename, url.lastPathComponent != filename { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let size = values.fileSize, let modified = values.contentModificationDate else { continue }
            if let cached = cache[url], cached.size == size, cached.modified == modified {
                result[url] = cached
            } else if let data = Self.read(url) {
                result[url] = FileRecords(size: size, modified: modified, records: parse(data))
            }
        }
        return result
    }

    /// Plain files are memory-mapped; `.zst` rollouts go through the zstd tool when it's installed.
    private static func read(_ url: URL) -> Data? {
        guard url.pathExtension == "zst" else { return try? Data(contentsOf: url, options: .alwaysMapped) }
        guard let zstd = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"]
            .first(where: FileManager.default.isExecutableFile) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: zstd)
        process.arguments = ["-dcq", url.path]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }

    /// Calls `body` with each line that contains every one of `needles`, parsed as JSON.
    private static func lines(_ data: Data, containing needles: [String], _ body: (JSON) -> Void) {
        let patterns = needles.map { Array($0.utf8) }
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            var start = 0
            let count = buffer.count
            while start < count {
                let end = memchr(base + start, 0x0A, count - start).map { UnsafeRawPointer($0) - base } ?? count
                let line = UnsafeRawBufferPointer(start: base + start, count: end - start)
                if patterns.allSatisfy({ p in p.withUnsafeBytes { memmem(line.baseAddress, line.count, $0.baseAddress, $0.count) != nil } }),
                   let json = try? JSONSerialization.jsonObject(with: Data(line)) as? JSON {
                    body(json)
                }
                start = end + 1
            }
        }
    }

    // MARK: - Parsers

    private static func claudeRecords(_ data: Data) -> [Record] {
        var records: [Record] = []
        lines(data, containing: [#""usage""#, #""assistant""#]) { json in
            guard json["type"] as? String == "assistant", let message = json["message"] as? JSON,
                  let usage = message["usage"] as? JSON, let time = timestamp(json["timestamp"]) else { return }
            let tokens = ["input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
                .reduce(0) { $0 + Int(num(usage[$1]) ?? 0) }
            guard tokens > 0 else { return }
            // Streaming writes the same response several times, and resumed sessions copy earlier ones.
            var key = Hasher()
            key.combine(message["id"] as? String)
            key.combine(json["requestId"] as? String)
            let model = message["model"] as? String ?? ""
            records.append(Record(key: key.finalize(), time: time, tokens: tokens, cost: ModelPricing.claudeCost(model: model, usage: usage)))
        }
        return records
    }

    private static func codexRecords(_ data: Data) -> [Record] {
        var records: [Record] = []
        var model = ""
        var prevTotal = 0, prevIn = 0, prevCached = 0, prevOut = 0
        lines(data, containing: [#""payload""#]) { json in
            guard let payload = json["payload"] as? JSON else { return }
            if let type = json["type"] as? String, type == "turn_context", let m = payload["model"] as? String {
                model = m
                return
            }
            guard payload["type"] as? String == "token_count",
                  let usage = (payload["info"] as? JSON)?["total_token_usage"] as? JSON,
                  let total = num(usage["total_tokens"]).map(Int.init),
                  let time = timestamp(json["timestamp"]) else { return }
            let curIn = Int(num(usage["input_tokens"]) ?? 0)
            let curCached = Int(num(usage["cached_input_tokens"]) ?? 0)
            let curOut = Int(num(usage["output_tokens"]) ?? 0)
            // Events repeat the running total (e.g. on rate-limit updates); count only what each one adds.
            let reset = total < prevTotal
            let added = reset ? total : total - prevTotal
            let dIn = reset ? curIn : max(0, curIn - prevIn)
            let dCached = reset ? curCached : max(0, curCached - prevCached)
            let dOut = reset ? curOut : max(0, curOut - prevOut)
            (prevTotal, prevIn, prevCached, prevOut) = (total, curIn, curCached, curOut)
            guard added > 0 else { return }
            // In OpenAI usage, input_tokens includes cached_input_tokens.
            let uncachedIn = max(0, dIn - dCached)
            let cost = ModelPricing.simpleCost(model: model, input: Double(uncachedIn), output: Double(dOut), cacheRead: Double(dCached))
            records.append(Record(key: 0, time: time, tokens: added, cost: cost))
        }
        return records
    }

    private static func geminiRecords(_ data: Data) -> [Record] {
        var records: [Record] = []
        lines(data, containing: [#""input_tokens""#, #""output_tokens""#]) { json in
            guard let time = timestamp(json["created_at"]) else { return }
            let input = num(json["input_tokens"]) ?? 0
            let cacheRead = num(json["cache_read_tokens"]) ?? 0
            let output = num(json["output_tokens"]) ?? 0
            let tokens = Int(input + cacheRead + output)
            guard tokens > 0 else { return }
            let model = json["model"] as? String ?? ""
            let cost = ModelPricing.simpleCost(model: model, input: input, output: output, cacheRead: cacheRead)
            records.append(Record(key: 0, time: time, tokens: tokens, cost: cost))
        }
        return records
    }

    // MARK: - Totals

    private static func history(_ files: Dictionary<URL, FileRecords>.Values) -> TokenHistory {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let first = calendar.date(byAdding: .day, value: -29, to: today)!

        // Dedupe keyed records (Claude streaming/resumed sessions), keeping the highest token count per key.
        var keyed: [Int: Record] = [:]
        var unkeyed: [Record] = []
        for file in files {
            for record in file.records {
                if record.key == 0 {
                    unkeyed.append(record)
                } else if let existing = keyed[record.key] {
                    if record.tokens > existing.tokens { keyed[record.key] = record }
                } else {
                    keyed[record.key] = record
                }
            }
        }

        var total = 0, totalCost = 0.0, priced = false
        var byDay: [Date: (tokens: Int, cost: Double, priced: Bool)] = [:]
        func accumulate(_ record: Record) {
            total += record.tokens
            if let cost = record.cost { totalCost += cost; priced = true }
            let day = calendar.startOfDay(for: record.time)
            guard day >= first else { return }
            var entry = byDay[day] ?? (0, 0, false)
            entry.tokens += record.tokens
            if let cost = record.cost { entry.cost += cost; entry.priced = true }
            byDay[day] = entry
        }
        for record in keyed.values { accumulate(record) }
        for record in unkeyed { accumulate(record) }

        let days = (0..<30).map { offset -> TokenHistory.Day in
            let date = calendar.date(byAdding: .day, value: offset, to: first)!
            let entry = byDay[date]
            return TokenHistory.Day(date: date, tokens: entry?.tokens ?? 0, cost: priced ? (entry?.cost ?? 0) : nil)
        }
        return TokenHistory(days: days, totalTokens: total, totalCost: priced ? totalCost : nil)
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static func timestamp(_ value: Any?) -> Date? {
        guard let s = value as? String else { return nil }
        return isoFormatter.date(from: s) ?? Date.iso(s)
    }
}

/// Per-million-token API list prices across Claude, Gemini, and OpenAI/Codex models
/// to estimate what the same tokens would cost on the API (not a bill for subscription plans).
enum ModelPricing {
    /// $ per million tokens: (input, output, cacheRead).
    static func rates(_ model: String) -> (input: Double, output: Double, cacheRead: Double)? {
        let m = model.lowercased()
        func has(_ s: String) -> Bool { m.contains(s) }
        switch true {
        // Claude (verified against Claude Code's own lastModelUsage costUSD)
        case has("fable-5-2"), has("mythos-5-2"): return (8, 40, 0.20)
        case has("fable-5"), has("mythos-5"): return (10, 50, 1.00)
        case has("opus-5-5"): return (4, 20, 0.20)
        case has("opus-5"), has("opus-4-8"), has("opus-4-7"), has("opus-4-6"), has("opus-4-5"): return (5, 25, 0.50)
        case has("opus"): return (15, 75, 1.50)
        case has("sonnet-5-5"): return (2, 10, 0.10)
        case has("sonnet-5"): return (2, 10, 0.20)
        case has("sonnet"): return (3, 15, 0.30)
        case has("haiku-5-5"): return (0.10, 0.50, 0.01)
        case has("haiku-4-5"): return (1, 5, 0.10)
        case has("haiku"): return (0.80, 4, 0.08)

        // Gemini: aistudio.google.com/docs/pricing, standard tier (output includes thinking)
        case has("gemini-4-carbon"), has("gemini-4-argon"): return (4, 20, 0.20)
        case has("gemini-4-neon"): return (3, 15, 0.15)
        case has("gemini-4-hydrogen"): return (1.50, 7.50, 0.075)
        case has("gemini-3.5-flash-lite"): return (0.30, 2.50, 0.03)

        // OpenAI: developers.openai.com/api/docs/pricing, standard tier, short context (≤272K)
        case has("gpt-6.2-astra"): return (8, 40, 0.40)
        case has("gpt-6-astra"): return (10, 50, 1.00)
        case has("gpt-6.1-sol"), has("gpt-6.2-sol"): return (2, 10, 0.10)
        case has("gpt-6.1-terra"): return (1, 5, 0.05)
        case has("gpt-6-sol"): return (2, 10, 0.20)
        case has("gpt-6-luna"): return (0.10, 0.50, 0.01)
        case has("gpt-5.6-sol"), has("gpt-5.5"): return (5, 30, 0.50)
        case has("gpt-5.6-terra"): return (2, 12, 0.20)
        case has("gpt-5.6-luna"): return (0.20, 1.20, 0.02)
        case has("gpt-5.3-codex"), has("gpt-5.2"): return (1.75, 14, 0.175)
        case has("gpt-5-mini"): return (0.25, 2, 0.025)
        case has("gpt-5-nano"): return (0.05, 0.40, 0.005)

        default: return nil
        }
    }

    /// Claude pricing including 5-minute (1.25×) and 1-hour (2×) prompt cache writes.
    static func claudeCost(model: String, usage: JSON) -> Double? {
        guard let rate = rates(model) else { return nil }
        let input = num(usage["input_tokens"]) ?? 0
        let output = num(usage["output_tokens"]) ?? 0
        let read = num(usage["cache_read_input_tokens"]) ?? 0
        let written = num(usage["cache_creation_input_tokens"]) ?? 0
        let split = usage["cache_creation"] as? JSON
        let hour = num(split?["ephemeral_1h_input_tokens"]) ?? 0
        let fiveMinutes = split == nil ? written : (num(split?["ephemeral_5m_input_tokens"]) ?? 0)
        let dollars = input * rate.input + output * rate.output + read * rate.cacheRead
            + fiveMinutes * rate.input * 1.25 + hour * rate.input * 2
        return dollars / 1_000_000
    }

    /// Input + output + cached input pricing (used for Gemini and Codex).
    static func simpleCost(model: String, input: Double, output: Double, cacheRead: Double) -> Double? {
        guard let rate = rates(model) else { return nil }
        return (input * rate.input + output * rate.output + cacheRead * rate.cacheRead) / 1_000_000
    }
}
