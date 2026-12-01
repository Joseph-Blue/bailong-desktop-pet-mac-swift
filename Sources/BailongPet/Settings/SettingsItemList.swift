import SwiftUI

private struct SettingsItemKey: Hashable {
    let group: String
    let id: String
    init(_ item: SettingsListItem) { group = item.group; id = item.id }
    init(group: String, id: String) { self.group = group; self.id = id }
}

private final class ItemListSelection: ObservableObject {
    @Published var selected: SettingsItemKey?
    @Published var leading: SettingsItemKey?
    @Published var focusID: UUID?
    func edit(_ key: SettingsItemKey) {
        selected = key
        leading = key
        focusID = UUID()
    }
}

final class SettingsItemList: NSView {
    struct Position {
        fileprivate let selection: SettingsItemKey?, leading: SettingsItemKey?
    }
    let section: SettingsSection
    private let selection = ItemListSelection()
    var position: Position { Position(selection:selection.selected,leading:selection.leading) }
    init(items:[SettingsListItem],section:SettingsSection,window:NSWindow,preferences:PetPreferences,
         back:@escaping () -> Void,play:@escaping (SettingsListItem) -> Void) {
        self.section = section
        super.init(frame:.zero)
        let page = ItemListView(items:items, section:section, preferences:preferences, selection:selection,
                                window:window, back:back, play:play)
        let host = NSHostingView(rootView:page)
        host.frame = bounds
        host.autoresizingMask = [.width,.height]
        addSubview(host)
    }
    required init?(coder:NSCoder) { fatalError() }
    func restore(_ position:Position?) {
        selection.selected = position?.selection
        selection.leading = position?.leading
    }
    func reveal(group: String,id: String) { selection.edit(SettingsItemKey(group:group,id:id)) }
}

private struct ItemListView: View {
    let items: [SettingsListItem]
    let section: SettingsSection
    @ObservedObject var preferences: PetPreferences
    @ObservedObject var selection: ItemListSelection
    let window: NSWindow
    let back: () -> Void
    let play: (SettingsListItem) -> Void

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Button(action:back) { Label(section.title,systemImage:"chevron.backward") }
            if section == .activity {
                HStack {
                    Text(settingsText("settingsItemList.title")); Spacer()
                    Text(settingsText("settingsItemList.text")).frame(width:56)
                    Text(settingsText("activity.speed")).frame(width:98)
                    Text(settingsText("settingsForm.slider")).frame(width:88)
                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal,8)
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    ForEach(Array(items.enumerated()),id:\.offset) { index,item in
                        if index == 0 || item.group != items[index-1].group {
                            HStack {
                                Text(item.group).font(.headline); Spacer()
                                if let group = item.lineResetGroup {
                                    Button(settingsText("identity.restore.button")) {
                                        if window.makeFirstResponder(nil) { group.restore(in:preferences) }
                                    }.controlSize(.small)
                                }
                            }.padding(.vertical,10)
                        }
                        let key = SettingsItemKey(item)
                        itemRow(item, key:key, index:index)
                            .padding(.horizontal,8).padding(.vertical,5)
                            .frame(minHeight:section == .activity ? 36 : 49)
                            .background(selection.selected == key ? Color(nsColor: AppAccent.color).opacity(0.14) :
                                section == .activity && !index.isMultiple(of:2) ? Color.secondary.opacity(0.05) : Color.clear)
                            .id(key)
                        Divider()
                    }
                }.scrollTargetLayout()
            }.scrollPosition(id:$selection.leading,anchor:.top)
            .accessibilityLabel(settingsText(section == .activity ? "settingsItemList.text.5" : "settingsItemList.text.4"))
        }.padding(20).frame(maxWidth:720).frame(maxWidth:.infinity).modifier(PetAccentTint())
    }

    @ViewBuilder private func itemRow(_ item: SettingsListItem,key: SettingsItemKey,index: Int) -> some View {
        if case .animation(let clip,let weighted) = item.kind {
            HStack {
                Text(item.title).lineLimit(1); Spacer()
                previewButton(item).frame(width:56)
                Picker(item.title + settingsText("activity.speed"), selection:Binding(get:{ preferences.clipSpeed(clip.id) },set:{ preferences.setSpeed($0,for:clip.id) })) {
                    ForEach(PetPreferences.clipSpeedOptions,id:\.self) { Text($0.formatted() + "×").tag($0) }
                }.settingsPopUp(maxWidth: 98).frame(width: 98, alignment: .trailing)
                if weighted {
                    Picker(item.title + settingsText("settingsForm.slider"), selection:Binding(get:{ preferences.baseWeight(clip.id) },set:{ preferences.setWeight($0,for:clip.id) })) {
                        ForEach(Array(PetPreferences.clipWeightRange(clip.id)),id:\.self) { Text(String($0)).tag($0) }
                    }.settingsPopUp(maxWidth: 88).frame(width: 88, alignment: .trailing)
                } else { Color.clear.frame(width:88,height:1) }
            }
        } else if selection.selected == key {
            item.templateEntry(preferences:preferences, preview: item.preview == nil ? nil : { commitAndPlay(item) },
                               focusID:selection.focusID, adjacent:{ step in
                let next = index + step
                guard items.indices.contains(next),window.makeFirstResponder(nil) else {return false}
                selection.edit(SettingsItemKey(items[next])); return true
            })
        } else {
            HStack {
                Button {
                    if window.makeFirstResponder(nil) { selection.edit(key) }
                } label: {
                    VStack(alignment:.leading,spacing:3) {
                        Text(item.title).fontWeight(.medium)
                        Text(highlight(item.summary(preferences))).font(.caption).lineLimit(1)
                    }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help(item.summary(preferences))
                if item.preview != nil { previewButton(item) }
            }
        }
    }
    private func highlight(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        SettingsTemplateTokens.ranges(in:text) { match,color in
            guard let r = Range(match,in:text),let a = AttributedString.Index(r.lowerBound,within:result),let b = AttributedString.Index(r.upperBound,within:result) else {return}
            result[a..<b].foregroundColor = Color(nsColor:color)
            result[a..<b].backgroundColor = Color(nsColor:color).opacity(0.13)
        }
        return result
    }
    private func commitAndPlay(_ item: SettingsListItem) { if window.makeFirstResponder(nil) { play(item) } }
    private func previewButton(_ item: SettingsListItem) -> some View {
        Button { commitAndPlay(item) } label: {
            Label(settingsText("settingsForm.animationPreviewButton.button") + item.title,systemImage:"play.fill")
        }.labelStyle(.iconOnly).controlSize(.small)
    }
}
