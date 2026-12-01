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
            HStack {
                Picker(text("composerControls.text"),selection:Binding(get:{ state.kind },set:chooseMode)) {
                    ForEach(ConversationKind.allCases,id:\.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer(minLength:4)
                Text(text("chatWindow.column")).font(.caption).foregroundStyle(.secondary)
                NativeControl(view:conversationPicker).frame(minWidth:100,maxWidth:240)
            }
            NativeControl(view:workspace).fixedSize(horizontal:false,vertical:true)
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
            if !note.isEmpty && state.conversation != nil && !note.contains(where: { $0.isNewline }) {
                ViewThatFits(in:.horizontal) {
                    HStack { modelRow; Spacer(); Text(note).lineLimit(1).fixedSize().font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    VStack(alignment:.leading,spacing:6) { modelRow; status(note) }
                }
            } else {
                modelRow
                if !note.isEmpty { status(note) }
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
                    Button(action:send) { Label(text("chatViewLayout.configureSendButton.text"),systemImage:"arrow.up") }
                        .disabled(!display.canSend).buttonStyle(.borderedProminent).help(display.shortcut)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.font(.system(size:display.fontSize)).padding(16)
        .frame(width:display.width,alignment:.leading).fixedSize(horizontal:false,vertical:true).modifier(PetAccentTint())
    }
    private var closeButton: some View { NativeControl(view:closeControl).frame(width:24,height:24) }
    @ViewBuilder private var modelRow: some View {
        if state.kind != .project || state.conversation != nil {
            HStack(spacing:8) {
                Text(text("composer.modelRow")).font(.caption).foregroundStyle(.secondary)
                if state.kind == .project { NativeControl(view:inherited).frame(width:display.modelWidth) }
                else { NativeControl(view:model).frame(width:display.modelWidth) }
                if state.showsModelRetry {
                    Button(text("chatController.reportHistoryReadFailure.actionTitle"),action:retry).disabled(state.sending)
                }
            }
        }
    }
    private func status(_ message:String) -> some View {
        ViewThatFits(in:.vertical) {
            Text(message).fixedSize(horizontal:false,vertical:true)
            ScrollView { Text(message).frame(maxWidth:.infinity,alignment:.trailing) }.frame(height:96)
        }.frame(maxHeight:96,alignment:.topTrailing).fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.trailing)
            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
    }
}
