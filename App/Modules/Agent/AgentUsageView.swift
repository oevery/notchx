import SwiftUI

struct AgentUsageView: View {
    let usage: MagpieUsage
    let openMagpie: () -> Void
    @State private var metric = Metric.tokens
    @State private var byAgent = false
    @State private var inspectedHour: String?

    private enum Metric: String, CaseIterable {
        case tokens = "Tokens"
        case cost = "Estimated cost"
        case calls = "Requests"

        func value(_ bucket: MagpieUsage.Bucket) -> Double {
            switch self {
            case .tokens: Double(bucket.totalTokens)
            case .cost: bucket.cost ?? 0
            case .calls: Double(bucket.calls)
            }
        }

        func display(_ bucket: MagpieUsage.Bucket) -> String {
            switch self {
            case .tokens: AgentUsageView.compact(bucket.totalTokens)
            case .cost: AgentUsageView.dollars(bucket.cost)
            case .calls: bucket.calls.formatted(.number.locale(L10n.locale))
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4), spacing: 8) {
                statistic("Estimated cost", value: Self.dollars(usage.cost))
                statistic("Total tokens", value: Self.compact(usage.totalTokens))
                    .help(L10n.format("Input %@ · Output %@ · Cache read %@ · Cache write %@",
                                      usage.input.formatted(), usage.output.formatted(),
                                      (usage.cacheRead ?? 0).formatted(), (usage.cacheWrite ?? 0).formatted()))
                statistic("Requests", value: usage.calls.formatted(.number.locale(L10n.locale)))
                statistic("Cache hit rate", value: usage.cacheHitRate.map { Self.percent($0) } ?? "—")
            }
            if (usage.unpriced ?? 0) > 0 {
                Text("Partially priced").font(IslandTypography.metadata)
            }
            if let hours = usage.series, !hours.isEmpty {
                IslandDivider()
                trend(hours)
            }
            if let by = usage.by {
                breakdown(by)
            }
            Button(action: openMagpie) {
                Label("Open Magpie", systemImage: "arrow.up.right")
            }
            .buttonStyle(IslandButtonStyle(.quiet))
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .basicControlSize(.small)
    }

    private func statistic(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: L10n.text(label)).font(IslandTypography.metadata)
            Text(verbatim: value).monospacedDigit().font(.system(size: 17, weight: .medium))
                .foregroundStyle(IslandPalette.primary).lineLimit(1).minimumScaleFactor(0.72)
        }
        .accessibilityElement(children: .combine)
    }

    private func trend(_ hours: [MagpieUsage.Bucket]) -> some View {
        let peak = hours.map(metric.value).max() ?? 0
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                IslandSectionHeading(title: Text("Hourly usage"))
                if let hour = hours.first(where: { $0.label == inspectedHour && $0.label != nil }) {
                    Text(verbatim: hourText(hour)).monospacedDigit()
                }
                Spacer()
                IslandMenuButton(label: L10n.text("Usage metric"), title: L10n.text(metric.rawValue),
                                 module: .agent, items: Metric.allCases.map { option in
                    IslandMenuItem(title: L10n.text(option.rawValue), isSelected: metric == option) {
                        metric = option
                    }
                }).fixedSize()
            }
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(hours.enumerated()), id: \.offset) { index, hour in
                    let value = metric.value(hour)
                    let height = peak > 0 && value > 0 ? max(3, 54 * value / peak) : 1
                    let highlighted = inspectedHour != nil && hour.label == inspectedHour
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white.opacity(highlighted ? 0.98 : value > 0 ? 0.65 : 0.14))
                            .frame(height: height)
                            .frame(maxWidth: .infinity, minHeight: 54, alignment: .bottom)
                        Text(verbatim: index.isMultiple(of: 6) ? hour.label ?? "" : "")
                            .font(IslandTypography.metadata).monospacedDigit().frame(height: 14)
                    }
                    .frame(maxWidth: .infinity).contentShape(Rectangle())
                    .onHover { inside in
                        if inside { inspectedHour = hour.label }
                        else if inspectedHour == hour.label { inspectedHour = nil }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: hourText(hour)))
                }
            }
        }
    }

    private func hourText(_ hour: MagpieUsage.Bucket) -> String {
        [hour.label.map { $0 + ":00" }, metric.display(hour)].compactMap { $0 }.joined(separator: " · ")
    }

    private func breakdown(_ by: MagpieUsage.Breakdown) -> some View {
        let data = (byAgent ? by.agent : by.model) ?? []
        let top = data.sorted { metric.value($0) > metric.value($1) }.prefix(3)
        let total = data.reduce(0.0) { $0 + metric.value($1) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                IslandSectionHeading(title: Text("Top usage"))
                Spacer()
                IslandSegmentedPicker(title: L10n.text("Group by"), options: [false, true], selection: $byAgent) {
                    L10n.text($0 ? "Agent" : "Model")
                }.fixedSize()
            }
            if total > 0 {
                ForEach(Array(top.enumerated()), id: \.offset) { _, item in
                    let id = item.id ?? "—"
                    let name = byAgent ? (usage.client(for: id) ?? MagpiePlugin.Client(id)).name : id
                    let share = metric.value(item) / total
                    HStack(spacing: 10) {
                        Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading).help(name)
                        GeometryReader { geometry in
                            Capsule().fill(Color.white.opacity(0.12))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(Color.white.opacity(0.68))
                                        .frame(width: geometry.size.width * min(1, max(0, share)))
                                }
                        }.frame(height: 5).accessibilityHidden(true)
                        Text(verbatim: metric.display(item)).frame(minWidth: 72, alignment: .trailing)
                        Text(verbatim: Self.percent(share)).frame(minWidth: 42, alignment: .trailing)
                    }
                    .monospacedDigit().frame(minHeight: 20)
                    .accessibilityElement(children: .combine)
                }
            } else {
                Text("No usage for this metric")
            }
        }
    }

    private static func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)).locale(L10n.locale))
    }

    private static func dollars(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value.formatted(.currency(code: "USD").locale(L10n.locale))
    }

    private static func compact(_ tokens: Int64) -> String {
        for (scale, suffix) in [(1_000_000_000, "B"), (1_000_000, "M"), (1_000, "K")] where tokens >= scale {
            let value = Double(tokens) / Double(scale)
            return value.formatted(.number.precision(.fractionLength(0...1)).locale(L10n.locale)) + suffix
        }
        return tokens.formatted()
    }
}
