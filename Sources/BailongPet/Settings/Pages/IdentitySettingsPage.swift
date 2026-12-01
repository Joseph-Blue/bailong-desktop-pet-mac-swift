import SwiftUI

enum IdentitySettingsPage {
    static let editWorkingLineTitle = L10n.text(.settings,"identity.editWorkingLineTitle")
    static func workingLineEditTarget(_ prefs:PetPreferences) -> (group:String,key:String) {
        prefs.bool("randomWorkingLines") ? (L10n.text(.settings,"identity.workingLineEditTarget.text"),ConversationLines.working[0].key) : (L10n.text(.settings,"identity.workingLineEditTarget.text.2"),"taskProgressTemplate")
    }
    static func items(catalog:Catalog?) -> [SettingsListItem] {
        func templates(_ group:String,_ entries:[ConversationLines.Entry]) -> [SettingsListItem] {
            entries.map {.init(group:group,title:$0.title,kind:.template($0.key,preview:nil),keywords:L10n.text(.settings,"identity.templates.keywords")+$0.text)}
        }
        var result = templates(L10n.text(.settings,"identity.workingLineEditTarget.text"),ConversationLines.working) + templates(L10n.text(.settings,"identity.workingLineEditTarget.text.2"),ConversationLines.task)
        for (title,key,keywords) in [
            (L10n.text(.settings,"identity.templates.text"),"taskProgressTemplate",L10n.text(.settings,"identity.templates.text.2")),(L10n.text(.settings,"identity.templates.text.3"),"taskUpdateTemplate",L10n.text(.settings,"identity.templates.text.4")),
            (L10n.text(.settings,"identity.templates.text.5"),"taskAnswerTemplate",L10n.text(.settings,"identity.templates.text.6")),(L10n.text(.settings,"identity.templates.text.7"),"taskApprovalTemplate",L10n.text(.settings,"identity.templates.text.6")),
            (L10n.text(.settings,"identity.templates.text.8"),"taskSuccessTemplate",""),(L10n.text(.settings,"identity.templates.text.9"),"taskFailureTemplate",""),(L10n.text(.settings,"identity.templates.text.10"),"taskInterruptedTemplate","")
        ] {
            result.append(.init(group:L10n.text(.settings,"identity.workingLineEditTarget.text.2"),title:title,kind:.template(key,preview:nil),keywords:L10n.text(.settings,"identity.templates.keywords")+keywords))
        }
        result += templates(L10n.text(.settings,"identity.restore.text.3"),ConversationLines.interface)
        result.append(.init(group:L10n.text(.settings,"identity.restore.text.4"),title:L10n.text(.settings,"identity.templates.title"),kind:.template("quotaLoadingTemplate",preview:catalog?.quotaAnimation),keywords:L10n.text(.settings,"identity.templates.keywords.2")))
        if let catalog {
            result += (catalog.variants+catalog.work).filter {$0.localizedLine != nil}.map {
                .init(group:L10n.text(.settings,"identity.restore.text.5"),title:$0.title,kind:.interaction($0),keywords:L10n.text(.settings,"identity.templates.keywords.3"))
            }
        }
        return result
    }
}


struct IdentitySettingsView: View {
    @ObservedObject var preferences: PetPreferences
    let catalog: Catalog?
    let window: NSWindow
    let items: [SettingsListItem]
    let play: (SettingsListItem) -> Void
    let onLinePreview: (Clip,String) -> Void

    var body: some View {
        Text(settingsText("identity.templatePreview.paragraph")).font(.callout).foregroundStyle(.secondary)
        Section {
            ForEach(SettingsTemplateTokens.items,id: \.setting) { token in
                let isOwner = token.setting == "ownerName", isPet = token.setting == "petName"
                let title = settingsText(isOwner ? "identity.names" : isPet ? "identity.names.3" : "identity.names.5")
                TemplateEntryView(title: title, value: preferences.choiceBinding(token.setting),
                    placeholder: settingsText(isOwner ? "identity.names.2" : isPet ? "identity.names.4" : "identity.names.6"),
                    fallback: isOwner ? settingsText("preferences.reset.text") : isPet ? settingsText("identity.names.4") : nil,
                    limit: 20, allowsTokens: !isPet && !isOwner, identity: token).id(title)
            }
        } header: { heading("identity.templatePreview.text","person.2") }
        Section {
            let clip = catalog?.variants.first { $0.id == "01" }
            let title = settingsText("identity.greetingPreview")
            TemplateEntryView(title: title,value: preferences.choiceBinding("greetingTemplate"),
                fallback: PetPreferences.defaults["greetingTemplate"] as? String, preview: {
                    if let clip, window.makeFirstResponder(nil) { onLinePreview(clip,preferences.statusLine("greetingTemplate")) }
                }, previewEnabled: clip != nil).id(title)
        } header: { heading("identity.templatePreview.text.2","hand.wave") }
        let groups = Dictionary(grouping: items, by: \.group)
        ForEach([("identity.workingLineEditTarget.text","briefcase"),("identity.workingLineEditTarget.text.2","checklist"),
                 ("identity.restore.text.3","bubble.left.and.bubble.right"),("identity.restore.text.4",AppIcons.quotaSymbol),
                 ("identity.restore.text.5","figure.play")],id: \.0) { key, symbol in
            let group = settingsText(key)
            if let rows = groups[group] {
                Section {
                    if key == "identity.workingLineEditTarget.text" {
                        let title = settingsText("identity.randomWorkingLines.title")
                        SettingsField(title: title, detail: settingsText("identity.randomWorkingLines.detail")) {
                            Toggle(title,isOn:preferences.toggleBinding("randomWorkingLines")).labelsHidden().toggleStyle(.switch)
                        }
                    }
                    ForEach(rows, id: \.id) { item in
                        item.templateEntry(preferences: preferences, preview: item.preview == nil ? nil : {
                            if window.makeFirstResponder(nil) { play(item) }
                        }).id(item.id)
                    }
                } header: {
                    HStack {
                        heading(key,symbol)
                        Spacer()
                        if let reset = rows.first?.lineResetGroup {
                            Button(settingsText("identity.restore.button")) {
                                if window.makeFirstResponder(nil) { reset.restore(in: preferences) }
                            }.controlSize(.small)
                            .accessibilityLabel(settingsText("identity.restore.text") + reset.title + settingsText("identity.restore.text.2"))
                        }
                    }
                }
            }
        }
    }
    private func heading(_ key: String,_ symbol: String) -> some View {
        let title = settingsText(key)
        return Label(title,systemImage:symbol).id(title)
    }
}
