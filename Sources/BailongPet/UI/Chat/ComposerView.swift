import SwiftUI

final class ComposerDisplay: ObservableObject {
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
    @Published var width: CGFloat = 540
}

struct ComposerView: View {
    @ObservedObject var display: ComposerDisplay
    let editor: MessageInputBox
    let model: ModelSelector
    let inherited: ChatReadOnlyModelField
    let conversationPicker: ConversationPicker
    let workspace: WorkspaceStatusView
    let closeControl: BubbleCloseButton
    let newMenu: ActionButton
    let chooseMode: (ConversationKind) -> Void
    let restore: () -> Void
    let retry: () -> Void
    let history: () -> Void
    let codex: () -> Void
    let stop: () -> Void
    let check: () -> Void
    let send: () -> Void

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
            HStack(spacing:12) {
                AccentSegments(text("composerControls.text"), options: ConversationKind.allCases.map { ($0, $0.title) },
                               selection: Binding(get: { state.kind }, set: chooseMode),
                               font: .systemFont(ofSize: display.fontSize)).fixedSize()
                Spacer(minLength: 0)
                HStack(spacing:6) {
                    Text(text("chatWindow.column")).font(.system(size:12)).foregroundStyle(.secondary).fixedSize()
                    let preferredWidth = min(240, max(100, conversationPicker.intrinsicContentSize.width))
                    NativeControl(view:conversationPicker).frame(minWidth:100, idealWidth:preferredWidth, maxWidth:preferredWidth)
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
                        Button(text("composer.restoreButton"),action:restore).buttonStyle(.borderedProminent)
                    }
                }
            } else { NativeControl(view:editor).frame(height:display.inputHeight) }

            let note = state.showsSteeringHint ? "" : state.note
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
            if state.showsSteeringHint {
                Text(ChatInputState.steeringHint).fontWeight(.semibold).multilineTextAlignment(.trailing)
                    .frame(maxWidth:.infinity,alignment:.trailing).textSelection(.enabled)
            }
            HStack(spacing:8) {
                Button(text("composer.historyLink"),action:history)
                Button(action:codex) {
                    HStack(spacing:4) {
                        if let icon = AppIcons.openAI { Image(nsImage:icon).resizable().scaledToFit().frame(width:display.fontSize,height:display.fontSize) }
                        Text(ChatInputState.jumpToCodexTitle)
                    }
                }.disabled(state.conversation?.threadID == nil)
                if state.kind != .project { NativeControl(view:newMenu).fixedSize() }
                if state.ownsRunningTask || state.desktopPreparing {
                    Button(text(state.desktopPreparing ? "chatWindow.refresh.heading" : state.stopping ? "chatWindow.refresh.heading.2" : "chatWindow.button.2"),action:stop)
                        .disabled(state.stopping)
                }
                if state.unconfirmed { Button(text("chatWindow.button.3"),action:check) }
                Spacer(minLength:0)
                if display.failure == nil {
                    ChatSendButton(enabled:display.canSend, shortcut:display.shortcut,
                                   font:.systemFont(ofSize:display.fontSize), send:send).fixedSize()
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.font(.system(size:display.fontSize)).padding(16)
        .frame(width:display.width,alignment:.leading).fixedSize(horizontal:false,vertical:true).modifier(PetAccentTint())
    }
    private var closeButton: some View { NativeControl(view:closeControl).frame(width:24,height:24) }
    @ViewBuilder private var modelRow: some View {
        if state.kind != .project || state.conversation != nil {
            HStack(spacing:8) {
                Text(text("composer.modelRow")).font(.system(size:12)).foregroundStyle(.secondary)
                if state.kind == .project { NativeControl(view:inherited).frame(width:display.modelWidth) }
                else { NativeControl(view:model).frame(width:display.modelWidth) }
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
        scroll.documentView = SelectableRichText(frame: .zero)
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
