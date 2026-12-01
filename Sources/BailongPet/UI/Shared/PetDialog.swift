import SwiftUI

/// AppKit attaches the sheet to its owning panel and manages the modal event loop.
final class PetDialog: ObservableObject {
    enum Entry {
        case none, text, secure, options([String])
        var acceptsInput: Bool { if case .none = self { return false }; return true }
    }
    let title: String, message: String, buttons: [String]
    let primary: Int?, cancel: Int?, destructive: Int?
    let symbol: String?, detail: String?, entry: Entry
    let copyDetail: Bool
    @Published var value: String
    private(set) lazy var window: NSPanel = {
        let panel = DialogPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        panel.preventReturn = destructive != nil
        panel.title = title
        panel.isReleasedWhenClosed = false
        panel.cancelDialog = { [weak self] in
            guard let self, let index = cancel ?? (buttons.count == 1 ? 0 : nil) else { return }
            choose(index)
        }
        return panel
    }()
    init(_ title: String, message: String = "", buttons: [String], primary: Int? = 0, cancel: Int? = nil,
         destructive: Int? = nil, symbol: String? = nil, detail: String? = nil,
         copyDetail: Bool = false, entry: Entry = .none, value: String = "") {
        self.title = title; self.message = message; self.buttons = buttons
        self.primary = primary; self.cancel = cancel; self.destructive = destructive
        self.symbol = symbol; self.detail = detail; self.copyDetail = copyDetail
        self.entry = entry; self.value = value
    }
    private func prepare() {
        let host = NSHostingController(rootView: PetDialogContent(dialog: self).modifier(PetTheme()))
        window.contentViewController = host
        window.setContentSize(host.view.fittingSize)
    }
    func present(on parent: NSWindow, completion: @escaping (NSApplication.ModalResponse) -> Void = { _ in }) {
        prepare()
        parent.beginSheet(window) { [self] response in
            window.orderOut(nil)
            window.contentViewController = nil
            completion(response)
        }
    }
    @discardableResult func runModal() -> NSApplication.ModalResponse {
        prepare()
        window.center()
        let response = NSApp.runModal(for: window)
        window.orderOut(nil)
        window.contentViewController = nil
        return response
    }
    func choose(_ index: Int) {
        let response = NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index)
        if let parent = window.sheetParent { parent.endSheet(window, returnCode: response) }
        else if NSApp.modalWindow === window { NSApp.stopModal(withCode: response) }
    }
}

private final class DialogPanel: NSPanel {
    var preventReturn = false
    var cancelDialog: () -> Void = {}
    override func cancelOperation(_ sender: Any?) { cancelDialog() }
    override func sendEvent(_ event: NSEvent) {
        if preventReturn, event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76 { return }
        super.sendEvent(event)
    }
}

private struct PetDialogContent: View {
    @ObservedObject var dialog: PetDialog
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let symbol = dialog.symbol {
                Image(systemName: symbol).font(.title).foregroundStyle(Color(nsColor: AppAccent.foregroundColor))
                    .accessibilityHidden(true)
            }
            Text(dialog.title).font(.headline).accessibilityAddTraits(.isHeader)
            if !dialog.message.isEmpty {
                Text(dialog.message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let detail = dialog.detail {
                ScrollView {
                    Text(verbatim: detail).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading).padding(8)
                }.frame(height: 190).background(.background, in: RoundedRectangle(cornerRadius: 6))
            }
            switch dialog.entry {
            case .none: EmptyView()
            case .secure: SecureField(dialog.title, text: $dialog.value).labelsHidden().petFormTextField().focused($inputFocused)
            case .text: TextField(dialog.title, text: $dialog.value).labelsHidden().petFormTextField().focused($inputFocused)
            case .options(let options):
                HStack {
                    TextField(dialog.title, text: $dialog.value).labelsHidden().petFormTextField().focused($inputFocused)
                    Menu { ForEach(options.indices, id: \.self) { i in
                        Button(options[i]) { dialog.value = options[i] }
                    } } label: { Image(systemName: "chevron.down") }
                    .accessibilityLabel(dialog.title).fixedSize()
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack { actions }
                VStack(alignment: .trailing) { actions }
            }.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20).frame(width: dialog.detail == nil ? 430 : 540)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { inputFocused = dialog.entry.acceptsInput }
    }

    @ViewBuilder private var actions: some View {
        let last = dialog.destructive ?? dialog.primary
        let order = dialog.buttons.indices.filter { $0 != last } + [last].compactMap { $0 }
        ForEach(order, id: \.self) { index in
            if dialog.copyDetail && index == dialog.primary {
                ReportCopyButton(title: dialog.buttons[index], value: { dialog.detail ?? "" }, didCopy: { _ in })
                    .buttonStyle(.borderedProminent).petAccentTint().keyboardShortcut(.defaultAction)
            } else if index == dialog.primary, dialog.destructive == nil {
                Button(dialog.buttons[index]) { dialog.choose(index) }.buttonStyle(.borderedProminent).petAccentTint()
                    .keyboardShortcut(.defaultAction)
            } else if index == dialog.destructive {
                Button(dialog.buttons[index], role: .destructive) { dialog.choose(index) }
            } else if index == dialog.cancel {
                Button(dialog.buttons[index]) { dialog.choose(index) }.keyboardShortcut(.cancelAction)
            } else {
                Button(dialog.buttons[index]) { dialog.choose(index) }
            }
        }
    }
}
