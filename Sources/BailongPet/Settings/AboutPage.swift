import SwiftUI

final class AboutPageController: ObservableObject {
    enum Tab: String, CaseIterable {
        case about, credits, thirdPartyNotices
        var title:String {L10n.text(.about,"aboutPage."+rawValue)}
    }

    @Published var tab: Tab = .about
    func selectTab(_ tab: Tab) { self.tab = tab }

    // 每个分页首次打开时读取，切换外观与其他设置不会重新解析正文。
    private lazy var about = aboutText()
    private lazy var credits = creditsText()
    private lazy var notices = thirdPartyNoticesText()
    func content(for tab: Tab) -> NSAttributedString {
        switch tab {
        case .about: return about
        case .credits: return credits
        case .thirdPartyNotices: return notices
        }
    }
    private static let repositoryURL = URL(string:"https://github.com/Joseph-Blue/bailong-desktop-pet-mac-swift")!
    private static let thirdPartyNoticesURL = (Bundle.main.bundleURL.pathExtension == "app" ? Paths.resources : Paths.project)
        .appendingPathComponent("THIRD-PARTY-NOTICES.md")
    fileprivate static var architecture: String {
        #if arch(arm64)
        return "Apple Silicon（arm64）"
        #elseif arch(x86_64)
        return "Intel（x86_64）"
        #else
        return L10n.text(.about,"aboutPage.tab.text")
        #endif
    }

    private func thirdPartyNoticesText() -> NSAttributedString {
        do {
            let source = try String(contentsOf:Self.thirdPartyNoticesURL,encoding:.utf8)
            return MarkdownText.render(source,font:.systemFont(ofSize:13))
        } catch {
            let text = NSMutableAttributedString()
            paragraph(L10n.format(.about,"aboutPage.thirdPartyNoticesText.paragraph",String(describing:error.localizedDescription)),to:text)
            return text
        }
    }

    private func aboutText() -> NSAttributedString {
        let text = NSMutableAttributedString(string:"")
        paragraph(L10n.text(.about,"aboutPage.aboutText.paragraph"),to:text)
        paragraph(L10n.text(.about,"aboutPage.aboutText.paragraph.2"),to:text)
        paragraph(L10n.text(.about,"aboutPage.aboutText.paragraph.3"),to:text)
        link(L10n.text(.about,"aboutPage.aboutText.text"),url:Self.repositoryURL.absoluteString,to:text)
        paragraph(L10n.text(.about,"aboutPage.aboutText.paragraph.4"),to:text)
        link(L10n.text(.about,"aboutPage.aboutText.text.2"),url:UpdateChecker.releases.absoluteString,to:text)
        link(L10n.text(.about,"aboutPage.aboutText.text.3"),url:"https://github.com/jingh12312-rgb/bailong-desktop-pet",to:text)
        return text
    }

    private func creditsText() -> NSAttributedString {
        let text = NSMutableAttributedString(string:"")
        paragraph(L10n.text(.about,"aboutPage.creditsText.paragraph"),to:text,color:.secondaryLabelColor)

        heading(L10n.text(.about,"aboutPage.creditsText.heading"),to:text)
        paragraph(L10n.text(.about,"aboutPage.creditsText.paragraph.2"),to:text)
        link(L10n.text(.about,"aboutPage.creditsText.text"),url:"https://github.com/jingh12312-rgb/bailong-desktop-pet",to:text)

        heading(L10n.text(.about,"aboutPage.creditsText.heading.2"),to:text)
        paragraph(L10n.text(.about,"aboutPage.creditsText.paragraph.3"),to:text)
        link("bailong-desktop-pet-english · GitHub",url:"https://github.com/ruyeli/bailong-desktop-pet-english",to:text)

        heading(L10n.text(.about,"aboutPage.creditsText.heading.3"),to:text)
        paragraph(L10n.text(.about,"aboutPage.creditsText.paragraph.4"),to:text)
        link("bailong-desktop-pet-optimization · GitHub",url:"https://github.com/moon135246/bailong-desktop-pet-optimization",to:text)

        heading(L10n.text(.about,"aboutPage.creditsText.heading.4"),to:text)
        paragraph(L10n.text(.about,"aboutPage.creditsText.paragraph.5"),to:text)

        heading(L10n.text(.about,"aboutPage.creditsText.heading.5"),to:text)
        paragraph(L10n.text(.about,"aboutPage.creditsText.paragraph.6"),to:text)
        link(L10n.text(.about,"aboutPage.creditsText.text.2"),url:"https://developer.apple.com/videos/play/wwdc2019/506/",to:text)

        heading(L10n.text(.about,"aboutPage.creditsText.heading.6"),to:text)
        paragraph(L10n.text(.about,"aboutPage.creditsText.paragraph.7"),to:text)
        link(L10n.text(.about,"aboutPage.creditsText.text.3"),url:"https://www.sqlite.org/copyright.html",to:text)

        heading(L10n.text(.about,"aboutPage.creditsText.heading.7"),to:text)
        paragraph(L10n.text(.about,"aboutPage.creditsText.paragraph.8"),to:text)
        link("macos-golden-gate-design · GitHub",url:"https://github.com/gambadio/macos-golden-gate-design",to:text)

        paragraph(L10n.text(.about,"aboutPage.creditsText.paragraph.9"),to:text,links:[
            ("bash-git-prompt","https://github.com/magicmonty/bash-git-prompt"),
            ("Powerlevel10k","https://github.com/romkatv/powerlevel10k"),
        ])

        heading(L10n.text(.about,"aboutPage.creditsText.heading.8"),to:text)
        paragraph(L10n.text(.about,"aboutPage.creditsText.paragraph.10"),to:text)

        heading(L10n.text(.about,"aboutPage.creditsText.heading.9"),to:text)
        link("SF Symbols · Apple",url:"https://developer.apple.com/sf-symbols/",to:text)
        link(L10n.text(.about,"aboutPage.creditsText.text.6"),url:"https://lucide.dev/icons/git-branch",to:text)
        link("GitHub、GitLab · Lucide Brands（ISC）",url:"https://github.com/azirali/lucide-brands",to:text)
        link("Gitee · Remix Icon（Remix Icon License v1.0）",url:"https://github.com/Remix-Design/RemixIcon/blob/master/icons/Logos/gitee-line.svg",to:text)
        link("Gitea、Hugging Face · Icon Monks（MIT）",url:"https://github.com/designmonks-llc/icon-monks",to:text)
        link(L10n.text(.about,"aboutPage.labels.text"),url:"https://github.com/simple-icons/simple-icons/blob/develop/icons/forgejo.svg",to:text)
        link(L10n.text(.about,"aboutPage.creditsText.text.8"),url:"https://openai.com/brand/",to:text)

        heading(L10n.text(.about,"aboutPage.creditsText.heading.10"),to:text)
        paragraph(L10n.text(.about,"aboutPage.creditsText.paragraph.11"),to:text)
        return text
    }

    private func paragraph(_ value: String,to text: NSMutableAttributedString,
                           color: NSColor = .labelColor,font: NSFont = .systemFont(ofSize:13),
                           links:[(title:String,url:String)] = []) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.paragraphSpacing = 12
        let start = text.length
        text.append(NSAttributedString(string:value+"\n",attributes:[.font:font,.foregroundColor:color,.paragraphStyle:style]))
        for (title,url) in links {
            let range = NSRange(value.range(of:title)!,in:value)
            text.addAttributes(LinkAppearance.attributes(for:URL(string:url)!),range:NSRange(location:start+range.location,length:range.length))
        }
    }
    private func heading(_ value: String,to text: NSMutableAttributedString) {
        paragraph(value,to:text,font:.systemFont(ofSize:15,weight:.semibold))
    }
    private func link(_ title: String,url: String,to text: NSMutableAttributedString) {
        paragraph(title,to:text,links:[(title,url)])
    }
}

struct AboutSettingsView: View {
    @ObservedObject var page: AboutPageController
    @ObservedObject private var preferences = PetPreferences.shared

    var body: some View {
        let build = L10n.text(.about, Paths.isReleaseBuild ? "aboutPage.buildType" : "aboutPage.buildType.2")
        let commit = Paths.isReleaseBuild ? nil : Paths.localBuildCommit
        VStack(spacing: 8) {
            if let image = AppIcons.application {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 80, height: 80)
                    .accessibilityLabel(preferences.appName + L10n.text(.about,"aboutPage.updateIdentity.text"))
            }
            Text(preferences.appName).font(.title.bold()).multilineTextAlignment(.center)
            Text(L10n.format(.about, "aboutPage.version", Paths.version, AboutPageController.architecture))
            HStack(spacing: 4) {
                Text(Paths.localBuildSource.map { build + " · " + $0 } ?? build)
                if let commit {
                    ReportCopyButton(title: L10n.text(.about,"aboutPage.copy"), value: { commit }, didCopy: { _ in })
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help(L10n.text(.about,"aboutPage.buildContent.text"))
                }
            }.font(.caption).foregroundStyle(.secondary)
            AboutTabBar(selection: $page.tab).fixedSize()
            AboutReadingView(content: page.content(for: page.tab), selectable: page.tab == .thirdPartyNotices)
                .id(page.tab)
        }.padding(20)
    }
}

private struct AboutTabBar: View {
    @Binding var selection: AboutPageController.Tab
    @Environment(\.petAccentColor) private var accent
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private let tabs = AboutPageController.Tab.allCases

    private var picker: some View {
        AccentSegments(L10n.text(.settings,"sections.about"), options: tabs.map { ($0, $0.title) }, selection: $selection)
    }

    var body: some View {
        #if BAILONG_SDK_GLASS
        if #available(macOS 26, *), !reduceTransparency {
            HStack(spacing: 0) {
                ForEach(tabs, id: \.self) { tab in
                    let selected = tab == selection
                    Button { selection = tab } label: {
                        Text(tab.title).lineLimit(1).padding(.horizontal, 12).padding(.vertical, 5)
                            .foregroundStyle(selected ? Color(nsColor: AppAccent.textOnFill) : .primary)
                            .background(selected ? accent : .clear, in: Capsule())
                            .contentShape(Capsule())
                    }.buttonStyle(.plain)
                }
            }.padding(3).glassEffect(.regular, in: Capsule())
                .accessibilityRepresentation { picker }
                .onMoveCommand { direction in
                    guard let index = tabs.firstIndex(of: selection) else { return }
                    if direction == .left, index > 0 { selection = tabs[index-1] }
                    if direction == .right, index+1 < tabs.count { selection = tabs[index+1] }
                }
        } else { picker }
        #else
        picker
        #endif
    }
}

private struct AboutReadingView: NSViewRepresentable {
    let content: NSAttributedString
    let selectable: Bool
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = GutterScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let text = LinkTextView(frame: .zero)
        text.isEditable = false
        text.isSelectable = selectable
        if !selectable {
            text.addGestureRecognizer(NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.openLink(_:))))
        }
        text.drawsBackground = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 12, height: 12)
        text.textStorage?.setAttributedString(content)
        scroll.documentView = text
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) {
        (view.documentView as? NSTextView)?.linkTextAttributes = LinkAppearance.attributes
    }
    final class Coordinator: NSObject {
        @objc func openLink(_ gesture: NSClickGestureRecognizer) {
            guard let text = gesture.view as? NSTextView,
                  let url = LinkAppearance.link(at: gesture.location(in: text), in: text)?.value as? URL else { return }
            if !NSWorkspace.shared.open(url) { showError(L10n.text(.about,"aboutPage.openTextLink.error"),PetFailure(message:url.absoluteString)) }
        }
    }
}
