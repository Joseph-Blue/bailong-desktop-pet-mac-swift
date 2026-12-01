import SwiftUI

/// The scroll document keeps its identity while the token disclosure or a price period changes.
final class QuotaBubbleBody: NSView {
    override var isFlipped: Bool { true }
    let requiredContentWidth: CGFloat
    private let overview: QuotaOverview
    private let preferences: PetPreferences
    private let scale: CGFloat, fontScale: CGFloat, resetTab: CGFloat
    private let cachedAt: Date?, failed: Bool, retry: (() -> Void)?
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private var width: CGFloat = 0
    private var priceChange: Timer?
    private var observer: NSObjectProtocol?
    private weak var usageDetail: SelectableRichText?
    var onLayoutChange: ((CGFloat, NSRect?) -> Void)?

    init(_ overview: QuotaOverview, scale: CGFloat, preferences: PetPreferences, cachedAt: Date?, failed: Bool, retry: (() -> Void)?) {
        self.overview = overview
        self.scale = scale
        self.preferences = preferences
        self.cachedAt = cachedAt
        self.failed = failed
        self.retry = retry
        fontScale = scale * preferences.number("messageFontSize") / 13
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5 * fontScale, weight: .medium)
        let dates = overview.rows.compactMap(\.resetsAt)
        func widest(_ text: (Date) -> String) -> CGFloat {
            ceil(dates.map { (text($0) as NSString).size(withAttributes: [.font:font]).width }.max() ?? 0)
        }
        resetTab = widest(QuotaPresentation.resetDateText) + 16 * fontScale
        requiredContentWidth = dates.isEmpty ? 0 : resetTab + widest { QuotaPresentation.countdown(until: $0, now: Date()) } + 8
        super.init(frame: .zero)
        addSubview(host)
        observer = NotificationCenter.default.addObserver(forName: PetPreferences.didChange, object: preferences, queue: .main) { [weak self] note in
            guard let self, let keys = note.userInfo?["keys"] as? [String],
                  keys.contains(PetPreferences.tokenDetailsKey) || keys.contains(TokenCountFormat.key) else { return }
            refresh(reveal: keys.contains(PetPreferences.tokenDetailsKey) && preferences.bool(PetPreferences.tokenDetailsKey) && note.userInfo?["sender"] as AnyObject? === self)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func arrange(width: CGFloat, now: Date = Date()) -> CGFloat {
        self.width = width
        let page = QuotaPage(overview: overview, cachedAt: cachedAt, failed: failed, retry: retry, now: now,
                             scale: scale, fontScale: fontScale, width: width, resetTab: resetTab,
                             expanded: preferences.bool(PetPreferences.tokenDetailsKey), format: preferences.tokenCountFormat,
                             toggle: { [weak self] in
                                 guard let self else { return }
                                 preferences.set(!preferences.bool(PetPreferences.tokenDetailsKey), for: PetPreferences.tokenDetailsKey, from: self)
                             }, detailMounted: { [weak self] in self?.usageDetail = $0 })
        host.rootView = AnyView(page.frame(width: width, alignment: .leading).fixedSize(horizontal: false, vertical: true).modifier(PetTheme()))
        let height = ceil(host.fittingSize.height)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        priceChange?.invalidate()
        if overview.showsDeepSeekPricing, let date = DeepSeekPricing.nextDisplayChange(at: now) {
            let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in self?.refresh() }
            priceChange = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        return height
    }
    private func refresh(reveal: Bool = false) {
        guard width > 0 else { return }
        let height = arrange(width: width)
        host.layoutSubtreeIfNeeded()
        let tail = reveal ? usageDetail.map { field in
            let rect = convert(field.bounds, from: field)
            return NSRect(x: 0, y: max(0, rect.maxY - 20 * scale), width: 1, height: 20 * scale)
        } : nil
        onLayoutChange?(height, tail)
    }
    func refreshLoadingAppearance() { if overview.rows.contains(where: \.loading) { refresh() } }
    func stop() {
        priceChange?.invalidate()
        priceChange = nil
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        onLayoutChange = nil
        host.rootView = AnyView(EmptyView())
    }
    deinit { priceChange?.invalidate(); if let observer { NotificationCenter.default.removeObserver(observer) } }
}

struct SelectableTextBlock: NSViewRepresentable {
    let value: NSAttributedString
    var selectionBackground: NSColor = .windowBackgroundColor
    var mounted: (SelectableRichText) -> Void = { _ in }
    func makeNSView(context: Context) -> SelectableRichText {
        let view = SelectableRichText(frame: .zero)
        view.selectionBackground = selectionBackground
        view.textContainer?.lineFragmentPadding = 0
        mounted(view)
        return view
    }
    func updateNSView(_ view: SelectableRichText, context: Context) {
        if !view.attributedStringValue.isEqual(to: value) { view.attributedStringValue = value }
        mounted(view)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SelectableRichText, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: nsView.height(for: width))
    }
}

private struct QuotaPage: View {
    @Environment(\.petAccentColor) private var accent
    let overview: QuotaOverview, cachedAt: Date?, failed: Bool, retry: (() -> Void)?, now: Date
    let scale: CGFloat, fontScale: CGFloat, width: CGFloat, resetTab: CGFloat
    let expanded: Bool, format: TokenCountFormat, toggle: () -> Void, detailMounted: (SelectableRichText) -> Void

    var body: some View {
        let rows = overview.displayRows(at: now)
        let headingFont = NSFont.systemFont(ofSize: 13 * fontScale, weight: .semibold)
        let iconSize = 18 * fontScale
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6 * scale) {
                if let provider = overview.apiProvider, let icon = AppIcons.apiProvider(provider.catalogID) {
                    Image(nsImage: icon).resizable().scaledToFit().frame(width: iconSize, height: iconSize)
                        .alignSymbol(to: headingFont).accessibilityHidden(true)
                }
                Text(overview.subscriptionHeading).font(Font(headingFont)).fixedSize(horizontal: false, vertical: true)
            }
            if let cachedAt { Text(L10n.text(.usage,"quotaBubbleBody.arrange.text") + cachedAt.formatted(date: .omitted, time: .standard)) }
            Color.clear.frame(height: 10 * scale)
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                if index > 0 && row.startsSection { Divider().padding(.bottom, 10 * scale) }
                Group {
                    if let usage = row.usage { usageRow(usage) }
                    else { quotaRow(row) }
                }.padding(.bottom, (overview.showsDeepSeekPricing && index+1 < rows.count && !rows[index+1].startsSection ? 4 : 12) * scale)
            }
            if let notice = overview.notice { Text(notice).padding(.bottom, 4 * scale) }
            actions
        }.font(.system(size: 11 * fontScale)).frame(maxWidth: .infinity, alignment: .leading)
    }
    @ViewBuilder private func amount(_ row: QuotaRow) -> some View {
        Group {
            if row.loading {
                TimelineView(.animation(minimumInterval: 0.1, paused: !ProgressTextEffects.enabled)) { context in
                    let frames = InlineStatusLayout.brailleFrames
                    let phase = ProgressTextEffects.enabled ? Int(context.date.timeIntervalSinceReferenceDate * 10) % frames.count : 0
                    (Text(frames[phase]).foregroundColor(Color(nsColor: AppAccent.foregroundColor)) + Text(L10n.text(.usage,"quotaBubbleBody.renderLoading.text")))
                }.accessibilityLabel(L10n.text(.usage,"quotaBubbleBody.addQuotaRow.text"))
            } else if let target = row.countdownTarget {
                TimelineView(.periodic(from: now, by: 1)) { Text(DeepSeekPricing.countdown(until: target, now: $0.date)) }
            } else { Text(row.value) }
        }.font(.system(size: 13 * fontScale, weight: .semibold)).monospacedDigit()
            .foregroundStyle(Color(nsColor: row.tone == .positive ? StatusTextColor.green : row.tone == .negative || (row.remaining ?? 100) <= 5 ? StatusTextColor.red : (row.remaining ?? 100) <= 10 ? StatusTextColor.orange : .labelColor))
    }
    private func quotaRow(_ row: QuotaRow) -> some View {
        let heading = VStack(alignment: .leading, spacing: 1) {
            Text(row.title).font(.system(size: (row.subtitle == nil ? 13 : 12) * fontScale, weight: .medium))
            if let subtitle = row.subtitle { Text(subtitle) }
        }
        return VStack(alignment: .leading, spacing: 4 * scale) {
            if overview.showsDeepSeekPricing {
                HStack(alignment: .firstTextBaseline, spacing: 12 * scale) {
                    heading.frame(width: max(1,width-12*scale)*0.42, alignment: .leading)
                    amount(row).frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack { heading; Spacer(minLength: 8 * scale); amount(row).fixedSize() }
                    if row.wrapsValue { VStack(alignment: .leading) { heading; amount(row) } }
                }
            }
            if let percent = row.remaining {
                let color: Color = percent <= 5 ? Color(nsColor: .systemRed)
                    : percent <= 10 ? Color(nsColor: .systemOrange) : accent
                ProgressView(value: percent, total: 100)
                    .progressViewStyle(QuotaProgressStyle(color: color, height: 9 * scale))
                    .accessibilityLabel(row.title)
            }
            if let reset = row.resetsAt {
                SelectableTextBlock(value: resetText(reset), selectionBackground: AppAppearance.bubbleTextBackground)
            }
            if let detail = row.detail { Text(detail) }
            if let note = row.footnote { Text(note) }
            if row.retry, let retry { Button(L10n.text(.usage,"quotaBubbleBody.addQuotaRow.button"), action: retry).buttonStyle(.link).petAccentTint() }
        }
    }
    private func resetText(_ reset: Date) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: resetTab)]
        return NSAttributedString(string: QuotaPresentation.resetDateText(reset) + "\t" + QuotaPresentation.countdown(until: reset, now: now),
            attributes: [.font:NSFont.monospacedDigitSystemFont(ofSize: 12.5 * fontScale, weight: .medium), .foregroundColor:NSColor.labelColor, .paragraphStyle:paragraph])
    }
    private func usageRow(_ usage: TokenUsage) -> some View {
        let heading = VStack(alignment: .leading) {
            Text(overview.usageHeading).font(.system(size: 12 * fontScale, weight: .medium))
            Text(L10n.text(.usage,"tokenUsageView.source"))
        }
        let disclosure = Button(action: toggle) {
            HStack { Text(TokenUsage.amount(usage.total, format: format)).monospacedDigit(); Image(systemName: expanded ? "chevron.down" : "chevron.right") }
        }.buttonStyle(.plain).accessibilityLabel(overview.usageHeading + L10n.text(.usage,"tokenUsageView.text"))
        return VStack(alignment: .leading, spacing: 8 * scale) {
            ViewThatFits(in: .horizontal) {
                HStack { heading; Spacer(); disclosure }
                VStack(alignment: .leading) { heading; disclosure }
            }
            if expanded {
                SelectableTextBlock(value: TokenUsageDetailText.render(usage, format: format, font: .monospacedDigitSystemFont(ofSize: 12 * fontScale, weight: .regular), color: .labelColor, scale: scale).text,
                                    selectionBackground: AppAppearance.bubbleTextBackground, mounted: detailMounted)
            }
        }
    }
    private var actions: some View {
        HStack {
            if let provider = overview.apiProvider {
                if let address = provider.pageURL, let url = URL(string: address) {
                    Link(destination: url) { Label(L10n.text(.usage,"quotaBubbleBody.addActions.button"), systemImage: "arrow.up.right.square") }.petAccentTint()
                }
            } else {
                Menu(overview.management.title) {
                    ForEach(overview.management.destinations, id: \.1) { title, address in
                        Button(title) { if let url = URL(string: address) { NSWorkspace.shared.open(url) } }
                    }
                    if overview.management == .personal || overview.management == .organization {
                        Divider()
                        Link(L10n.text(.usage,"subscriptionManagement.add.text"), destination: URL(string:"https://chatgpt.com/profile")!)
                    }
                }.fixedSize()
            }
            Spacer(minLength: 6)
            if let retry {
                Button(action: retry) { Label(L10n.text(.usage,failed ? "quotaBubbleBody.addQuotaRow.button" : "quotaBubbleBody.addActions.button.2"), systemImage: "arrow.clockwise") }
                    .buttonStyle(.borderedProminent).petAccentTint()
            }
        }.padding(.vertical, 4 * scale)
    }
}

private struct QuotaProgressStyle: ProgressViewStyle {
    let color: Color
    let height: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        let fraction = CGFloat(configuration.fractionCompleted ?? 0)
        Capsule()
            .fill(.quaternary)
            .overlay {
                GeometryReader { geometry in
                    Capsule()
                        .fill(color)
                        .frame(width: geometry.size.width * fraction)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(height: height)
    }
}
