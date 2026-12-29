import Charts
import SwiftUI
import TransitKit

/// 同一色系，靠深浅分开
extension RideMode {
    var title: String {
        switch self {
        case .rail: "轨道交通"
        case .bus: "公交"
        case .other: "其他"
        }
    }

    var uiColor: UIColor {
        switch self {
        case .rail: .accent
        case .bus: UIColor { UIColor(rgb: $0.userInterfaceStyle == .dark ? 0x8F5A2C : 0xF0C79A) }
        case .other: .systemGray
        }
    }

    var color: Color { Color(uiColor: uiColor) }
}

/// 总趟数和柱状图，按交通方式分色。按住柱子，上面和图例的数字换成那一段的。Swift Charts 只有 SwiftUI 接口。
struct TripChart: View {
    let title: String?
    let trips: [Trip]
    let spent: String
    let buckets: [TripBucket]
    @State private var selected: Int?

    private var bucket: TripBucket? { selected.flatMap { buckets.indices.contains($0) ? buckets[$0] : nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let text = bucket.map(Self.name) ?? title {
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\((bucket?.trips ?? trips).count)")
                    .font(.system(.largeTitle, design: .rounded, weight: .semibold)).monospacedDigit()
                Text("趟").font(.headline)
                Spacer()
                Text(bucket.map { Format.money($0.trips.reduce(0) { $0 + $1.start.amount + ($1.end?.amount ?? 0) }) } ?? spent)
                    .font(.system(.title3, design: .rounded, weight: .medium)).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            if !buckets.isEmpty { chart.padding(.top, 12) }
            legend.padding(.top, buckets.isEmpty ? 6 : 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 整段时间里有的才列，按住时不增减，免得跳动
    private var modes: [RideMode] { RideMode.allCases.filter { mode in trips.contains { $0.mode == mode } } }

    private var legend: some View {
        HStack(spacing: 16) {
            ForEach(modes, id: \.self) { mode in
                HStack(spacing: 6) {
                    Circle().fill(mode.color).frame(width: 8, height: 8)
                    Text(mode.title).foregroundStyle(.secondary)
                    Text("\((bucket?.trips ?? trips).count { $0.mode == mode })").monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.footnote)
    }

    private struct Segment: Identifiable {
        var id: String { "\(index) \(mode)" }
        var index: Int
        var mode: RideMode
        var from: Int
        var count: Int
        var isTop: Bool
    }

    /// 一根柱子从下往上叠
    private var segments: [Segment] {
        var segments: [Segment] = []
        for (index, bucket) in buckets.enumerated() {
            var total = 0
            for mode in modes {
                let count = bucket.trips.count { $0.mode == mode }
                guard count > 0 else { continue }
                segments.append(Segment(index: index, mode: mode, from: total, count: count, isTop: total + count == bucket.trips.count))
                total += count
            }
        }
        return segments
    }

    private var chart: some View {
        Chart(segments) { segment in
            let radius: CGFloat = segment.isTop ? 3 : 0
            RectangleMark(xStart: .value("时间", Double(segment.index) - 0.36), xEnd: .value("时间", Double(segment.index) + 0.36),
                          yStart: .value("趟数", segment.from), yEnd: .value("趟数", segment.from + segment.count))
                .foregroundStyle(segment.mode.color.mix(with: Color(uiColor: .secondarySystemGroupedBackground), by: selected == nil || selected == segment.index ? 0 : 0.5))
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius))
                .accessibilityLabel(Self.name(buckets[segment.index]))
                .accessibilityValue("\(segment.mode.title) \(segment.count) 趟")
        }
        .chartXScale(domain: -0.5...(Double(buckets.count) - 0.5))
        .chartXSelection(value: $selected)
        .chartXAxis {
            AxisMarks(values: labels.map(\.index)) { value in
                AxisValueLabel(anchor: .top) {
                    if let index = value.as(Int.self), let label = labels.first(where: { $0.index == index }) { Text(label.text).fixedSize() }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine()
                // 趟数没有小数
                if let count = value.as(Double.self), count == count.rounded() { AxisValueLabel { Text("\(Int(count))") } }
            }
        }
        .frame(height: 150)
        .sensoryFeedback(.selection, trigger: selected)
    }

    /// 横轴只标得下几个
    private var labels: [(index: Int, text: String)] {
        guard let unit = buckets.first?.unit else { return [] }
        let calendar = ChinaTime.calendar
        let starts = buckets.map { calendar.dateComponents([.year, .month, .day, .weekday], from: $0.interval.start) }
        let all: [(index: Int, text: String)] = starts.enumerated().compactMap { index, date in
            switch unit {
            case .day where buckets.count <= 7: (index, ["日", "一", "二", "三", "四", "五", "六"][date.weekday! - 1])
            case .day: index % 7 == 0 ? (index, "\(date.day!)日") : nil
            case .week: index == 0 || starts[index - 1].month != date.month ? (index, "\(date.month!)月") : nil
            case .month where buckets.count <= 13: buckets.count <= 7 || index % 2 == 0 ? (index, "\(date.month!)月") : nil
            case .month, .quarter: index == 0 || starts[index - 1].year != date.year ? (index, "\(date.year!)") : nil
            }
        }
        // 开头那段太短，字会和下一个叠在一起
        return all.count > 1 && all[1].index - all[0].index < 2 && buckets.count > 7 ? Array(all.dropFirst()) : all
    }

    private static func name(_ bucket: TripBucket) -> String {
        let start = bucket.interval.start
        switch bucket.unit {
        case .day: return Format.span(start, start)
        case .week: return Format.span(start, bucket.interval.end - 1)
        case .month: return Format.month(start)
        case .quarter:
            let date = ChinaTime.calendar.dateComponents([.year, .month], from: start)
            return "\(date.year!)年第\((date.month! - 1) / 3 + 1)季度"
        }
    }
}
