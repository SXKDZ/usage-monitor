import ServiceManagement
import SwiftUI
import UsageKit

// MARK: - Popover

/// One tool at a time, as a dashboard of tiles: limits, account, tokens and cost.
struct ContentView: View {
    @Environment(UsageStore.self) private var store
    @AppStorage("selectedTool") private var selected: ProviderUsage.Kind = .claude

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 6) {
                ForEach(store.usages) { usage in
                    ToolTab(kind: usage.kind, isSelected: usage.kind == selected) { selected = usage.kind }
                }
                Spacer(minLength: 6)
                @Bindable var store = store
                Picker("Show", selection: $store.showsRemaining) {
                    Text("Used").tag(false)
                    Text("Left").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .help("Show how much of each limit is used, or how much is left")
            }

            if let usage = store.usages.first(where: { $0.kind == selected }) {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Dashboard(usage: usage, now: context.date)
                }
                .animation(.smooth, value: usage)
            }

            Footer()
        }
        .environment(\.showsRemaining, store.showsRemaining)
        .padding(14)
        .frame(width: 400)
        .task { await store.refreshIfStale() }
    }
}

private struct ToolTab: View {
    let kind: ProviderUsage.Kind
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                ProviderMark(kind: kind, size: 16)
                Text(kind.title).font(.callout.weight(.medium)).lineLimit(1)
            }
            .padding(.leading, 4)
            .padding(.trailing, 9)
            .padding(.vertical, 4)
            .background(isSelected ? Color.primary.opacity(0.1) : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(isSelected ? 0.12 : 0.06)))
            .foregroundStyle(isSelected ? .primary : .secondary)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

private struct Footer: View {
    @Environment(UsageStore.self) private var store

    var body: some View {
        HStack(spacing: 8) {
            if let updated = store.updatedAt {
                Text("Updated \(updated.formatted(date: .omitted, time: .shortened))")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await store.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .symbolEffect(.rotate, isActive: store.isLoading)
                    .modifier(CircleButton())
            }
            .buttonStyle(.plain)
            .disabled(store.isLoading)
            .help("Refresh")
            SettingsMenu()
        }
        .padding(.horizontal, 2)
    }
}

private struct CircleButton: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 24, height: 24)
            .background(Color.primary.opacity(0.08), in: Circle())
            .contentShape(Circle())
    }
}

private struct SettingsMenu: View {
    @Environment(UsageStore.self) private var store
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        @Bindable var store = store
        Menu {
            Picker("Menu Bar Shows", selection: $store.menuBarTool) {
                ForEach(ProviderUsage.Kind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                Divider()
                Text("Closest to a Limit").tag(ProviderUsage.Kind?.none)
            }
            Toggle("Launch at Login", isOn: $launchAtLogin)
            Divider()
            Button("Quit Usage Monitor") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Image(systemName: "gearshape.fill").modifier(CircleButton())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Settings")
        .onChange(of: launchAtLogin) { _, enabled in
            do {
                if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
    }
}

// MARK: - Dashboard

private struct Dashboard: View {
    let usage: ProviderUsage
    let now: Date

    var body: some View {
        VStack(spacing: 10) {
            if usage.windows.isEmpty && usage.error == nil {
                Tile(caption: "Loading") { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
            }
            // Limits and the account tile, two per row with matching heights; a lone last tile spans the row.
            let wideAccount = usage.windows.count % 2 == 0
            let tiles: [AnyView] = usage.windows.map { AnyView(QuotaTile(window: $0, kind: usage.kind, now: now)) }
                + [AnyView(AccountTile(usage: usage, now: now, wide: wideAccount))]
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(Array(stride(from: 0, to: tiles.count, by: 2)), id: \.self) { i in
                    GridRow {
                        if i + 1 < tiles.count {
                            tiles[i]
                            tiles[i + 1]
                        } else {
                            tiles[i].gridCellColumns(2)
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if let history = usage.history {
                HStack(spacing: 10) {
                    NumberTile(caption: "Today", value: history.today?.tokens ?? 0, unit: "tokens")
                    NumberTile(caption: "30 days", value: history.monthTokens, unit: "tokens")
                    NumberTile(caption: "All time", value: history.totalTokens, unit: "tokens")
                }
                ActivityTile(history: history, kind: usage.kind)
            }
            if let error = usage.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .symbolRenderingMode(.multicolor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// A rounded card with a small caption, the building block of the dashboard.
private struct Tile<Content: View>: View {
    let caption: String
    var trailing: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(caption).lineLimit(1)
                Spacer(minLength: 4)
                if let trailing { Text(trailing).lineLimit(1).monospacedDigit() }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }
}

/// One limit: the big number in the chosen mode, the other one small, a bar and the reset countdown.
private struct QuotaTile: View {
    @Environment(\.showsRemaining) private var remaining
    let window: UsageWindow
    let kind: ProviderUsage.Kind
    let now: Date

    var body: some View {
        let warning = warningColor(window.used)
        let reset = window.resetsAt.map { $0.timeIntervalSince(now) > 0 ? "↻ \(countdown($0.timeIntervalSince(now)))" : "Reset" }
        Tile(caption: window.label, trailing: reset ?? "Not started") {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(window.shown(remaining: remaining), format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(warning ?? .primary)
                Text(metricName(remaining: remaining)).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text("\(window.shown(remaining: !remaining).formatted(.percent.precision(.fractionLength(0)))) \(metricName(remaining: !remaining))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .monospacedDigit()
            UsageBar(value: window.shown(remaining: remaining), colors: warning.map { [$0.opacity(0.8), $0] } ?? kind.colors)
                .frame(height: 6)
        }
        .help(window.resetsAt.map { "Resets \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "This limit hasn't started")
    }
}

/// Who's signed in, on which plan, and what they can spend beyond the limits.
private struct AccountTile: View {
    let usage: ProviderUsage
    let now: Date
    var wide = false

    var body: some View {
        Tile(caption: "Account") {
            // Full-width: plan on the left, balances on the right. Half-width: stacked.
            if wide {
                HStack(alignment: .top) {
                    plan
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 6) { balances(alignment: .trailing) }
                }
            } else {
                plan
                balances(alignment: .leading)
            }
        }
    }

    private var plan: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(usage.plan ?? usage.kind.title)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(usage.kind.tint)
                .lineLimit(1)
            if let account = usage.account {
                Text(account).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private func balances(alignment: HorizontalAlignment) -> some View {
        ForEach(usage.balances, id: \.self) { balance in
            VStack(alignment: alignment, spacing: 1) {
                Label(balance.text, systemImage: balance.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(balance.available ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                if let expires = balance.expires {
                    Text("Next expires \(expires.formatted(.dateTime.month(.abbreviated).day().hour().minute()))")
                        .font(.caption2)
                        .foregroundStyle(expires.timeIntervalSince(now) < 7 * 86_400 ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
                }
            }
            .help(balance.help)
        }
    }
}

private struct NumberTile: View {
    let caption: String
    let value: Int
    let unit: String

    var body: some View {
        Tile(caption: caption) {
            Text(compact(value))
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .help("\(value.formatted()) \(unit)")
        }
    }
}

/// The last 30 days as bars: estimated cost where prices are known (Claude), otherwise tokens.
private struct ActivityTile: View {
    let history: TokenHistory
    let kind: ProviderUsage.Kind

    private var priced: Bool { history.monthCost != nil }

    var body: some View {
        Tile(caption: priced ? "Cost estimate" : "Token activity", trailing: "Today") {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(priced ? money(history.monthCost ?? 0) : compact(history.monthTokens))
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                    Text("Last 30 days").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(priced ? money(history.today?.cost ?? 0) : compact(history.today?.tokens ?? 0))
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                    Text(priced ? "Estimate · not a bill" : "tokens").font(.caption).foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            bars
        }
        .help(priced ? "What these tokens would cost at Anthropic API list prices; your plan isn't billed per token" : "Tokens per day from local session logs")
    }

    private var bars: some View {
        let values = history.days.map { priced ? ($0.cost ?? 0) : Double($0.tokens) }
        let peak = max(values.max() ?? 0, .leastNonzeroMagnitude)
        return HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(history.days.enumerated()), id: \.offset) { i, day in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(i == history.days.count - 1 ? AnyShapeStyle(kind.tint) : AnyShapeStyle(kind.tint.opacity(0.45)))
                    .frame(height: values[i] > 0 ? max(2, 44 * values[i] / peak) : 1)
                    .frame(maxWidth: .infinity)
                    .help("\(day.date.formatted(.dateTime.month(.abbreviated).day())): \(compact(day.tokens)) tokens"
                          + (day.cost.map { " · \(money($0))" } ?? ""))
            }
        }
        .frame(height: 44, alignment: .bottom)
    }
}

// MARK: - Formatting

/// 51_600_000 → "51.6M"
private func compact(_ value: Int) -> String {
    value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
}

private func money(_ value: Double) -> String {
    value.formatted(.currency(code: "USD").precision(.fractionLength(value >= 1000 ? 0 : 2)))
}

/// 90_000 s → "1d 1h", 7_500 s → "2h 5m"
private func countdown(_ seconds: TimeInterval) -> String {
    let minutes = Int(seconds / 60)
    let (d, h, m) = (minutes / 1440, minutes % 1440 / 60, minutes % 60)
    if d > 0 { return "\(d)d \(h)h" }
    if h > 0 { return "\(h)h \(m)m" }
    return "\(max(m, 1))m"
}

// MARK: - Menu bar label

struct MenuBarLabel: View {
    let store: UsageStore

    var body: some View {
        // The chosen tool's tightest limit (or the tightest across all tools), with that tool's symbol
        // and how long until that limit resets: "✳ 26% · 2h".
        let candidates = store.usages.filter { store.menuBarTool == nil || $0.kind == store.menuBarTool }
        let tightest = candidates
            .compactMap { usage in usage.windows.max { $0.used < $1.used }.map { (usage.kind, $0) } }
            .max { $0.1.used < $1.1.used }
        let items: [(symbol: String, text: String)] = if let (kind, window) = tightest {
            [(kind.symbol, [window.shown(remaining: store.showsRemaining).formatted(.percent.precision(.fractionLength(0))),
                            window.resetsAt.flatMap(Self.shortCountdown)].compactMap { $0 }.joined(separator: " · "))]
        } else if let kind = store.menuBarTool {
            [(kind.symbol, "–")]
        } else {
            [("gauge.with.dots.needle.33percent", "")]
        }
        Image(nsImage: Self.image(items))
            .help(summary)
    }

    /// "2h", "45m", "5d": time until a reset, compact enough for the menu bar.
    private static func shortCountdown(_ date: Date) -> String? {
        let minutes = Int(date.timeIntervalSinceNow / 60)
        guard minutes > 0 else { return nil }
        return minutes >= 1440 ? "\(minutes / 1440)d" : minutes >= 60 ? "\(minutes / 60)h" : "\(minutes)m"
    }

    /// Every tool's tightest limit, for the tooltip.
    private var summary: String {
        store.usages.map { usage in
            let value = usage.windows.map(\.used).max().map { store.showsRemaining ? 1 - $0 : $0 }
            let text = value?.formatted(.percent.precision(.fractionLength(0))) ?? "–"
            return "\(usage.kind.title): \(text) \(metricName(remaining: store.showsRemaining))"
        }
        .joined(separator: "\n")
    }

    /// The status bar draws an Image and a Text side by side without aligning them (and drops
    /// symbols embedded in Text), so render everything into one template image, centered together.
    @MainActor static func image(_ items: [(symbol: String, text: String)]) -> NSImage {
        let content = HStack(spacing: 9) {
            ForEach(items.indices, id: \.self) { i in
                HStack(spacing: 3) {
                    Image(systemName: items[i].symbol)
                        .font(.system(size: items[i].symbol.hasPrefix("chevron") ? 8.5 : 11, weight: .bold))
                    if !items[i].text.isEmpty { Text(items[i].text).monospacedDigit() }
                }
            }
        }
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(.black)
        .padding(.vertical, 1)

        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage(systemSymbolName: "gauge.with.dots.needle.33percent",
                                                accessibilityDescription: "Usage")!
        image.isTemplate = true // tinted by the menu bar for light and dark appearances
        return image
    }
}
