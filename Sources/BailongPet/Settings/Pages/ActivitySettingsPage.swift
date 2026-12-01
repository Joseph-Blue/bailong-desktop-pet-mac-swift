import SwiftUI

struct ActivitySettingsPage: View {
    @ObservedObject var preferences: PetPreferences
    let catalog: Catalog?
    let onPreview: (Clip) -> Void

    static func searchTarget(_ entry: SettingsSearchEntry, preferences: PetPreferences) -> String {
        let requirements = [("sideExposurePercent","sideDockEnabled"),("notchExposurePercent","notchDockEnabled"),
                            ("windowDockModifier","windowDockEnabled"),("movementRange","autoMove")]
        for (child,parent) in requirements where !preferences.bool(parent) && entry.title == settingsText("activity."+child+".title") {
            return settingsText("activity."+parent+".title")
        }
        if ["dragTiltEnabled","dragTiltIntensity"].contains(where: { entry.title == settingsText("activity."+$0+".title") }) {
            if !preferences.bool("bubbleMotion") { return PetGestureSetting.group }
            if !preferences.bool("dragTiltEnabled") { return settingsText("activity.dragTiltEnabled.title") }
        }
        return entry.anchorTitle ?? entry.title
    }

    var body: some View {
        Section {
            ForEach(PetGestureSetting.all, id: \.key) { gesture in
                SettingsField(title: gesture.title, help: gesture.help) {
                    SettingsChoice(title: gesture.title, options: PetGestureSetting.actions, selection: preferences.choiceBinding(gesture.key), width: 240)
                }
            }
            if preferences.bool("bubbleMotion") {
                toggle("dragTiltEnabled", detail: true)
                if preferences.bool("dragTiltEnabled") {
                    slider("dragTiltIntensity", range: PetPreferences.dragTiltIntensityRange, step: 5, suffix: "%", detail: true)
                }
            }
        } header: { SettingsGroupHeading(PetGestureSetting.group, systemImage: "computermouse") }
        Section {
            toggle("sideDockEnabled")
            if preferences.bool("sideDockEnabled") { slider("sideExposurePercent", range: 40...85, step: 5, suffix: "%") }
            toggle("notchDockEnabled", detail: true)
            if preferences.bool("notchDockEnabled") { slider("notchExposurePercent", range: 40...85, step: 5, suffix: "%") }
            toggle("windowDockEnabled", detail: true)
            if preferences.bool("windowDockEnabled") {
                let title = settingsText("activity.windowDockModifier.title")
                SettingsField(title: title) { SettingsChoice(title: title, options: WindowDockModifier.options, selection: preferences.choiceBinding(WindowDockModifier.key)) }
            }
        } header: { heading("render.text", "rectangle.inset.filled") }
        Section {
            slider("leisureInterval", range: 5...180, suffix: settingsText("activity.leisureInterval.suffix"), detail: true)
            toggle("autoMove")
            if preferences.bool("autoMove") {
                let title = settingsText("activity.movementRange.title")
                SettingsField(title: title) {
                    SettingsChoice(title: title, options: ["still","nearby","screen"].map { ($0,settingsText("activity.movementRange.option." + $0)) }, selection: preferences.choiceBinding("movementRange"))
                }
            }
            toggle("avoidRepeat", detail: true)
            slider("playbackSpeed", range: 0.75...1.5, step: 0.05, suffix: "×", detail: true)
        } header: { heading("render.text.2","figure.walk.motion") }
        Section {
            toggle("taskOpening")
            toggle("taskCelebration")
        } header: { heading("render.text.3","checklist") }
        if let catalog {
            ForEach(Self.groups(catalog), id: \.0) { title, clips, weighted in
                Section {
                    ForEach(clips, id: \.id) { clip in
                        ClipPlaybackSettings(preferences: preferences, clip: clip, weighted: weighted, onPreview: onPreview).id(clip.id)
                    }
                } header: { SettingsGroupHeading(title, systemImage: "film") }
            }
        }
    }
    private func heading(_ key: String, _ symbol: String) -> some View {
        let title = settingsText("activity." + key)
        return SettingsGroupHeading(title, systemImage: symbol)
    }
    private func toggle(_ key: String, detail: Bool = false) -> some View {
        let title = settingsText("activity." + key + ".title")
        return SettingsField(title: title, detail: detail ? settingsText("activity." + key + ".detail") : nil) {
            AccentSwitchControl(title, isOn: preferences.toggleBinding(key))
        }
    }
    private func slider(_ key: String, range: ClosedRange<Double>, step: Double = 1, suffix: String, detail: Bool = false) -> some View {
        let title = settingsText("activity." + key + ".title")
        return SettingsField(title: title, detail: detail ? settingsText("activity." + key + ".detail") : nil) {
            PreferenceSlider(title: title, value: preferences.numberBinding(key), range: range, step: step, suffix: suffix)
        }
    }
    fileprivate static let speedOptions = PetPreferences.clipSpeedOptions.map {speed in (String(speed),speed == 1 ? L10n.text(.settings,"activity.render.text.4") : String(speed)+"×")}
    private static func groups(_ catalog:Catalog) -> [(String,[Clip],Bool)] {
        [
            (L10n.text(.settings,"activity.groups.text"),catalog.idles+catalog.extras,true),
            (L10n.text(.settings,"activity.groups.text.2"),catalog.variants,true),
            (L10n.text(.settings,"activity.groups.text.3"),catalog.work,true),
            (L10n.text(.settings,"activity.groups.text.4"),catalog.movementAnimationsForDisplay,true),
            (L10n.text(.settings,"activity.groups.text.5"),[catalog.dragAnimation,catalog.landingAnimation,catalog.quotaAnimation],false)
        ]
    }
    static func items(catalog:Catalog?) -> [SettingsListItem] {
        guard let catalog else {return []}
        return groups(catalog).flatMap { title,clips,weighted in
            clips.map {.init(group:title,title:$0.title,kind:.animation($0,weighted:weighted),keywords:L10n.text(.settings,"activity.items.keywords")+(weighted ? L10n.text(.settings,"activity.items.text") : ""))}
        }
    }
}

struct ClipPlaybackSettings: View {
    @ObservedObject var preferences: PetPreferences
    let clip: Clip
    let weighted: Bool
    let onPreview: (Clip) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(clip.title) {
                HStack(alignment: .center, spacing: 8) {
                    Text(settingsText("activity.caption")).foregroundStyle(.secondary).fixedSize()
                    SettingsChoice(title: clip.title + settingsText("activity.speed"), options: ActivitySettingsPage.speedOptions,
                                   selection: Binding(get: { String(preferences.clipSpeed(clip.id)) }, set: { value in
                                       if let speed = Double(value) { preferences.setSpeed(speed, for: clip.id) }
                                   }), width: 100)
                    Button { onPreview(clip) } label: { Label(settingsText("settingsForm.animationPreviewButton.button"), systemImage: "play.fill") }
                        .accessibilityLabel(settingsText("settingsForm.animationPreviewButton.button") + clip.title)
                }
            }
            .labeledContentStyle(SettingsFieldStyle())
            if weighted {
                let range = PetPreferences.clipWeightRange(clip.id)
                LabeledContent(settingsText("settingsForm.slider")) {
                    PreferenceSlider(title: clip.title + settingsText("settingsForm.slider"),
                        value: Binding(get: { preferences.weight(clip.id) }, set: { preferences.setWeight(Int($0), for: clip.id) }),
                        range: Double(range.lowerBound)...Double(range.upperBound))
                }
                .labeledContentStyle(SettingsFieldStyle())
            }
        }
    }
}
