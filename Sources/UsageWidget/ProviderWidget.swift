import SwiftUI
import UsageKit
import WidgetKit

// One widget per tool, so each can be placed as its own block on the desktop.

struct ClaudeWidget: Widget {
    var body: some WidgetConfiguration { providerConfiguration(.claude) }
}

struct CodexWidget: Widget {
    var body: some WidgetConfiguration { providerConfiguration(.codex) }
}

struct GeminiWidget: Widget {
    var body: some WidgetConfiguration { providerConfiguration(.gemini) }
}

private func providerConfiguration(_ kind: ProviderUsage.Kind) -> some WidgetConfiguration {
    StaticConfiguration(kind: "\(kind.rawValue)-usage", provider: Provider()) { entry in
        ProviderWidgetView(kind: kind, entry: entry)
            .environment(\.showsRemaining, entry.snapshot?.showsRemaining ?? false)
            .containerBackground(.background, for: .widget)
    }
    // Plain Strings: interpolated literals become LocalizedStringKeys with arguments,
    // which WidgetKit can't archive (it asserts and the whole extension disappears from the gallery).
    .configurationDisplayName(kind.title + " Usage")
    .description(kind.title + " limits, resets and token history.")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
}

struct ProviderWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let kind: ProviderUsage.Kind
    let entry: Entry

    private var usage: ProviderUsage? { entry.snapshot?.usages.first { $0.kind == kind } }

    var body: some View {
        switch family {
        case .systemSmall:
            SmallProviderView(kind: kind, usage: usage, entry: entry)
        case .systemLarge:
            LargeProviderView(kind: kind, usage: usage, entry: entry)
        default:
            MediumProviderView(kind: kind, usage: usage, entry: entry)
        }
    }
}

// MARK: - Small

private struct SmallProviderView: View {
    @Environment(\.showsRemaining) private var remaining
    let kind: ProviderUsage.Kind
    let usage: ProviderUsage?
    let entry: Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ProviderMark(kind: kind, size: 18)
                Text(kind == .claude ? "Claude" : kind.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 4)
                Text("% \(metricName(remaining: remaining))")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }

            if let usage, !usage.windows.isEmpty {
                ForEach(smallWindows(usage)) {
                    LimitRow(window: $0, kind: kind, now: entry.date, density: .mini)
                }
            } else {
                Text(usage?.error ?? "Open Usage Monitor to start")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(3)
            }

            Spacer(minLength: 0)

            if let usage {
                smallFooter(usage)
            }
        }
    }

    @ViewBuilder
    private func smallFooter(_ usage: ProviderUsage) -> some View {
        HStack(spacing: 4) {
            if let available = usage.balances.first(where: \.available) {
                BalanceChip(available, compact: true)
            } else if let plan = usage.plan {
                PlanBadge(plan: plan, kind: kind, compact: true)
            }
            Spacer(minLength: 2)
            if let history = usage.history {
                smallHistoryBadge(history)
            } else if let updated = entry.snapshot?.updatedAt {
                Text(updated.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private func smallHistoryBadge(_ history: TokenHistory) -> some View {
        let todayCost = history.today?.cost
        let todayTokens = history.today?.tokens ?? 0
        if let cost = todayCost, cost > 0 {
            Text(formatCost(cost))
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        } else if let monthCost = history.monthCost, monthCost > 0 {
            Text(formatCost(monthCost))
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        } else if todayTokens > 0 {
            Text("\(compactTokens(todayTokens)) tok")
                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        } else if history.monthTokens > 0 {
            Text("30d \(compactTokens(history.monthTokens))")
                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
    }

    /// Small has room for two rows. Gemini gets one per model group ("Gemini", "Claude & GPT"),
    /// each showing whichever of its limits is closest to running out.
    private func smallWindows(_ usage: ProviderUsage) -> [UsageWindow] {
        guard kind == .gemini else { return Array(usage.windows.prefix(2)) }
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
}

// MARK: - Medium

private struct MediumProviderView: View {
    @Environment(\.showsRemaining) private var remaining
    let kind: ProviderUsage.Kind
    let usage: ProviderUsage?
    let entry: Entry

    private var showsInlineHistoryStrip: Bool {
        guard let usage else { return false }
        return usage.windows.count <= 2 && usage.history != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            header
            if let usage, !usage.windows.isEmpty {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: 2),
                    alignment: .leading,
                    spacing: 8
                ) {
                    ForEach(usage.windows.prefix(4)) {
                        LimitRow(window: $0, kind: kind, now: entry.date, density: .tile)
                    }
                }
                if showsInlineHistoryStrip, let history = usage.history {
                    MediumHistoryStrip(history: history, kind: kind)
                }
            } else {
                Text(usage?.error ?? "Open Usage Monitor to start")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(3)
            }
            Spacer(minLength: 0)
            // Balances in the bottom-left corner, the legend in the bottom-right.
            HStack(spacing: 4) {
                ForEach(usage?.balances ?? [], id: \.self) {
                    BalanceChip($0, compact: true, showExpiry: true)
                }
                Spacer(minLength: 4)
                Text("% \(metricName(remaining: remaining))")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            ProviderMark(kind: kind, size: 18)
            Text(kind.title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .fixedSize()
            if let plan = usage?.plan {
                PlanBadge(plan: plan, kind: kind, compact: true)
            }
            if let account = usage?.account {
                Text(account)
                    .font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if !showsInlineHistoryStrip, let history = usage?.history {
                headerHistorySummary(history)
            } else if let updated = entry.snapshot?.updatedAt {
                Text(updated.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .fixedSize()
            }
        }
    }

    @ViewBuilder
    private func headerHistorySummary(_ history: TokenHistory) -> some View {
        let text: String = if let cost = history.today?.cost, cost > 0 {
            "Today \(formatCost(cost))"
        } else if let monthCost = history.monthCost, monthCost > 0 {
            "30d \(formatCost(monthCost))"
        } else if let today = history.today?.tokens, today > 0 {
            "Today \(compactTokens(today))"
        } else {
            "30d \(compactTokens(history.monthTokens))"
        }
        Text(text)
            .font(.system(size: 9.5, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .fixedSize()
    }
}

/// Compact token/cost summary + 14-day sparkline for Medium widgets with 1–2 limits.
private struct MediumHistoryStrip: View {
    let history: TokenHistory
    let kind: ProviderUsage.Kind

    private var priced: Bool { history.monthCost != nil }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 14) {
                stat(
                    label: "Today",
                    value: priced ? formatCost(history.today?.cost ?? 0) : compactTokens(history.today?.tokens ?? 0),
                    sub: priced ? compactTokens(history.today?.tokens ?? 0) : nil
                )
                stat(
                    label: "30 days",
                    value: priced ? formatCost(history.monthCost ?? 0) : compactTokens(history.monthTokens),
                    sub: priced ? compactTokens(history.monthTokens) : nil
                )
                if !priced {
                    stat(label: "All time", value: compactTokens(history.totalTokens), sub: nil)
                }
            }
            Spacer(minLength: 6)
            ActivityBars(history: history, kind: kind, height: 20, spacing: 2, daysCount: 14)
                .frame(width: 84)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 8, style: .continuous))
    }

    private func stat(label: String, value: String, sub: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                if let sub {
                    Text(sub)
                        .font(.system(size: 8.5, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }
            .lineLimit(1)
        }
        .fixedSize()
    }
}

// MARK: - Large (QuotaView-style single-tool desktop dashboard)

private struct LargeProviderView: View {
    @Environment(\.showsRemaining) private var remaining
    let kind: ProviderUsage.Kind
    let usage: ProviderUsage?
    let entry: Entry

    private var tight: Bool {
        guard let usage else { return false }
        return usage.windows.count > 2 && usage.history != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: tight ? 6 : 9) {
            header
            if let usage {
                if !usage.windows.isEmpty {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 2),
                        alignment: .leading,
                        spacing: tight ? 6 : 8
                    ) {
                        ForEach(usage.windows.prefix(4)) { window in
                            LargeQuotaCard(
                                window: window,
                                kind: kind,
                                now: entry.date,
                                showExactReset: usage.history == nil,
                                compact: tight
                            )
                        }
                    }
                } else if let error = usage.error {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }

                if let history = usage.history {
                    HStack(spacing: 8) {
                        LargeStatCard(
                            caption: "Today",
                            value: compactTokens(history.today?.tokens ?? 0),
                            sub: history.today?.cost.map(formatCost),
                            compact: tight
                        )
                        LargeStatCard(
                            caption: "30 days",
                            value: compactTokens(history.monthTokens),
                            sub: history.monthCost.map(formatCost),
                            compact: tight
                        )
                        LargeStatCard(
                            caption: "All time",
                            value: compactTokens(history.totalTokens),
                            sub: history.totalCost.map(formatCost),
                            compact: tight
                        )
                    }
                    LargeActivityCard(history: history, kind: kind, compact: tight)
                } else {
                    LargeBalancesDetailCard(usage: usage, now: entry.date)
                }

                Spacer(minLength: 0)

                if usage.history != nil {
                    balancesFooter(usage)
                }
            } else {
                Spacer()
                Text("Open Usage Monitor to start")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            ProviderMark(kind: kind, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(kind.title)
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .lineLimit(1)
                    if let plan = usage?.plan {
                        PlanBadge(plan: plan, kind: kind, compact: true)
                    }
                }
                if let account = usage?.account {
                    Text(account)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            if let updated = entry.snapshot?.updatedAt {
                Text("Updated \(updated.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        }
    }

    private func balancesFooter(_ usage: ProviderUsage) -> some View {
        HStack(spacing: 5) {
            ForEach(usage.balances, id: \.self) { balance in
                BalanceChip(balance, compact: true, showExpiry: true)
            }
            Spacer(minLength: 4)
            Text("% \(metricName(remaining: remaining))")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .fixedSize()
        }
    }
}

private struct LargeQuotaCard: View {
    @Environment(\.showsRemaining) private var remaining
    let window: UsageWindow
    let kind: ProviderUsage.Kind
    let now: Date
    var showExactReset = false
    var compact = false

    private var compactLabel: String {
        window.label
            .replacingOccurrences(of: "5-hour · ", with: "5h · ")
            .replacingOccurrences(of: "Weekly · ", with: "Wk · ")
            .replacingOccurrences(of: "Claude & GPT", with: "Claude/GPT")
    }

    var body: some View {
        let warning = warningColor(window.used)
        let reset = window.resetsAt.map { $0.timeIntervalSince(now) > 0 ? "↻ \(formatCountdown($0.timeIntervalSince(now)))" : "Reset" }
        VStack(alignment: .leading, spacing: compact ? 3 : 5) {
            HStack(spacing: 4) {
                Text(compactLabel)
                    .font(.system(size: compact ? 9.5 : 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(reset ?? "Not started")
                    .font(.system(size: compact ? 9 : 9.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(window.shown(remaining: remaining), format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: compact ? 16 : 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(warning ?? .primary)
                Text(metricName(remaining: remaining))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .monospacedDigit()
            .lineLimit(1)
            UsageBar(value: window.shown(remaining: remaining), colors: warning.map { [$0.opacity(0.8), $0] } ?? kind.colors)
                .frame(height: compact ? 4 : 5)
            if showExactReset, let resetDate = window.resetsAt {
                let formatted = Calendar.current.isDateInToday(resetDate)
                    ? "Resets today at \(resetDate.formatted(date: .omitted, time: .shortened))"
                    : "Resets \(resetDate.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"
                Text(formatted)
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(compact ? 7 : 9)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 10, style: .continuous))
    }
}

private struct LargeStatCard: View {
    let caption: String
    let value: String
    let sub: String?
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 1 : 2) {
            Text(caption)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
            if compact {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(value)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    if let sub {
                        Text(sub)
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()
                .lineLimit(1)
            } else {
                Text(value)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                if let sub {
                    Text(sub)
                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, compact ? 7 : 9)
        .padding(.vertical, compact ? 5 : 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 10, style: .continuous))
    }
}

private struct LargeActivityCard: View {
    let history: TokenHistory
    let kind: ProviderUsage.Kind
    var compact = false

    private var priced: Bool { history.monthCost != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(priced ? "30-day cost estimate" : "30-day token activity")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(priced
                     ? "\(formatCost(history.monthCost ?? 0)) · today \(formatCost(history.today?.cost ?? 0))"
                     : "\(compactTokens(history.monthTokens)) · today \(compactTokens(history.today?.tokens ?? 0))")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            ActivityBars(history: history, kind: kind, height: compact ? 22 : 34, spacing: 2.5)
        }
        .padding(compact ? 7 : 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 11, style: .continuous))
    }
}

private struct LargeBalancesDetailCard: View {
    let usage: ProviderUsage
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Account & Balances")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(usage.balances, id: \.self) { balance in
                    BalanceChip(balance, compact: false, showExpiry: true)
                }
                Spacer(minLength: 0)
            }
            if let help = usage.balances.first?.help {
                Text(help)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 11, style: .continuous))
    }
}
