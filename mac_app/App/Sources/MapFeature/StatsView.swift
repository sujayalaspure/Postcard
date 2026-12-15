import AppCore
import Charts
import SwiftUI
import TLEModels

/// Year summary sheet.
public struct StatsView: View {
    @Environment(AppModel.self) private var model
    @State private var year: Int?
    @State private var summary: YearSummary?

    public init() {}

    private var selectedYear: Int? {
        year ?? model.filter.years.max() ?? model.availableYears.last
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Year Stats").font(.title2.weight(.semibold))
                Spacer()
                if !model.availableYears.isEmpty {
                    Picker("Year", selection: Binding(get: { selectedYear ?? 0 }, set: { year = $0 })) {
                        ForEach(model.availableYears.reversed(), id: \.self) { Text(String($0)).tag($0) }
                    }
                    .fixedSize()
                }
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                if let summary, summary.placeCount > 0 {
                    content(summary)
                        .padding(20)
                } else {
                    ContentUnavailableView("No data for this year", systemImage: "chart.bar",
                                           description: Text("Add folders with geotagged photos or videos to see statistics."))
                        .frame(maxWidth: .infinity, minHeight: 280)
                }
            }
            .task(id: selectedYear) {
                guard let y = selectedYear else { summary = nil; return }
                summary = await model.loadYearSummary(year: y)
            }

            Divider()
            HStack {
                Spacer()
                Button("Done") { model.showStats = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 560, height: 560)
    }

    @ViewBuilder
    private func content(_ s: YearSummary) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                tile("Places", "\(s.placeCount)", "mappin.and.ellipse")
                tile("Countries", "\(s.countries.count)", "globe")
                tile("Travelled", Self.km(s.kmTravelled), "airplane")
                tile("Busiest month", s.busiestMonth.map(MonthFormat.long) ?? "–", "calendar")
                tile("Photos / videos", "\(s.photoCount) / \(s.videoCount)", "photo.on.rectangle")
                tile("Located", "\(s.locatedMediaCount)", "location.fill")
            }

            if !s.countries.isEmpty {
                Text(s.countries.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Located media per month").font(.headline)
                Chart(monthlyCounts(year: s.year), id: \.month) { item in
                    BarMark(x: .value("Month", item.month), y: .value("Media", item.count))
                        .foregroundStyle(Color.accentColor.gradient)
                        .cornerRadius(3)
                }
                .chartXScale(domain: 1...12)
                .chartXAxis {
                    AxisMarks(values: Array(1...12)) { v in
                        AxisValueLabel {
                            if let m = v.as(Int.self) { Text(MonthFormat.shortNames[m - 1].prefix(1)) }
                        }
                    }
                }
                .frame(height: 180)
            }
        }
    }

    private func monthlyCounts(year: Int) -> [(month: Int, count: Int)] {
        var counts = [Int](repeating: 0, count: 12)
        for p in model.places {
            let bytes = Array(p.month.utf8)
            guard bytes.count == 7, bytes[4] == 45 else { continue }
            var y = 0
            for i in 0..<4 {
                let b = bytes[i]
                guard b >= 48 && b <= 57 else { y = -1; break }
                y = y * 10 + Int(b - 48)
            }
            guard y == year, bytes[5] >= 48 && bytes[5] <= 57, bytes[6] >= 48 && bytes[6] <= 57 else { continue }
            let m = Int(bytes[5] - 48) * 10 + Int(bytes[6] - 48)
            if (1...12).contains(m) { counts[m - 1] += p.mediaCount }
        }
        return (1...12).map { ($0, counts[$0 - 1]) }
    }

    private static func km(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(0))) + " km"
    }

    private func tile(_ title: String, _ value: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol)
                .font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
