import SwiftUI

// 字段编辑器继续处理组字、撤销与变量整体删除。SwiftUI 负责行布局与保存值的展示。
struct TemplateEntryView: View {
    let title: String
    @Binding var value: String
    var placeholder = ""
    var fallback: String?
    var limit = 120
    var allowsTokens = true
    var identity: SettingsTemplateTokens.Item?
    var preview: (() -> Void)?
    var previewEnabled = true
    var focusID: UUID?
    var adjacent: ((Int) -> Bool)?
    @ViewState private var clearID: UUID?
    @ViewState private var editingValue: String?
    @ViewState private var editing = false
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.petAccentColor) private var accent
    @Environment(\.petAccentForeground) private var accentInk

    private var displayed: String {
        if let editingValue { return editingValue }
        return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback ?? value : value
    }
    var body: some View {
        if limit >= 120 {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title)
                    Spacer()
                    if let preview {
                        Button(action: preview) { Label(settingsText("settingsForm.animationPreviewButton.button"), systemImage: "play.fill") }
                            .controlSize(.small).disabled(!previewEnabled)
                    }
                }
                controls
            }
        } else {
            LabeledContent {
                controls.frame(maxWidth: 335)
            } label: {
                HStack {
                    if let icon = identity?.image() {
                        Image(nsImage: icon).renderingMode(.template).resizable().scaledToFit()
                            .foregroundStyle(.secondary).frame(width: 17,height: 17)
                    }
                    Text(title)
                    if let identity {
                        let color = identity.setting == "ownerName" ? accentInk : Color(nsColor: identity.color)
                        Text(identity.token).font(.caption).foregroundStyle(color)
                            .padding(.horizontal,4).padding(.vertical,2)
                            .background(color.opacity(0.13),in:RoundedRectangle(cornerRadius:4))
                    }
                }
            }
        }
    }
    private var controls: some View {
        let length = allowsTokens ? TemplateSyntax.count(displayed) : displayed.count
        return HStack(spacing: 6) {
            TemplateField(title: title, value: $value, editingValue: $editingValue, editing: $editing, placeholder: placeholder, fallback: fallback,
                          limit: limit, allowsTokens: allowsTokens, clearID: clearID, focusID: focusID, adjacent: adjacent)
                .frame(maxWidth: .infinity).frame(height: limit >= 120 ? 52 : 24)
                .overlay {
                    if editing && activeState != .inactive {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(accent, lineWidth: 2)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            Button { clearID = UUID() } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless).foregroundStyle(.secondary).disabled(displayed.isEmpty)
                .accessibilityLabel(settingsText("settingsForm.clear") + title)
            Text("\(length)/\(limit)").font(.caption.monospacedDigit())
                .foregroundStyle(length >= limit ? Color(nsColor: StatusTextColor.red) : .secondary).frame(width: 48,alignment:.trailing)
        }
    }
}

private struct TemplateField: NSViewRepresentable {
    @Environment(\.petAccentColor) private var accent
    let title: String
    @Binding var value: String
    @Binding var editingValue: String?
    @Binding var editing: Bool
    let placeholder: String
    let fallback: String?
    let limit: Int
    let allowsTokens: Bool
    let clearID: UUID?
    let focusID: UUID?
    let adjacent: ((Int) -> Bool)?

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SettingsTemplateField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? nsView.intrinsicContentSize.width, height: limit >= 120 ? 52 : 24)
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> SettingsTemplateField {
        let field = SettingsTemplateField()
        field.focusRingType = .none
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.delegate = context.coordinator
        field.usesSingleLineMode = limit < 120
        field.maximumNumberOfLines = limit < 120 ? 1 : 0
        field.cell?.wraps = limit >= 120
        field.cell?.isScrollable = limit < 120
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }
    func updateNSView(_ field: SettingsTemplateField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        field.allowsTokens = allowsTokens
        if coordinator.accent != accent {
            coordinator.accent = accent
            field.refreshHighlight()
        }
        field.placeholderString = placeholder
        field.setAccessibilityLabel(title)
        if field.currentEditor() == nil {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback ?? value : value
            if text != field.stringValue { field.stringValue = text; field.refreshHighlight() }
        }
        let clearing = coordinator.clearID != clearID && clearID != nil
        if clearing || (focusID != nil && coordinator.focusID != focusID) {
            coordinator.clearID = clearID
            coordinator.focusID = focusID
            DispatchQueue.main.async { [weak field] in
                guard let field, let window = field.window, window.makeFirstResponder(field),
                      let editor = field.currentEditor() as? NSTextView else { return }
                if clearing {
                    let replacement = fallback ?? ""
                    editor.insertText(replacement, replacementRange: NSRange(location: 0,length: (editor.string as NSString).length))
                }
            }
        }
    }
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var accent: Color?
        var parent: TemplateField
        var clearID: UUID?, focusID: UUID?
        init(_ parent: TemplateField) { self.parent = parent }
        func controlTextDidBeginEditing(_ note: Notification) {
            guard let field = note.object as? SettingsTemplateField else { return }
            parent.editing = true
            parent.editingValue = field.stringValue
            field.refreshHighlight()
        }
        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? SettingsTemplateField,
                  let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
            let raw = editor.string
            let bounded = parent.allowsTokens ? TemplateSyntax.bounded(raw, limit: parent.limit) : String(raw.prefix(parent.limit))
            if raw != bounded {
                let selection = editor.selectedRange()
                editor.string = bounded
                editor.setSelectedRange(NSRange(location: min(selection.location,(bounded as NSString).length), length: 0))
            }
            parent.editingValue = bounded
            if parent.value != bounded { parent.value = bounded }
            field.refreshHighlight()
        }
        func controlTextDidEndEditing(_ note: Notification) {
            guard let field = note.object as? SettingsTemplateField else { return }
            if let fallback = parent.fallback, field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                field.stringValue = fallback
                if parent.value != fallback { parent.value = fallback }
            }
            parent.editing = false
            parent.editingValue = nil
            DispatchQueue.main.async { [weak field] in field?.refreshHighlight() }
        }
        func control(_ control: NSControl,textView: NSTextView,doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText(), let adjacent = parent.adjacent else { return false }
            switch selector {
            case #selector(NSResponder.insertTab(_:)): return adjacent(1)
            case #selector(NSResponder.insertBacktab(_:)): return adjacent(-1)
            default: return false
            }
        }
    }
}

extension SettingsListItem {
    func templateEntry(preferences: PetPreferences, preview: (() -> Void)?, focusID: UUID? = nil,
                       adjacent: ((Int) -> Bool)? = nil) -> TemplateEntryView {
        switch kind {
        case .template(let key, _):
            return TemplateEntryView(title: title, value: preferences.choiceBinding(key),
                                     fallback: key.hasSuffix("Template") ? PetPreferences.defaults[key] as? String : nil,
                                     limit: ConversationLines.limit(key), preview: preview, focusID: focusID, adjacent: adjacent)
        case .interaction(let clip):
            let binding = Binding(get: { (preferences.value("customLines") as? [String:String])?[clip.id] ?? "" },
                                  set: { preferences.setLine($0, for: clip.id) })
            return TemplateEntryView(title: title, value: binding, fallback: preferences.templateSource(clip.localizedLine ?? ""),
                                     preview: preview, focusID: focusID, adjacent: adjacent)
        case .animation: preconditionFailure("动作使用播放设置编辑器")
        }
    }
}
