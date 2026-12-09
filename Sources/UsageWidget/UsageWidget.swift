import SwiftUI
import UsageKit
import WidgetKit

@main
struct UsageWidgets: WidgetBundle {
    var body: some Widget {
        UsageWidget()
        ClaudeWidget()
        CodexWidget()
        GeminiWidget()
    }
}

struct UsageWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "UsageWidget", provider: Provider()) { entry in
            UsageWidgetView(entry: entry)
                .environment(\.showsRemaining, entry.snapshot?.showsRemaining ?? false)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("AI Usage")
        .description("Claude Code, Codex and Gemini limits, resets and token history.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - Timeline

struct Entry: TimelineEntry {
    let date: Date
    let snapshot: Snapshot?
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now, snapshot: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: .now, snapshot: Snapshot.load() ?? .sample))
    }

    /// The menu bar app refreshes the data and reloads us; extra entries just keep countdowns current.
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let snapshot = Snapshot.load()
        let entries = (0..<12).map { Entry(date: .now.addingTimeInterval(Double($0) * 300), snapshot: snapshot) }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

extension Snapshot {
    private static func sampleHistory(priced: Bool) -> TokenHistory {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let pattern = [12, 28, 19, 45, 32, 8, 54, 41, 22, 60, 35, 18, 49, 64, 29,
                       15, 52, 38, 44, 71, 25, 33, 47, 58, 21, 39, 62, 48, 36, 55]
        let days = pattern.enumerated().map { idx, n in
            let date = cal.date(byAdding: .day, value: idx - pattern.count + 1, to: today) ?? today
            return TokenHistory.Day(date: date, tokens: n * 1_800_000, cost: priced ? Double(n) * 0.72 : nil)
        }
        return TokenHistory(days: days, totalTokens: 18_400_000_000, totalCost: priced ? 9_850 : nil)
    }

    static let sample = Snapshot(usages: [
        ProviderUsage(
            kind: .claude,
            plan: "Max 5×",
            account: "you@example.com",
            windows: [
                UsageWindow(label: "5-hour session", used: 0.2, resetsAt: .now.addingTimeInterval(10_800)),
                UsageWindow(label: "Weekly · all models", used: 0.35, resetsAt: .now.addingTimeInterval(400_000)),
            ],
            balances: [
                .resets(4, expires: .now.addingTimeInterval(5 * 86_400)),
            ],
            history: sampleHistory(priced: false)
        ),
        ProviderUsage(
            kind: .codex,
            plan: "Plus",
            account: "you@example.com",
            windows: [
                UsageWindow(label: "5-hour session", used: 0.05, resetsAt: .now.addingTimeInterval(14_400)),
                UsageWindow(label: "Weekly", used: 0.18, resetsAt: .now.addingTimeInterval(500_000)),
            ],
            balances: [
                .resets(0),
            ],
            history: sampleHistory(priced: false)
        ),
        ProviderUsage(
            kind: .gemini,
            plan: "Google AI Pro",
            account: "you@example.com",
            windows: [
                UsageWindow(label: "5-hour · Gemini", used: 0.1, resetsAt: .now.addingTimeInterval(9_000)),
                UsageWindow(label: "Weekly · Gemini", used: 0.28, resetsAt: .now.addingTimeInterval(320_000)),
                UsageWindow(label: "5-hour · Claude & GPT", used: 0.04, resetsAt: .now.addingTimeInterval(9_000)),
                UsageWindow(label: "Weekly · Claude & GPT", used: 0.55, resetsAt: .now.addingTimeInterval(300_000)),
            ],
            balances: [
                .credits(0, unit: "AI credits", help: "Google One AI credits"),
            ]
        ),
    ], updatedAt: .now)
}

// MARK: - Views

struct UsageWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        if let snapshot = entry.snapshot {
            switch family {
            case .systemSmall: SmallView(snapshot: snapshot, now: entry.date)
            case .systemMedium: MediumView(snapshot: snapshot, now: entry.date)
            default: LargeView(snapshot: snapshot, now: entry.date)
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "gauge.with.dots.needle.33percent").font(.title2)
                Text("Open Usage Monitor to start").font(.caption).multilineTextAlignment(.center)
            }
            .foregroundStyle(.secondary)
        }
    }
}

/// Small: each tool's tightest limit with its reset countdown.
private struct SmallView: View {
    let snapshot: Snapshot
    let now: Date
    @Environment(\.showsRemaining) private var remaining

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(snapshot.usages) { usage in
                let top = usage.windows.max { $0.used < $1.used }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        ProviderMark(kind: usage.kind, size: 16)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(usage.kind.title).font(.caption.weight(.semibold))
                            Text(subtitle(top: top, error: usage.error))
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .lineLimit(1)
                        Spacer(minLength: 2)
                        if let top {
                            Text(top.shown(remaining: remaining), format: .percent.precision(.fractionLength(0)))
                                .font(.system(.callout, design: .rounded).weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(warningColor(top.used) ?? .primary)
                        }
                    }
                    let warning = top.flatMap { warningColor($0.used) }
                    UsageBar(value: top?.shown(remaining: remaining) ?? 0, colors: warning.map { [$0.opacity(0.8), $0] } ?? usage.kind.colors)
                        .frame(height: 4)
                }
                .frame(maxHeight: .infinity)
            }
            HStack {
                Text("% of limit \(metricName(remaining: remaining))")
                Spacer()
                Text(snapshot.updatedAt.formatted(date: .omitted, time: .shortened))
                    .monospacedDigit()
            }
            .font(.system(size: 9))
            .foregroundStyle(.tertiary)
        }
    }

    private func subtitle(top: UsageWindow?, error: String?) -> String {
        guard let top else { return error ?? "—" }
        if let reset = top.resetsAt {
            let secs = reset.timeIntervalSince(now)
            return secs > 0 ? "\(top.shortLabel) · ↻ \(shortCountdown(secs))" : "\(top.shortLabel) · Reset"
        }
        return top.shortLabel
    }
}

/// Medium: one column per tool with its two key limits plus a clean bottom note.
private struct MediumView: View {
    let snapshot: Snapshot
    let now: Date
    @Environment(\.showsRemaining) private var remaining

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(snapshot.usages) { usage in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            ProviderMark(kind: usage.kind, size: 17)
                            Text(usage.kind.title).font(.caption.weight(.semibold)).lineLimit(1)
                        }
                        ForEach(columnWindows(usage)) {
                            LimitRow(window: $0, kind: usage.kind, now: now, density: .mini)
                        }
                        if usage.windows.isEmpty, let error = usage.error {
                            Text(error).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                        }
                        Spacer(minLength: 0)
                        columnFootnote(usage)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack {
                Text("% of limit \(metricName(remaining: remaining))")
                Spacer()
                Text("Updated \(snapshot.updatedAt.formatted(date: .omitted, time: .shortened))")
                    .monospacedDigit()
            }
            .font(.system(size: 9))
            .foregroundStyle(.tertiary)
        }
    }

    /// Two key limits per tool; for Gemini, one per model group ("Gemini", "Claude & GPT").
    private func columnWindows(_ usage: ProviderUsage) -> [UsageWindow] {
        guard usage.kind == .gemini else { return Array(usage.activeWindows.prefix(2)) }
        var groups: [String: UsageWindow] = [:]
        var order: [String] = []
        for w in usage.windows {
            let group = w.label.components(separatedBy: " · ").last ?? w.label
            if groups[group] == nil { order.append(group) }
            if w.used >= groups[group]?.used ?? -1 {
                groups[group] = UsageWindow(label: group, used: w.used, resetsAt: w.resetsAt)
            }
        }
        return order.prefix(2).compactMap { groups[$0] }
    }

    @ViewBuilder
    private func columnFootnote(_ usage: ProviderUsage) -> some View {
        if let avail = usage.balances.first(where: \.available) {
            BalanceChip(avail, compact: true)
        } else if let history = usage.history {
            let label: String = if let cost = history.today?.cost, cost > 0 {
                "Today \(formatCost(cost))"
            } else if let monthCost = history.monthCost, monthCost > 0 {
                "30d \(formatCost(monthCost))"
            } else if let today = history.today?.tokens, today > 0 {
                "Today \(compactTokens(today))"
            } else {
                "30d \(compactTokens(history.monthTokens))"
            }
            Text(label)
                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        } else if let plan = usage.plan {
            PlanBadge(plan: plan, kind: usage.kind, compact: true)
        }
    }
}

/// Large: clean, open layout with subtle dividers, all limits (including Gemini's 4 windows),
/// active resets, and key token/cost totals — with generous breathing room.
private struct LargeView: View {
    let snapshot: Snapshot
    let now: Date
    @Environment(\.showsRemaining) private var remaining

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("AI Usage")
                    .font(.system(.headline, design: .rounded))
                Spacer()
                Text("Updated \(snapshot.updatedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.bottom, 10)

            ForEach(Array(snapshot.usages.enumerated()), id: \.element.id) { index, usage in
                if index > 0 {
                    Divider()
                        .opacity(0.45)
                        .padding(.vertical, 9)
                }
                LargeProviderSection(usage: usage, now: now)
            }

            Spacer(minLength: 0)
        }
    }
}

private struct LargeProviderSection: View {
    let usage: ProviderUsage
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Single clean header row: mark, name, plan, and right-aligned key stat/balance
            HStack(spacing: 6) {
                ProviderMark(kind: usage.kind, size: 20)
                Text(usage.kind.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let plan = usage.plan {
                    PlanBadge(plan: plan, kind: usage.kind, compact: true)
                }
                Spacer(minLength: 6)
                trailingMeta
            }

            if usage.activeWindows.count > 2 {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 2),
                    alignment: .leading,
                    spacing: 7
                ) {
                    ForEach(usage.activeWindows.prefix(4)) {
                        CompactGridRow(window: $0, kind: usage.kind, now: now)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(usage.activeWindows) {
                        LimitRow(window: $0, kind: usage.kind, now: now, density: .compact)
                    }
                }
            }

            if usage.windows.isEmpty, let error = usage.error {
                Text(error).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var trailingMeta: some View {
        HStack(spacing: 6) {
            if let history = usage.history {
                if let cost = history.today?.cost, cost > 0 {
                    Text("\(formatCost(cost)) today")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                } else if history.monthTokens > 0 {
                    Text("\(compactTokens(history.monthTokens)) · 30d")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                }
            }
            if let avail = usage.balances.first(where: \.available) {
                BalanceChip(avail, compact: true)
            } else if usage.history == nil, let first = usage.balances.first {
                BalanceChip(first, compact: true)
            }
        }
    }
}

/// Clean 2-column limit row for 3–4 window tools (like Gemini) in Combined Large.
private struct CompactGridRow: View {
    @Environment(\.showsRemaining) private var remaining
    let window: UsageWindow
    let kind: ProviderUsage.Kind
    let now: Date

    private var shortTitle: String {
        let parts = window.label.components(separatedBy: " · ")
        if parts.count == 2 {
            let period = parts[0] == "5-hour" ? "5h" : parts[0] == "Weekly" ? "Wk" : parts[0]
            let group = parts[1].replacingOccurrences(of: " & GPT", with: "")
            return "\(group) · \(period)"
        }
        return window.label
    }

    var body: some View {
        let warning = warningColor(window.used)
        VStack(alignment: .leading, spacing: 3.5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(shortTitle)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 2)
                if let reset = window.resetsAt, reset.timeIntervalSince(now) > 0 {
                    Text(shortCountdown(reset.timeIntervalSince(now)))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .fixedSize()
                }
                Text(window.shown(remaining: remaining), format: .percent.precision(.fractionLength(0)))
                    .font(.system(.caption, design: .rounded).weight(.semibold))
                    .foregroundStyle(warning ?? .primary)
                    .monospacedDigit()
                    .fixedSize()
            }
            UsageBar(value: window.shown(remaining: remaining), colors: warning.map { [$0.opacity(0.8), $0] } ?? kind.colors)
                .frame(height: 4)
        }
    }
}
