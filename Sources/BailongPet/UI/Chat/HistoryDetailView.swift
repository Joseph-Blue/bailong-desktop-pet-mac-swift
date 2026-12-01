import SwiftUI

final class HistoryDetailState: ObservableObject {
    struct Actions: Equatable {
        var external = false
        var canRetry = false
        var retryEnabled = false
        var stopTitle: String?
        var stopEnabled = false
        var check = false
        var steering = false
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
    let send: () -> Void

    var body: some View {
        VStack(spacing:0) {
            VStack(alignment:.leading,spacing:6) {
                HStack {
                    Text(state.title).fontWeight(.semibold).lineLimit(1).help(state.titleHelp)
                    Spacer(minLength:8)
                    if !state.actions.steering {
                        Text(state.status).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(state.statusHelp)
                    }
                    if let current = state.match {
                        Text(current.text).font(.caption).foregroundStyle(.secondary)
                        arrow("chevron.up","chatWindow.text.2",enabled:current.canNavigate) { match(-1) }
                        arrow("chevron.down","chatWindow.text.3",enabled:current.canNavigate) { match(1) }
                    }
                }
                NativeControl(view:workspace).fixedSize(horizontal:false,vertical:true)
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
                if state.actions.steering {
                    Text(ChatInputState.steeringHint).fontWeight(.semibold).textSelection(.enabled).multilineTextAlignment(.trailing)
                }
                HStack(spacing:12) {
                    if state.actions.external { NativeControl(view:inherited).frame(width:state.modelWidth) }
                    else { NativeControl(view:model).frame(width:state.modelWidth) }
                    if state.actions.canRetry {
                        Button(L10n.text(.conversation,"chatController.reportHistoryReadFailure.actionTitle"),action:retry)
                            .disabled(!state.actions.retryEnabled)
                    }
                    Spacer(minLength:4)
                    if let title = state.actions.stopTitle { Button(title,action:stop).disabled(!state.actions.stopEnabled) }
                    if state.actions.check { Button(L10n.text(.conversation,"chatWindow.button.3"),action:check) }
                    Button(action:send) {
                        Label(L10n.text(.conversation,"chatViewLayout.configureSendButton.text"),systemImage:"arrow.up")
                    }.buttonStyle(.borderedProminent).disabled(!state.canSend).help(state.shortcut)
                }
            }.padding(.horizontal,20).padding(.vertical,16)
        }.modifier(PetAccentTint())
    }
    private func arrow(_ symbol:String,_ key:String,enabled:Bool,action:@escaping () -> Void) -> some View {
        Button(action:action) { Label(L10n.text(.conversation,key),systemImage:symbol) }
            .labelStyle(.iconOnly).controlSize(.small).disabled(!enabled).help(L10n.text(.conversation,key))
    }
}
