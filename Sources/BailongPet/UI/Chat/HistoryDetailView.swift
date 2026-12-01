import SwiftUI

final class HistoryDetailState: ObservableObject {
    struct Actions: Equatable {
        var external = false
        var canRetry = false
        var retryEnabled = false
        var stopTitle: String?
        var stopEnabled = false
        var check = false
        var nextTurnAfter: String?
    }
    struct Page: Equatable {
        let text: String
        let hasPrevious: Bool
        let hasNext: Bool
    }
    struct Match: Equatable {
        let text: String
        let canNavigate: Bool
    }
    @Published var title = ""
    @Published var titleHelp = ""
    @Published var status = PetPreferences.shared.fixedText(L10n.text(.dialogue,"dialogue.historyKeepsake"))
    @Published var statusHelp = ""
    @Published var actions = Actions()
    @Published var canSend = false
    @Published var shortcut = ""
    @Published var inputHeight: CGFloat = 76
    @Published var modelWidth: CGFloat = 160
    @Published var page: Page?
    @Published var match: Match?
    @Published var scrolled = false
}

struct HistoryDetailView: View {
    @ObservedObject var state: HistoryDetailState
    let transcript: NSScrollView
    let editor: MessageInputBox
    let workspace: WorkspaceStatusView
    let model: ModelSelector
    let inherited: ChatReadOnlyModelField
    let match: (Int) -> Void
    let page: (Int) -> Void
    let retry: () -> Void
    let stop: () -> Void
    let check: () -> Void
    let send: (String?) -> Void

    var body: some View {
        VStack(spacing:0) {
            VStack(alignment:.leading,spacing:6) {
                HStack(alignment: .center, spacing: 8) {
                    Text(state.title).fontWeight(.semibold).lineLimit(2).help(state.titleHelp)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(state.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        .multilineTextAlignment(.trailing).help(state.statusHelp)
                    if let current = state.match {
                        Text(current.text).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                        arrow("chevron.up","chatWindow.text.2",enabled:current.canNavigate) { match(-1) }
                        arrow("chevron.down","chatWindow.text.3",enabled:current.canNavigate) { match(1) }
                    }
                }
                FlexibleNativeControl(view:workspace).fixedSize(horizontal:false,vertical:true)
                if let current = state.page {
                    HStack(spacing:4) {
                        Text(current.text).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer()
                        arrow("chevron.left","chatWindow.text.4",enabled:current.hasPrevious) { page(-1) }
                        arrow("chevron.right","chatWindow.text.5",enabled:current.hasNext) { page(1) }
                    }
                }
            }.padding(.horizontal,24).padding(.top,12).padding(.bottom,8)
            Divider().opacity(state.scrolled ? 1 : 0)
            NativeControl(view:transcript).frame(maxWidth:.infinity,minHeight:180,maxHeight:.infinity)
            Divider()
            VStack(alignment:.trailing,spacing:8) {
                NativeControl(view:editor).frame(height:state.inputHeight)
                ChatControlRows(spacing: 12) {
                    if state.actions.external { ModelSummaryControl(model:inherited).frame(width:state.modelWidth) }
                    else { ModelSummaryControl(model:model,open:model.openChoices).frame(width:state.modelWidth) }
                    if state.actions.canRetry {
                        Button(L10n.text(.conversation,"chatController.reportHistoryReadFailure.actionTitle"),action:retry)
                            .disabled(!state.actions.retryEnabled)
                    }
                    if let title = state.actions.stopTitle { Button(title,action:stop).disabled(!state.actions.stopEnabled) }
                    if state.actions.check { Button(L10n.text(.conversation,"chatWindow.button.3"),action:check) }
                    let nextTurnAfter = state.actions.nextTurnAfter
                    ChatSendButton(title:ChatInputState.sendTitle(nextTurnAfter:nextTurnAfter),enabled:state.canSend,
                                   shortcut:state.shortcut,font:model.font,
                                   send:{send(nextTurnAfter)}).fixedSize()
                }
            }.buttonStyle(PetRegularButtonStyle()).padding(.horizontal,20).padding(.vertical,16)
        }
    }
    private func arrow(_ symbol:String,_ key:String,enabled:Bool,action:@escaping () -> Void) -> some View {
        Button(action:action) { Label(L10n.text(.conversation,key),systemImage:symbol) }
            .labelStyle(.iconOnly).controlSize(.small).disabled(!enabled).help(L10n.text(.conversation,key))
    }
}
