import SwiftUI

final class ComposerDisplay: ObservableObject {
    static let preferredWidth: CGFloat = 540
    @Published var state = ChatInputState()
    @Published var heading = PetPreferences.shared.fixedText(L10n.text(.dialogue,"dialogue.askWhatToHelp"))
    @Published var failure: AppFailure?
    @Published var canSend = false
    @Published var shortcut = ""
    @Published var inputHeight: CGFloat = 140
    @Published var modelWidth: CGFloat = 180
    @Published var closeOnRight = false
    @Published var fontSize: CGFloat = 13
    @Published var preview = ""
    @Published var previewHelp = ""
    @Published var inlineStatus = false
    @Published var width: CGFloat = preferredWidth
}

// Keep the same controls mounted when a narrow window needs another row.
struct ChatControlRows: Layout {
    let spacing: CGFloat
    var trailingLast = true

    private struct Row {
        let indices: Range<Int>
        let height: CGFloat
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let idealWidth = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, sizes.count - 1))
        let proposedWidth = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth
        let width = max(proposedWidth, sizes.map(\.width).max() ?? 0)
        let rows = rows(for: sizes, fitting: width)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var y = bounds.minY
        for row in rows(for: sizes, fitting: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = sizes[index]
                if trailingLast && index == sizes.count - 1 { x = max(x, bounds.maxX - size.width) }
                subviews[index].place(at: CGPoint(x: x, y: y + row.height / 2), anchor: .leading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func rows(for sizes: [CGSize], fitting width: CGFloat) -> [Row] {
        var rows = [Row]()
        var start = 0, usedWidth = CGFloat.zero, height = CGFloat.zero
        for (index, size) in sizes.enumerated() {
            if index > start && usedWidth + spacing + size.width > width {
                rows.append(Row(indices: start..<index, height: height))
                start = index
                usedWidth = 0
                height = 0
            }
            usedWidth += (index == start ? 0 : spacing) + size.width
            height = max(height, size.height)
        }
        if start < sizes.count { rows.append(Row(indices: start..<sizes.count, height: height)) }
        return rows
    }
}

struct ComposerView: View {
    @ObservedObject var display: ComposerDisplay
    let editor: MessageInputBox
    let model: ModelSelector
    let inherited: ChatReadOnlyModelField
    let conversationPicker: ConversationPicker
    let workspace: WorkspaceStatusView
    let close: () -> Void, newDefault: () -> Void, newHere: () -> Void, newElsewhere: () -> Void
    let chooseMode: (ConversationKind) -> Void
    let restore: () -> Void
    let retry: () -> Void
    let history: () -> Void
    let codex: () -> Void
    let stop: () -> Void
    let check: () -> Void
    let send: (String?) -> Void

    private var state: ChatInputState { display.state }
    private func text(_ key:String) -> String { L10n.text(.conversation,key) }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:8) {
                if !display.closeOnRight { closeButton }
                Text(display.heading).lineLimit(2)
                Spacer()
                if display.closeOnRight { closeButton }
            }
            ChatControlRows(spacing: 12) {
                AccentSegments(text("composerControls.text"), options: ConversationKind.allCases.map { ($0, $0.title) },
                               selection: Binding(get: { state.kind }, set: chooseMode),
                               font: .systemFont(ofSize: display.fontSize)).fixedSize()
                HStack(spacing:6) {
                    Text(text("chatWindow.column")).font(.system(size:12)).foregroundStyle(.secondary).fixedSize()
                    let title = state.conversation?.title ?? text("composer.refresh.heading")
                    Button(action:conversationPicker.open) {
                        HStack(spacing:4) { Text(title).lineLimit(1).truncationMode(.middle); Image(systemName:"chevron.down") }
                    }.frame(maxWidth:240,alignment:.leading).help(title)
                        .background(FlexibleNativeControl(view:conversationPicker.anchor).allowsHitTesting(false))
                        .accessibilityLabel(text("conversationPicker.text")).accessibilityValue(title)
                }
            }
            FlexibleNativeControl(view:workspace).fixedSize(horizontal:false,vertical:true)
            if !display.preview.isEmpty { Text(display.preview).font(.caption).lineLimit(1).foregroundStyle(.secondary).help(display.previewHelp) }
            if let failure = display.failure {
                VStack(alignment:.leading,spacing:8) {
                    Text(failure.title).fontWeight(.semibold)
                    Text(failure.message).fixedSize(horizontal:false,vertical:true)
                    if failure.openDesktop { Button(text("composer.open"),action:CodexConnection.openDesktop) }
                    HStack {
                        Button(text("composer.showFailure.button"),action:failure.showDetails)
                        Button(text("composer.restoreButton"),action:restore).buttonStyle(.borderedProminent).petAccentTint()
                    }
                }
            } else { NativeControl(view:editor).frame(height:display.inputHeight) }

            let note = state.note
            HStack(spacing:12) {
                modelRow
                Spacer(minLength:0)
                if display.inlineStatus {
                    Text(note).font(.system(size:11)).foregroundStyle(.secondary).fixedSize().textSelection(.enabled)
                }
            }
            if !note.isEmpty && !display.inlineStatus {
                ComposerStatusText(message:note).fixedSize(horizontal:false,vertical:true)
            }
            ChatControlRows(spacing: 8, trailingLast: display.failure == nil) {
                Button(text("composer.historyLink"),action:history)
                Button(action:codex) {
                    HStack(spacing:4) {
                        if let icon = AppIcons.openAI { Image(nsImage:icon).resizable().scaledToFit().frame(width:display.fontSize,height:display.fontSize) }
                        Text(ChatInputState.jumpToCodexTitle)
                    }
                }.disabled(state.conversation?.threadID == nil)
                if state.kind != .project {
                    Menu(text("chatWindow.toolbar.label.2")) {
                        Button(text("composer.defaultItem"), action:newDefault)
                        Button(text("composer.same"), action:newHere)
                        Button(text(state.conversation?.threadID == nil && state.conversation?.turns.isEmpty == true ? "composer.refresh.heading.2" : "composer.refresh.heading.3"), action:newElsewhere)
                            .disabled(!state.canEdit)
                    }.fixedSize().disabled(state.runningTitle != nil || state.readOnly)
                }
                if state.ownsRunningTask || state.desktopPreparing {
                    Button(text(state.desktopPreparing ? "chatWindow.refresh.heading" : state.stopping ? "chatWindow.refresh.heading.2" : "chatWindow.button.2"),action:stop)
                        .disabled(state.stopping)
                }
                if state.unconfirmed { Button(text("chatWindow.button.3"),action:check) }
                if display.failure == nil {
                    let nextTurnAfter = state.nextTurnAfter
                    ChatSendButton(title:ChatInputState.sendTitle(nextTurnAfter:nextTurnAfter),enabled:display.canSend,
                                   shortcut:display.shortcut,font:.systemFont(ofSize:display.fontSize),
                                   send:{send(nextTurnAfter)}).fixedSize()
                }
            }
        }.buttonStyle(PetRegularButtonStyle())
        .font(.system(size:display.fontSize)).padding(16)
        .frame(width:display.width,alignment:.leading).fixedSize(horizontal:false,vertical:true).modifier(PetTheme())
    }
    private var closeButton: some View { PetCloseButton(action:close).frame(width:24,height:24) }
    @ViewBuilder private var modelRow: some View {
        if state.kind != .project || state.conversation != nil {
            HStack(spacing:8) {
                Text(text("composer.modelRow")).font(.system(size:12)).foregroundStyle(.secondary)
                if state.kind == .project { ModelSummaryControl(model:inherited).frame(width:display.modelWidth) }
                else { ModelSummaryControl(model:model,open:model.openChoices).frame(width:display.modelWidth) }
                if state.showsModelRetry {
                    Button(text("chatController.reportHistoryReadFailure.actionTitle"),action:retry).disabled(state.sending)
                }
            }
        }
    }
}

// 以相同的 TextKit 行宽测量和显示，短状态自然增高，超过 96pt 可纵向滚动。
struct ComposerStatusText: NSViewRepresentable {
    let message: String

    func makeNSView(context: Context) -> GutterScrollView {
        let scroll = GutterScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let text = SelectableRichText(frame: .zero)
        text.selectionBackground = AppAppearance.bubbleTextBackground
        scroll.documentView = text
        return scroll
    }
    func updateNSView(_ scroll: GutterScrollView, context: Context) {
        guard let text = scroll.documentView as? SelectableRichText, text.string != message else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .right
        text.attributedStringValue = NSAttributedString(string: message, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph
        ])
        scroll.contentView.scroll(to: .zero)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: GutterScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite,
              let text = scroll.documentView as? SelectableRichText else { return nil }
        let bodyWidth = GutterScrollView.documentWidth(for: width)
        let height = max(16, text.height(for: bodyWidth))
        text.setFrameSize(NSSize(width:bodyWidth, height:height))
        return CGSize(width:width, height:min(96, height))
    }
}
