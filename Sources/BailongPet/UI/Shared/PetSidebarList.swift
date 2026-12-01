import SwiftUI

/// NavigationSplitView supplies the sidebar material. Each row draws its selection using the app palette.
struct PetSidebarList<Item, ID: Hashable, Row: View>: View {
    let items: [Item]
    let id: KeyPath<Item, ID>
    let title: KeyPath<Item, String>
    let selection: ID?
    let select: (ID) -> Void
    @ViewBuilder let row: (Item) -> Row
    @Environment(\.petAccentColor) private var accent
    @Environment(\.controlActiveState) private var activeState
    @FocusState private var focused: Bool
    @ViewState private var clickedRow = false
    @ViewState private var typedPrefix = ""
    @ViewState private var lastKeyTime = Date.distantPast

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items, id: id) { item in
                        let key = item[keyPath: id]
                        let selected = selection == key
                        let emphasized = selected && activeState != .inactive
                        let ink = emphasized ? Color(nsColor: AppAccent.textOnFill) : Color.primary
                        Button {
                            clickedRow = true
                            select(key)
                            focused = true
                        } label: {
                            row(item)
                                .labelStyle(PetSidebarLabelStyle(iconColor: emphasized ? ink : accent))
                                .foregroundStyle(ink, ink.opacity(0.78))
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).focusable(false)
                        .background(emphasized ? accent : selected ? Color(nsColor: .unemphasizedSelectedContentBackgroundColor) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .overlay {
                            if focused && !clickedRow && emphasized {
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(ink.opacity(0.8), lineWidth: 1)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(key)
                    }
                }.padding(.horizontal, 10).padding(.vertical, 4)
            }
            .focusable(!items.isEmpty).focused($focused).focusEffectDisabled()
            .onChange(of: focused) { _, hasFocus in
                if !hasFocus { clickedRow = false }
            }
            .onKeyPress(.downArrow) { move(by: 1) }
            .onKeyPress(.upArrow) { move(by: -1) }
            .onKeyPress(characters: .alphanumerics) { key in
                guard key.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
                let now = Date()
                typedPrefix = (now.timeIntervalSince(lastKeyTime) < 1 ? typedPrefix : "") + key.characters
                lastKeyTime = now
                let match = items.first { item in
                    item[keyPath: title].range(of: typedPrefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
                }
                guard let item = match else { return .ignored }
                clickedRow = false
                if selection != item[keyPath: id] { select(item[keyPath: id]) }
                return .handled
            }
            .onChange(of: selection, initial: true) { _, key in
                if let key { proxy.scrollTo(key) }
            }
        }
    }

    private func move(by step: Int) -> KeyPress.Result {
        guard !items.isEmpty else { return .ignored }
        clickedRow = false
        let current = items.firstIndex { $0[keyPath: id] == selection }
        let next = current.map { min(items.count - 1, max(0, $0 + step)) } ?? (step > 0 ? 0 : items.count - 1)
        if current != next { select(items[next][keyPath: id]) }
        return .handled
    }
}

struct PetSidebarLabelStyle: LabelStyle {
    let iconColor: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            configuration.icon.foregroundStyle(iconColor).frame(width: 18)
            configuration.title
        }
    }
}
