import SwiftUI

final class MaterialPreview {
    let preferences: PetPreferences
    unowned let window: NSWindow
    let onPreviewDetails: () -> Void
    var tracking = false
    private var materialPreview: Bubble?
    private var previewDismissal: DispatchWorkItem?

    init(preferences: PetPreferences, window: NSWindow, onPreviewDetails: @escaping () -> Void) {
        self.preferences = preferences
        self.window = window
        self.onPreviewDetails = onPreviewDetails
    }
    func track(_ active: Bool) {
        tracking = active
        if active { previewDismissal?.cancel() } else { schedulePreviewDismissal() }
    }
    func showPreview() {
        previewDismissal?.cancel()
        if materialPreview == nil {
            let preview = Bubble()
            preview.preferences = preferences
            preview.onDetails = { [weak self] in self?.onPreviewDetails() }
            materialPreview = preview
        }
        guard let preview = materialPreview else {return}
        if !preview.visible {preview.show(title:preferences.petName,body:preferences.statusLine("greetingTemplate"),kind:"preview",scale:preferences.number("bubblePercent")/100,seconds:0,details:true)}
        guard let screen = window.screen ?? NSScreen.main else {return}
        let visible = screen.visibleFrame, size = preview.targetFrame.size
        let x = min(visible.maxX-size.width-12,max(visible.minX+12,window.frame.maxX+12))
        let y = min(visible.maxY-size.height-12,max(visible.minY+12,window.frame.maxY-size.height-72))
        preview.move(to:NSPoint(x:x,y:y),screenFrame:visible)
        if !tracking {schedulePreviewDismissal()}
    }
    private func schedulePreviewDismissal() {
        previewDismissal?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.materialPreview?.hide() }
        previewDismissal = work; DispatchQueue.main.asyncAfter(deadline:.now()+3,execute:work)
    }
    func dismissPreview() {previewDismissal?.cancel(); previewDismissal = nil; materialPreview?.hide()}
    deinit {previewDismissal?.cancel()}
}

struct AppearanceSettingsPage: View {
    @ObservedObject var preferences: PetPreferences
    let preview: MaterialPreview
    private func title(_ key: String) -> String { settingsText("appearance." + key) }

    static func searchTarget(_ entry: SettingsSearchEntry, preferences: PetPreferences) -> String {
        func title(_ key: String) -> String { settingsText("appearance."+key) }
        if entry.title == title("bubbleAspectRatio.title"), !preferences.bool("bubbleAspectEnabled") { return title("bubbleAspectEnabled.title") }
        if entry.title == title("render.text.2"), preferences.string("accentStyle") != "custom" { return title("appearanceMode.title.2") }
        if [title("glassFollowsSystem.title"),title("render.text.4")].contains(entry.title), !preferences.usesGlass { return title("bubbleMaterial.title") }
        if entry.title == title("render.text.4"), preferences.bool("glassFollowsSystem") { return title("glassFollowsSystem.title") }
        return entry.anchorTitle ?? entry.title
    }

    var body: some View {
        Section {
            slider("petPercent", range: 50...200, suffix: "%")
            slider("bubblePercent", range: 50...150, suffix: "%")
            let aspect = title("bubbleAspectEnabled.title")
            SettingsField(title: aspect) {
                AccentSwitchControl(aspect, isOn: preferences.toggleBinding("bubbleAspectEnabled"))
            }
            if preferences.bool("bubbleAspectEnabled") { slider("bubbleAspectRatio", range: 0.6...3, step: 0.1, suffix: ": 1") }
            slider("messageFontSize", range: 11...20, suffix: "pt")
        } header: { heading("render.text", "arrow.up.left.and.arrow.down.right") }
        Section {
            let mode = title("appearanceMode.title")
            SettingsField(title: mode) {
                AccentSegments(mode, options: AppAppearance.choices, selection: preferences.choiceBinding("appearanceMode")) { key in
                    NSImage(systemSymbolName: key == "system" ? "circle.lefthalf.filled" : key == "light" ? "sun.max" : "moon", accessibilityDescription: nil)
                }.fixedSize()
            }
            SettingsField(title: title("appearanceMode.title.2")) { palette }
            if preferences.string("accentStyle") == "custom" {
                let custom = title("render.text.2")
                SettingsField(title: custom) {
                    AccentColorWell(preferences: preferences, title: custom).frame(width: 70, height: 24)
                }
            }
        } header: { heading("render.text.3", "paintpalette") }
        Section {
            let material = title("bubbleMaterial.title")
            SettingsField(title: material, detail: PetPreferences.glassAvailabilityDescription) {
                AccentSegments(material, options: [("glass", title("bubbleMaterial.option.glass")), ("plain", title("bubbleMaterial.option.plain"))],
                               selection: Binding(get: { preferences.usesGlass ? "glass" : "plain" }, set: {
                                   preferences.set($0, for: "bubbleMaterial"); preview.showPreview()
                               })) { key in
                    key == "glass" ? glassImage(false) : NSImage(systemSymbolName:"rectangle.fill", accessibilityDescription:nil)
                }.fixedSize().disabled(!PetPreferences.glassAvailable)
            }
            if preferences.usesGlass {
                let follow = title("glassFollowsSystem.title")
                SettingsField(title: follow) {
                    AccentSwitchControl(follow, isOn: Binding(get: { preferences.bool("glassFollowsSystem") }, set: {
                        preferences.set($0, for: "glassFollowsSystem"); preview.showPreview()
                    }))
                }
                if !preferences.bool("glassFollowsSystem") {
                    let opacity = title("render.text.4")
                    SettingsField(title: opacity) {
                        HStack {
                            glassIcon(false)
                            AccentSlider(opacity, value: Binding(get: { preferences.number("glassOpacity") }, set: {
                                preferences.set($0, for: "glassOpacity"); preview.showPreview()
                            }), range: 0...1, ticks: 5, editingChanged: preview.track)
                            glassIcon(true)
                        }.frame(maxWidth: 244)
                    }
                }
            }
            SettingsField(title: BubbleCloseButtonPosition.title) {
                HStack {
                    HoverHelpIcon(label: BubbleCloseButtonPosition.title, message: BubbleCloseButtonPosition.help).frame(width: 15,height: 15)
                    SettingsChoice(title: BubbleCloseButtonPosition.title, options: BubbleCloseButtonPosition.options, selection: preferences.choiceBinding(BubbleCloseButtonPosition.key))
                }
            }
            SettingsField(title: title("render.text.5")) { Button(title("render.button"), action: preview.showPreview) }
        } header: { heading("render.text.6", "macwindow") }
    }
    private func heading(_ key: String, _ symbol: String) -> some View {
        Label(title(key), systemImage: symbol).id(title(key))
    }
    private func slider(_ key: String, range: ClosedRange<Double>, step: Double = 1, suffix: String) -> some View {
        let label = title(key + ".title")
        return SettingsField(title: label) {
            PreferenceSlider(title: label, value: preferences.numberBinding(key), range: range, step: step, suffix: suffix)
        }
    }
    private func glassImage(_ filled: Bool) -> NSImage? {
        let symbol = "capsule.on.rectangle.liquid.glass" + (filled ? ".fill" : "")
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(contentsOf: Paths.resources.appendingPathComponent("glass-symbols/" + symbol + ".pdf"))
    }
    @ViewBuilder private func glassIcon(_ filled: Bool) -> some View {
        if let icon = glassImage(filled) {
            Image(nsImage: icon).renderingMode(.template).resizable().scaledToFit().frame(width: 19, height: 19)
                .accessibilityLabel(title(filled ? "glassSymbol.text" : "glassSymbol.text.2"))
        }
    }
    private var palette: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 32, maximum: 38), spacing: 2)], alignment: .trailing, spacing: 4) {
            ForEach(AppAccent.choices, id: \.0) { key, name in
                let selected = preferences.string("accentStyle") == key
                Button {
                    preferences.set(key, for: "accentStyle")
                } label: {
                    VStack(spacing: 3) {
                        ZStack {
                            if key == "system" {
                                Circle().fill(AngularGradient(colors: [.red,.orange,.yellow,.green,.cyan,.blue,.purple,.red], center: .center))
                            } else { Circle().fill(Color(nsColor: AppAccent.color(for: key))) }
                            if key == "custom" { Image(systemName: "paintpalette").foregroundStyle(.white) }
                        }.frame(width: 23, height: 23)
                        .overlay { if selected { Circle().strokeBorder(Color(nsColor: AppAccent.color), lineWidth: 2).padding(-3) } }
                        Text(name).font(.system(size: 9)).opacity(selected ? 1 : 0)
                    }.padding(.vertical, 3)
                }.buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.frame(maxWidth: 405)
    }
}

private struct AccentColorWell: NSViewRepresentable {
    let preferences: PetPreferences, title: String
    func makeCoordinator() -> Coordinator { Coordinator(preferences) }
    func makeNSView(context: Context) -> CenteredColorWell {
        let well = CenteredColorWell()
        well.target = context.coordinator
        well.action = #selector(Coordinator.change(_:))
        well.setAccessibilityLabel(title)
        return well
    }
    func updateNSView(_ well: CenteredColorWell, context: Context) {
        let color = AppAccent.color(for: "custom")
        if well.color != color { well.color = color }
    }
    final class Coordinator: NSObject {
        let preferences: PetPreferences
        init(_ preferences: PetPreferences) { self.preferences = preferences }
        @objc func change(_ well: NSColorWell) {
            guard let rgb = well.color.usingColorSpace(.sRGB) else { return }
            preferences.set([rgb.redComponent,rgb.greenComponent,rgb.blueComponent], for: "accentRGB")
        }
    }
}
