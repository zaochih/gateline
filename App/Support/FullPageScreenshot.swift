import UIKit

/// 可能有几百行的页面。另给一份同样的列表，在看不见的地方一段一段地画，不占着界面
@MainActor
protocol LongPage: UIViewController {
    var longList: UICollectionView { get }
    /// 数据源要有人拿着，列表自己不留
    func copyLongList() -> (list: UICollectionView, source: AnyObject)
}

/// 系统截图里的「整页」：把当前页面能滚动的内容画成 PDF 交给系统。
@MainActor
final class FullPageScreenshot: NSObject, UIScreenshotServiceDelegate {
    /// PDF 一页最高 14400，再长就分页
    private static let longestPage: CGFloat = 14400
    /// 正在画。这时列表是临时拉高的，各页不要把它摆回原位
    private(set) static var isDrawing = false
    private weak var window: UIWindow?
    /// 分段画到一半的
    private static var running: Task<Void, Never>?

    /// 页面的内容换了，画到一半的作废
    static func stop() { running?.cancel() }

    init(window: UIWindow) { self.window = window }

    func screenshotService(_ screenshotService: UIScreenshotService, generatePDFRepresentationWithCompletion completionHandler: @escaping (Data?, Int, CGRect) -> Void) {
        guard let window, let page = Self.top(of: window.rootViewController), let list = Self.list(in: page.view) else { return completionHandler(nil, 0, .zero) }
        if let page = sequence(first: list as UIResponder, next: \.next).lazy.compactMap({ $0 as? LongPage }).first, page.longList === list {
            Self.stop()
            Self.running = Task {
                let result = await Self.drawInParts(page)
                completionHandler(result?.0, result?.1 ?? 0, result?.2 ?? .zero)
            }
            return
        }
        let (data, index, visible) = Self.draw(list)
        completionHandler(data, index, visible)
    }

    private static func top(of root: UIViewController?) -> UIViewController? {
        var top = root
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    /// 一屏放不下的列表。分两栏时只看右边，左边是目录或摘要
    private static func list(in view: UIView) -> UIScrollView? {
        var found: [UIScrollView] = []
        func search(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0, view.window != nil else { return }
            if let list = view as? UIScrollView, list.isScrollEnabled, list.bounds.width > 200 { found.append(list) }
            view.subviews.forEach(search)
        }
        search(view)
        func left(_ list: UIScrollView) -> CGFloat { list.convert(list.bounds, to: nil).minX }
        guard let list = found.max(by: { left($0) < left($1) }), list.contentSize.height > shown(list).height + 1 else { return nil }
        return list
    }

    /// 眼前看到的是内容的哪一段，不算栏后面的
    private static func shown(_ list: UIScrollView) -> CGRect { list.bounds.inset(by: list.adjustedContentInset) }

    private static func glassButton(in view: UIView) -> UIButton? {
        // 滚过去的行藏着备用，里面的不算
        for view in view.subviews where !view.isHidden {
            if let button = view as? UIButton, button.configuration?.cornerStyle == .capsule { return button }
            if let button = glassButton(in: view) { return button }
        }
        return nil
    }

    private static func page(of list: UIScrollView) -> UIViewController? {
        var responder: UIResponder? = list
        while let next = responder?.next {
            if let page = next as? UIViewController, page.parent is UINavigationController { return page }
            responder = next
        }
        return nil
    }

    // MARK: 画

    /// 底色、标题与顶上的淡色，各段都一样
    @MainActor
    private struct Look {
        let background: UIColor
        let row: UIColor
        let title: NSAttributedString?
        /// 标题占的高度，在内容上方
        let header: CGFloat
        /// 大标题有时在内容上方，与另写的标题重叠
        let hidesAbove: Bool
        let washes: [UIView]
        let washImages: [(UIImage, CGRect)]

        init(_ list: UIScrollView) {
            let page = FullPageScreenshot.page(of: list)
            background = ([list.backgroundColor, page?.view.backgroundColor].compactMap(\.self).first { $0.cgColor.alpha > 0 } ?? .systemGroupedBackground).resolvedColor(with: list.traitCollection)
            row = .secondarySystemGroupedBackground.resolvedColor(with: list.traitCollection)
            // 导航栏不在内容里，标题要另写
            title = (page?.navigationItem.title ?? page?.title).map {
                NSAttributedString(string: $0, attributes: [.font: UIFont.preferredFont(forTextStyle: .headline), .foregroundColor: UIColor.label.resolvedColor(with: list.traitCollection)])
            }
            header = title.map { ceil($0.size().height) + 32 } ?? 0
            hidesAbove = page?.navigationItem.largeTitleDisplayMode != .never
            // 半透明的渐变直接画进 PDF 会成一块实色，先画成图片
            washes = list.subviews.filter { $0 is WashView && !$0.isHidden }
            washImages = washes.map { wash in
                (UIGraphicsImageRenderer(bounds: wash.bounds).image { wash.layer.render(in: $0.cgContext) }, wash.frame)
            }
        }
    }

    /// 玻璃按钮的图层里没有底色，只有显示在屏幕上时拍得到原样。看得见就照原样拍
    private static func picture(of button: UIButton?, in list: UIScrollView) -> (image: UIImage, frame: CGRect)? {
        guard let button, shown(list).contains(button.convert(button.bounds, to: list)) else { return nil }
        let area = button.bounds.insetBy(dx: -6, dy: -6) // 连同影子
        return (UIGraphicsImageRenderer(bounds: area).image { _ in button.drawHierarchy(in: button.bounds, afterScreenUpdates: false) }, button.convert(area, to: list))
    }

    /// 滚出屏幕、拍不到时，换成看着差不多的底色
    private static func flatten(_ button: UIButton) {
        guard let configuration = button.configuration else { return }
        var flat = UIButton.Configuration.plain()
        (flat.title, flat.contentInsets) = (configuration.title, configuration.contentInsets)
        (flat.baseForegroundColor, flat.cornerStyle) = (.label, .capsule)
        flat.background.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.1) : UIColor(white: 1, alpha: 0.65) }
        button.configuration = flat
    }

    private static func rows(_ list: UIScrollView) -> [CGRect] {
        let frames = if let list = list as? UICollectionView {
            list.indexPathsForVisibleItems.compactMap { list.layoutAttributesForItem(at: $0)?.frame }
        } else {
            (list as? UITableView)?.visibleCells.map(\.frame) ?? []
        }
        return frames.sorted { $0.minY < $1.minY }
    }

    /// 把内容的一段画成 PDF 的一页
    private static func paint(_ list: UIScrollView, _ part: ClosedRange<CGFloat>, _ look: Look, _ rows: [CGRect], _ button: (image: UIImage, frame: CGRect)? = nil, in renderer: UIGraphicsPDFRendererContext) {
        let width = list.bounds.width
        let bounds = CGRect(x: 0, y: 0, width: width, height: part.upperBound - part.lowerBound)
        renderer.beginPage(withBounds: bounds, pageInfo: [:])
        let context = renderer.cgContext
        look.background.setFill()
        context.fill(bounds)
        context.translateBy(x: 0, y: -part.lowerBound)
        context.saveGState()
        let top = look.hidesAbove ? max(part.lowerBound, 0) : part.lowerBound
        context.clip(to: CGRect(x: 0, y: top, width: width, height: part.upperBound - top))
        for (image, frame) in look.washImages where frame.maxY > part.lowerBound { image.draw(in: frame) }
        // 相邻两行的边不在整像素上，缩放时会露出一道底色，先垫上
        look.row.setFill()
        for (row, next) in zip(rows, rows.dropFirst()) where abs(row.maxY - next.minY) < 0.5 && row.minX == next.minX {
            context.fill(CGRect(x: row.minX, y: row.maxY - 1, width: row.width, height: 2))
        }
        list.layer.render(in: context)
        if let button { button.image.draw(in: button.frame) }
        context.restoreGState()
        guard part.lowerBound < 0, let title = look.title else { return }
        let size = title.size()
        title.draw(with: CGRect(x: max(20, (width - size.width) / 2), y: 16 - look.header, width: min(size.width, width - 40), height: size.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
    }

    /// 眼前这一屏在第几页的哪里。PDF 的原点在左下角
    private static func place(_ visible: CGRect, in pages: [ClosedRange<CGFloat>], width: CGFloat) -> (Int, CGRect) {
        let index = pages.firstIndex { $0.contains(max(visible.minY, 0)) } ?? 0
        return (index, CGRect(x: 0, y: pages[index].upperBound - visible.maxY, width: width, height: visible.height))
    }

    /// 列表平时只有眼前的几行。临时拉到与内容一样高，各行就都在了，画完再还原。
    /// 不用滚动，免得大标题跟着收放
    private static func draw(_ list: UIScrollView) -> (Data, Int, CGRect) {
        let (frame, offset, visible) = (list.frame, list.contentOffset, shown(list))
        let (page, look, color) = (page(of: list), Look(list), list.backgroundColor)
        let showsIndicator = list.showsVerticalScrollIndicator
        var edges: [Bool] = []
        isDrawing = true
        list.backgroundColor = .clear // 底色自己铺
        look.washes.forEach { $0.isHidden = true }
        list.showsVerticalScrollIndicator = false
        if #available(iOS 26, *) {
            // 边上的模糊画不进 PDF，会成一片紫色
            edges = [list.topEdgeEffect.isHidden, list.bottomEdgeEffect.isHidden]
            (list.topEdgeEffect.isHidden, list.bottomEdgeEffect.isHidden) = (true, true)
        }
        defer {
            isDrawing = false
            list.backgroundColor = color
            look.washes.forEach { $0.isHidden = false }
            list.frame = frame
            list.contentOffset = offset
            list.showsVerticalScrollIndicator = showsIndicator
            if #available(iOS 26, *) { (list.topEdgeEffect.isHidden, list.bottomEdgeEffect.isHidden) = (edges[0], edges[1]) }
            page?.view.setNeedsLayout()
            list.layoutIfNeeded()
        }
        // 从眼前的位置往上往下都要够得着。各行量准后总高会变，量到不变为止
        for _ in 0..<4 {
            let height = max(offset.y, 0) + list.contentSize.height + list.adjustedContentInset.top + list.adjustedContentInset.bottom
            if list.frame.height == height { break }
            list.frame.size.height = height
            list.contentOffset = CGPoint(x: offset.x, y: min(offset.y, 0))
            list.layoutIfNeeded()
        }
        let (rows, end) = (rows(list), list.contentSize.height)
        // 各页从内容的哪里到哪里，不从一行中间切开
        var pages: [ClosedRange<CGFloat>] = []
        var start = -look.header
        while start < end {
            var stop = min(start + longestPage, end)
            if stop < end, let cut = rows.first(where: { $0.minY < stop && $0.maxY > stop }), cut.minY > start { stop = cut.minY }
            pages.append(start...stop)
            start = stop
        }
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: list.bounds.width, height: 1)).pdfData { renderer in
            for page in pages { paint(list, page, look, rows, in: renderer) }
        }
        let (index, rect) = place(visible, in: pages, width: list.bounds.width)
        return (data, index, rect)
    }

    // MARK: 分段画

    /// 一段的高度，约十行。再高，每段占用界面的时间就长到看得出来
    private static let part: CGFloat = 500

    /// 屏幕上的列表一点不动。另一份从上到下一段段地排、一段段地画，中间让界面有空响应，最后在后台拼起来
    private static func drawInParts(_ page: LongPage) async -> (Data, Int, CGRect)? {
        let original = page.longList
        let (visible, look, width) = (shown(original), Look(original), original.bounds.width)
        let picture = picture(of: glassButton(in: original), in: original)
        let (list, source) = page.copyLongList()
        // 放进高度为零的容器，看不见也点不到。仍在原来的页面里，边距与深浅色才一样
        let holder = UIView(frame: CGRect(x: original.frame.minX, y: original.frame.minY, width: width, height: 0))
        holder.clipsToBounds = true
        holder.isUserInteractionEnabled = false
        holder.accessibilityElementsHidden = true
        holder.addSubview(list)
        page.view.addSubview(holder)
        defer { withExtendedLifetime(source) { holder.removeFromSuperview() } }
        list.delegate = nil
        list.contentInsetAdjustmentBehavior = original.contentInsetAdjustmentBehavior // 不然各行会给导航栏让位，越排越高
        list.showsVerticalScrollIndicator = false
        list.scrollsToTop = false
        if #available(iOS 26, *) { (list.topEdgeEffect.isHidden, list.bottomEdgeEffect.isHidden) = (true, true) }
        list.frame = CGRect(x: 0, y: 0, width: width, height: part)

        guard await rest(page) else { return nil }
        var parts: [(range: ClosedRange<CGFloat>, data: Data)] = []
        var start: CGFloat = 0
        while true {
            // 上面的都量准了，这一段量准之后位置就不会再变
            for _ in 0..<4 {
                list.contentOffset.y = start
                let height = list.contentSize.height
                list.layoutIfNeeded()
                if list.contentSize.height == height, list.contentOffset.y == start { break }
            }
            let rows = rows(list)
            let isLast = list.contentSize.height <= start + part
            // 最后一行多半只露出一截，留给下一段。取整，免得接缝处露出一道底色
            var stop = isLast ? list.contentSize.height : (rows.last { $0.maxY <= start + part }?.maxY ?? start + part).rounded(.down)
            if stop <= start { stop = start + part }
            if parts.isEmpty, let button = glassButton(in: list) {
                if picture == nil { flatten(button) } else { button.alpha = 0 }
                list.layoutIfNeeded()
            }
            let range = (parts.isEmpty ? -look.header : start)...stop
            parts.append((range, UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: width, height: 1)).pdfData { paint(list, range, look, rows, parts.isEmpty ? picture : nil, in: $0) }))
            if isLast { break }
            start = stop
            guard await rest(page) else { return nil }
        }

        // 几段拼成一页，每页不超过上限
        var pages: [[(range: ClosedRange<CGFloat>, data: Data)]] = []
        for part in parts {
            if let first = pages.last?.first, part.range.upperBound - first.range.lowerBound <= longestPage { pages[pages.count - 1].append(part) } else { pages.append([part]) }
        }
        let data = await Task.detached(priority: .userInitiated) { [pages] in join(pages, width: width) }.value
        let (index, rect) = place(visible, in: pages.map { $0[0].range.lowerBound...$0[$0.count - 1].range.upperBound }, width: width)
        return data.map { ($0, index, rect) }
    }

    /// 让界面先忙别的。页面已经离开，或内容换了，就不必再画
    private static func rest(_ page: LongPage) async -> Bool {
        try? await Task.sleep(for: .milliseconds(5))
        return !Task.isCancelled && page.view.window != nil
    }

    private nonisolated static func join(_ pages: [[(range: ClosedRange<CGFloat>, data: Data)]], width: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { return nil }
        for parts in pages {
            let bottom = parts[parts.count - 1].range.upperBound
            var box = CGRect(x: 0, y: 0, width: width, height: bottom - parts[0].range.lowerBound)
            context.beginPage(mediaBox: &box)
            for part in parts {
                guard let provider = CGDataProvider(data: part.data as CFData), let page = CGPDFDocument(provider)?.page(at: 1) else { return nil }
                context.saveGState()
                context.translateBy(x: 0, y: bottom - part.range.upperBound)
                context.drawPDFPage(page)
                context.restoreGState()
            }
            context.endPage()
        }
        context.closePDF()
        return data as Data
    }
}
