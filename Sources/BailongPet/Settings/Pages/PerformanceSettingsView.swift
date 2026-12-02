import SwiftUI

struct PerformanceSettingsView: View {
    @ObservedObject var preferences: PetPreferences

    var body: some View {
        Section {
            let title = settingsText("search.add.text.86")
            SettingsField(title: title) {
                let keys = ["settingsWindow.animationQuality.option.auto"] + (2...5).map { "settingsWindow.animationQuality.title.\($0)" }
                SettingsChoice(title: title, options: Array(zip(["auto","720","512","384","256"], keys.map(settingsText))),
                               selection: preferences.choiceBinding("animationQuality"), width: 250)
            }
            let fps = settingsText("search.add.text.87")
            SettingsField(title: fps) {
                Picker(fps, selection: preferences.choiceBinding("animationFPSLimit")) {
                    Text(settingsText("settingsWindow.animationFPSLimit.option.full")).tag("full")
                    Text(verbatim: "20 FPS").tag("20")
                    Text(verbatim: "15 FPS").tag("15")
                }.settingsPopUp(maxWidth: 190)
            }
            toggle("search.add.text.90", "preloadWholeAnimation", "settingsWindow.preloadWholeAnimation.detail")
            if !preferences.bool("preloadWholeAnimation") {
                number("search.add.text.88", "animationBufferFrames", "settingsForm.unit", detail: "settingsForm.result",
                       invalidValue: PetPreferences.defaults["animationBufferFrames"] as? Int)
                toggle("search.add.text.89", "animationOpeningCache", "settingsWindow.animationOpeningCache.detail")
            }
        } header: { heading("search.add.text.48", "film") }
        Section {
            toggle("search.add.text.93", "bubbleMotion", "settingsWindow.bubbleMotion.detail")
            if preferences.bool("bubbleMotion") {
                toggle("search.add.text.95", "animationSmoothTransition", "settingsWindow.animationSmoothTransition.detail")
            }
            toggle("search.add.text.96", "animationEdgeCleanup", "settingsWindow.animationEdgeCleanup.detail")
            toggle("search.add.text.98", "petShadow")
        } header: { heading("search.add.text.92", "sparkles") }
        Section {
            toggle("search.add.text.101", "quotaCacheEnabled", "settingsWindow.quotaCacheEnabled.detail")
            if preferences.bool("quotaCacheEnabled") {
                number("search.add.text.102", "quotaCacheSeconds", "activity.leisureInterval.suffix")
            }
            toggle("quota.poll.title", "quotaPolling", "quota.poll.detail")
            if preferences.bool("quotaPolling") {
                number("quota.interval.title", "quotaPollMinutes", "messages.taskReminderEnabled.title.2")
            }
            toggle("quota.ring.title", "quotaRing", "quota.ring.detail")
        } header: { heading("search.add.text.100", AppIcons.quotaSymbol) }
        Section {
            toggle("search.add.text.105", "showDiagnostics")
        } header: { heading("search.add.text.104", "chart.xyaxis.line") }
    }

    private func heading(_ key: String, _ symbol: String) -> some View {
        let title = settingsText(key)
        return SettingsGroupHeading(title, systemImage: symbol)
    }

    static func searchTarget(_ entry: SettingsSearchEntry, preferences: PetPreferences) -> String {
        if preferences.bool("preloadWholeAnimation"),
           ["search.add.text.88", "search.add.text.89"].map(settingsText).contains(entry.title) { return entry.group }
        if !preferences.bool("bubbleMotion"), entry.title == settingsText("search.add.text.95") { return entry.group }
        if !preferences.bool("quotaCacheEnabled"), entry.title == settingsText("search.add.text.102") { return entry.group }
        if !preferences.bool("quotaPolling"), entry.title == settingsText("quota.interval.title") { return entry.group }
        return entry.title
    }

    private func toggle(_ titleKey: String, _ key: String, _ detail: String? = nil) -> some View {
        let title = settingsText(titleKey)
        return SettingsField(title: title, detail: detail.map(settingsText)) {
            AccentSwitchControl(title, isOn: preferences.toggleBinding(key))
        }
    }

    private func number(_ titleKey: String, _ key: String, _ unit: String, detail: String? = nil,
                        invalidValue: Int? = nil) -> some View {
        let title = settingsText(titleKey)
        let range = PetPreferences.ranges[key]!
        return SettingsField(title: title, detail: detail.map(settingsText)) {
            IntegerPreferenceControl(title: title, unit: settingsText(unit),
                                     range: Int(range.lowerBound)...Int(range.upperBound), invalidValue: invalidValue,
                                     value: Binding(get: { Int(preferences.number(key)) }, set: { preferences.set($0, for: key) }))
        }
    }
}
