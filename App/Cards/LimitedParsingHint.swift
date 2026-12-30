import TransitKit
import UIKit

/// 车站只写在 1A 里、下次进站就被覆盖的地铁，提醒趁早读卡。卡片页与首页共用，在一处关了另一处也不再出现。
struct LimitedParsingHint: Hashable {
    static let didDismiss = Notification.Name("LimitedParsingHint.didDismiss")
    private static let dismissedKey = "limitedParsingDismissedAt"
    private static var dismissedAt: Date? { UserDefaults.standard.object(forKey: dismissedKey) as? Date }

    let text: String

    /// 卡片页：72 小时内坐过的，写明是哪座城市。没坐过的也不知道会去哪，交通联合的卡先列出已知的，关掉后不再出现
    init?(_ wallet: Wallet) {
        if let ride = wallet.overwrittenRide() {
            self.init([ride])
        } else if wallet.application == .tUnion, Self.dismissedAt == nil {
            self.init(cities: [])
        } else {
            return nil
        }
    }

    /// 首页：任一张卡里有因此认不出车站的乘车，不限时间
    init?(_ rides: [Event]) {
        // 关掉之后 72 小时内的乘车算同一次出行，再往后的才又提醒
        let rides = rides.filter { ride in Self.dismissedAt.map { ride.date.timeIntervalSince($0) >= 72 * 3600 } ?? true }
        guard !rides.isEmpty else { return nil }
        self.init(cities: rides.compactMap(\.stop.city))
    }

    /// 不知道是哪座城市的，列出实卡见过的
    private init(cities: [String]) {
        guard !cities.isEmpty else {
            text = String(localized: "福州地铁、武汉地铁等运营商仅在交通卡 1A 区域记录线路与站点信息。这些信息不会被写入行程记录，且会在每次进站后被覆写。若要保留可解析的完整记录，请在行程结束后、下次进站前读卡。")
            return
        }
        var seen: Set<String> = []
        let names = cities.filter { seen.insert($0).inserted }
            .map { StationDatabase.shared.cityName($0).map { NameLanguage.withoutProvince(NameLanguage.ofApp($0)) } ?? $0 }
            .formatted(.list(type: .and).locale(.app))
        text = String(localized: "\(names)地铁仅在交通卡 1A 区域记录线路与站点信息。这些信息不会被写入行程记录，且会在每次进站后被覆写。若要保留可解析的完整记录，请在行程结束后、下次进站前读卡。")
    }

    static func dismiss() {
        UserDefaults.standard.set(Date(), forKey: dismissedKey)
        NotificationCenter.default.post(name: didDismiss, object: nil)
    }
}

final class LimitedParsingCell: UICollectionViewListCell {
    private let body = UILabel.make("", .preferredFont(forTextStyle: .subheadline), .secondaryLabel)

    override init(frame: CGRect) {
        super.init(frame: frame)
        let title = UILabel.make(String(localized: "受限的解析方式"), .preferredFont(forTextStyle: .headline))
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "xmark")
        configuration.preferredSymbolConfigurationForImage = .init(textStyle: .footnote, scale: .medium)
        configuration.baseForegroundColor = .secondaryLabel
        configuration.contentInsets = .zero
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in LimitedParsingHint.dismiss() })
        button.accessibilityLabel = String(localized: "关闭")
        let content = UIStackView(arrangedSubviews: [title, body])
        content.axis = .vertical
        content.spacing = 6
        contentView.fill(with: content)
        // 叉号对齐标题与右边距，可点范围向外伸到 44
        button.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(button)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
            button.centerXAnchor.constraint(equalTo: content.trailingAnchor, constant: -7),
            button.centerYAnchor.constraint(equalTo: title.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ hint: LimitedParsingHint) { body.text = hint.text }
}
