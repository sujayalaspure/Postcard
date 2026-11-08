import AppCore
import SwiftUI
import TLEModels

/// Year / month filter controls for the sidebar.
public struct FiltersView: View {
    @Environment(AppModel.self) private var model
    public init() {}

    private static let monthNames = MonthFormat.shortNames

    public var body: some View {
        @Bindable var model = model
        let counts = placeCounts()

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Year").font(.subheadline.weight(.semibold))
                Spacer()
                if model.filter.isActive {
                    Button("All") { model.filter = PlaceFilter() }
                        .buttonStyle(.link)
                        .help("Show all years and months")
                }
            }
            if model.availableYears.isEmpty {
                Text("No data yet").font(.caption).foregroundStyle(.secondary)
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(model.availableYears.reversed(), id: \.self) { year in
                        chip("\(year)", count: counts.years[year] ?? 0, isOn: model.filter.years.contains(year)) {
                            toggle(&model.filter.years, year)
                        }
                    }
                }
            }

            Text("Month").font(.subheadline.weight(.semibold))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(1...12, id: \.self) { m in
                    chip(Self.monthNames[m - 1], count: nil, isOn: model.filter.months.contains(m)) {
                        toggle(&model.filter.months, m)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func toggle(_ set: inout Set<Int>, _ value: Int) {
        if set.contains(value) { set.remove(value) } else { set.insert(value) }
    }

    private func placeCounts() -> (years: [Int: Int], total: Int) {
        var years: [Int: Int] = [:]
        for p in model.places { if let y = Int(p.month.prefix(4)) { years[y, default: 0] += 1 } }
        return (years, model.places.count)
    }

    private func chip(_ label: String, count: Int?, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(label)
                if let count { Text("\(count)").font(.caption2).foregroundStyle(isOn ? .white.opacity(0.8) : .secondary) }
            }
            .font(.callout.weight(.medium))
            .monospacedDigit()
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(isOn ? Color.accentColor : Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .foregroundStyle(isOn ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Simple wrapping layout for year chips.
private struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 240
        let rows = arrange(subviews, width: width)
        return CGSize(width: width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews, width: bounds.width)
        for (i, origin) in rows.origins.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], height: CGFloat) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
        return (origins, y + rowH)
    }
}
