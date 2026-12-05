import Foundation
import UsageKit

/// Token totals from the tools' own local session logs; nothing leaves the Mac.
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

    /// Claude Code: assistant messages in ~/.claude/projects/**/*.jsonl, priced per model.
    func claude() -> TokenHistory? {
        claudeFiles = scan(homeFile(".claude/projects"), extensions: ["jsonl"], cache: claudeFiles, parse: Self.claudeRecords)
        return claudeFiles.isEmpty ? nil : Self.history(claudeFiles.values)
    }

    /// Codex: token_count events in ~/.codex/sessions (plain or zstd-compressed rollouts). No public prices.
    func codex() -> TokenHistory? {
        codexFiles = scan(homeFile(".codex/sessions"), extensions: ["jsonl", "zst"], cache: codexFiles, parse: Self.codexRecords)
        return codexFiles.isEmpty ? nil : Self.history(codexFiles.values)
    }

    // MARK: - Files

    private func scan(_ root: URL, extensions: Set<String>, cache: [URL: FileRecords],
                      parse: (Data) -> [Record]) -> [URL: FileRecords] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [:] }
        var result: [URL: FileRecords] = [:]
        for case let url as URL in walker where extensions.contains(url.pathExtension) {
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
            records.append(Record(key: key.finalize(), time: time, tokens: tokens, cost: ClaudePricing.cost(model: model, usage: usage)))
        }
        return records
    }

    private static func codexRecords(_ data: Data) -> [Record] {
        var records: [Record] = []
        var previous = 0
        lines(data, containing: [#""token_count""#]) { json in
            guard let payload = json["payload"] as? JSON, payload["type"] as? String == "token_count",
                  let total = num(((payload["info"] as? JSON)?["total_token_usage"] as? JSON)?["total_tokens"]).map(Int.init),
                  let time = timestamp(json["timestamp"]) else { return }
            // Events repeat the running total (e.g. on rate-limit updates); count only what each one adds.
            let added = total >= previous ? total - previous : total
            previous = total
            if added > 0 { records.append(Record(key: 0, time: time, tokens: added, cost: nil)) }
        }
        return records
    }

    // MARK: - Totals

    private static func history(_ files: Dictionary<URL, FileRecords>.Values) -> TokenHistory {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let first = calendar.date(byAdding: .day, value: -29, to: today)!
        var seen = Set<Int>()
        var total = 0, totalCost = 0.0, priced = false
        var byDay: [Date: (tokens: Int, cost: Double, priced: Bool)] = [:]
        for file in files {
            for record in file.records {
                if record.key != 0, !seen.insert(record.key).inserted { continue }
                total += record.tokens
                if let cost = record.cost { totalCost += cost; priced = true }
                let day = calendar.startOfDay(for: record.time)
                guard day >= first else { continue }
                var entry = byDay[day] ?? (0, 0, false)
                entry.tokens += record.tokens
                if let cost = record.cost { entry.cost += cost; entry.priced = true }
                byDay[day] = entry
            }
        }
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

/// Anthropic API list prices, to estimate what the same tokens would cost on the API (not a bill).
enum ClaudePricing {
    /// $ per million tokens. Cache writes cost 1.25× input (5-minute) or 2× input (1-hour).
    static func rates(_ model: String) -> (input: Double, output: Double, cacheRead: Double)? {
        let m = model.lowercased()
        func has(_ s: String) -> Bool { m.contains(s) }
        switch true {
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
        default: return nil
        }
    }

    static func cost(model: String, usage: JSON) -> Double? {
        guard let rate = rates(model) else { return nil }
        let input = num(usage["input_tokens"]) ?? 0
        let output = num(usage["output_tokens"]) ?? 0
        let read = num(usage["cache_read_input_tokens"]) ?? 0
        let written = num(usage["cache_creation_input_tokens"]) ?? 0
        // Split cache writes by lifetime when the log says; otherwise price them as 5-minute writes.
        let split = usage["cache_creation"] as? JSON
        let hour = num(split?["ephemeral_1h_input_tokens"]) ?? 0
        let fiveMinutes = split == nil ? written : (num(split?["ephemeral_5m_input_tokens"]) ?? 0)
        let dollars = input * rate.input + output * rate.output + read * rate.cacheRead
            + fiveMinutes * rate.input * 1.25 + hour * rate.input * 2
        return dollars / 1_000_000
    }
}
