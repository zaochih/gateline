import TransitKit
import UIKit

/// 本月累计与各档折扣。
final class MonthlyTotalViewController: RowsViewController {
    init(_ total: MonthlyTotal) {
        let discount = total.discount
        var now = [Row(title: "本月累计", value: Format.total(total))]
        // 记录不全就不知道到了哪一档
        if total.isComplete {
            now.append(Row(title: "下次乘车", value: Format.discount(total.tier.percent)))
            if let next = total.next {
                now.append(Row(title: "距\(Format.discount(next.percent))", value: Format.money(next.from - total.amount)))
            }
        }
        let tiers = discount.tiers.map { Row(title: $0.from == 0 ? "起始" : "满 \(Format.money($0.from))", value: Format.discount($0.percent)) }
        super.init(title: discount.name, sections: [
            (nil, now),
            ("每自然月", tiers),
            (nil, [Row(title: "优惠政策核对日期", value: discount.checked)]),
        ], leading: 1)
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
