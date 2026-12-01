import SwiftUI
import Combine

extension PetPreferences: ObservableObject {
    var objectWillChange: Publishers.Map<NotificationCenter.Publisher, Void> {
        NotificationCenter.default.publisher(for: Self.didChange, object: self).map { _ in () }
    }

    func toggleBinding(_ key: String) -> Binding<Bool> {
        Binding(get: { self.bool(key) }, set: { self.set($0, for: key) })
    }

    func choiceBinding(_ key: String) -> Binding<String> {
        Binding(get: { self.string(key) }, set: { self.set($0, for: key) })
    }
}

final class SettingsPageLocation: ObservableObject {
    struct Target: Equatable {
        let title: String
        let id = UUID()
    }
    @Published var target: Target?
}

struct SettingsPageView<Rows: View>: View {
    @ObservedObject var location: SettingsPageLocation
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        ScrollViewReader { proxy in
            Form { rows() }
                .formStyle(.grouped)
                .contentMargins(.horizontal, 24, for: .scrollContent)
                .task(id: location.target) {
                    guard let target = location.target else { return }
                    proxy.scrollTo(target.title, anchor: .center)
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    if target.id == location.target?.id { location.target = nil }
                }
                .environmentObject(location)
                .frame(maxWidth: 780 + 48)
                .frame(maxWidth: .infinity)
        }
        .modifier(PetAccentTint())
    }
}

struct SettingsGroupHeading: View {
    let title: String
    let icon: Image?

    init(_ title: String, systemImage: String) {
        self.init(title, icon: Image(systemName: systemImage))
    }

    init(_ title: String, icon: Image?) {
        self.title = title
        self.icon = icon
    }

    var body: some View {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let icon {
                icon.resizable().scaledToFit().frame(width: 16, height: 16)
                    .alignSymbol(to: font).accessibilityHidden(true)
            }
            Text(title).font(Font(font)).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
        .textCase(nil)
        .id(title)
    }
}

struct SettingsField<Control: View>: View {
    let title: String
    var detail: String?
    var help: String?
    @ViewBuilder let control: () -> Control
    @EnvironmentObject private var location: SettingsPageLocation

    var body: some View {
        LabeledContent {
            control()
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                SettingsFieldTitle(title: title, help: help)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .labeledContentStyle(SettingsFieldStyle())
        .id(title)
        .listRowBackground(location.target?.title == title ? Color(nsColor: AppAccent.color).opacity(0.16) : nil)
    }
}

struct SettingsFieldStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .sliderAxis, spacing: 24) {
            configuration.label.frame(minWidth: 96, maxWidth: .infinity, alignment: .leading)
            configuration.content
        }
    }
}

private struct SettingsFieldTitle: View {
    let title: String
    let help: String?

    var body: some View {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(title).fixedSize(horizontal: false, vertical: true)
            if let help {
                HoverHelpIcon(label: title, message: help)
                    .frame(width: font.pointSize, height: font.pointSize)
                    .alignSymbol(to: font)
            }
        }
    }
}

private extension VerticalAlignment {
    enum SliderAxis: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat { dimensions[VerticalAlignment.center] }
    }
    static let sliderAxis = VerticalAlignment(SliderAxis.self)
}

private struct SettingsSliderRow<Field: View>: View {
    let unit: String
    let slider: AccentSlider
    var limits: (lower: String, upper: String)?
    @ViewBuilder let field: () -> Field

    var body: some View {
        HStack(alignment: .sliderAxis, spacing: 8) {
            field().labelsHidden().monospacedDigit().multilineTextAlignment(.trailing).frame(width: 54)
            Text(unit).font(.caption).foregroundStyle(.secondary).fixedSize()
                .frame(minWidth: 24, alignment: .leading).accessibilityHidden(unit.isEmpty)
            VStack(spacing: 2) {
                slider.alignmentGuide(.sliderAxis) { $0[VerticalAlignment.center] }
                if let limits {
                    HStack {
                        Text(limits.lower)
                        Spacer(minLength: 6)
                        Text(limits.upper).multilineTextAlignment(.trailing)
                    }
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }.frame(minWidth: 90, idealWidth: 180, maxWidth: 180)
        }
    }
}

struct IntegerPreferenceControl: View {
    let title: String
    let unit: String
    let range: ClosedRange<Int>
    let invalidValue: Int?
    @Binding var value: Int
    @ViewState private var draft = ""
    @FocusState private var editing: Bool

    private func commit() {
        let parsed = Int(draft.trimmingCharacters(in: .whitespacesAndNewlines))
        let result: Int
        if let parsed, range.contains(parsed) { result = parsed }
        else { result = invalidValue ?? parsed.map { min(range.upperBound, max(range.lowerBound, $0)) } ?? value }
        draft = String(result)
        if value != result { value = result }
    }

    var body: some View {
        let selection = Binding(get: { Double(value) }, set: { number in
            let result = Int(number.rounded())
            if result != value { value = result }
        })
        let slider = AccentSlider(title, value: selection, range: Double(range.lowerBound)...Double(range.upperBound),
                                  step: 1, ticks: 7, continuous: invalidValue == nil)
        SettingsSliderRow(unit: unit, slider: slider, limits: ("\(range.lowerBound) \(unit)", "\(range.upperBound) \(unit)")) {
            TextField(title, text: $draft).focused($editing).onSubmit(commit)
        }
        .onAppear { draft = String(value) }
        .onChange(of: value) { _, newValue in if !editing { draft = String(newValue) } }
        .onChange(of: editing) { wasEditing, isEditing in if wasEditing && !isEditing { commit() } }
    }
}

func settingsText(_ key: String) -> String { L10n.text(.settings, key) }

struct PreferenceSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    var suffix = ""
    var minimumLabel: String?

    var body: some View {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...(step < 1 ? 2 : 0)))
        let selection = Binding(get: { value }, set: { number in
            guard number.isFinite else { return }
            value = min(range.upperBound, max(range.lowerBound, (number / step).rounded() * step))
        })
        let showsLimits = !(suffix == "%" && range == 0...100)
        let steps = Int(((range.upperBound - range.lowerBound) / step).rounded())
        let unit = suffix.isEmpty ? "" : " " + suffix
        let limits = (minimumLabel ?? (range.lowerBound.formatted(format) + unit), range.upperBound.formatted(format) + unit)
        let slider = AccentSlider(title, value: selection, range: range, step: step, ticks: showsLimits ? (steps <= 12 ? steps + 1 : 7) : 0)
        SettingsSliderRow(unit: suffix, slider: slider, limits: showsLimits ? limits : nil) {
            TextField(title, value: selection, format: format)
        }
    }
}

extension PetPreferences {
    func numberBinding(_ key: String) -> Binding<Double> {
        Binding(get: { self.number(key) }, set: { self.set($0, for: key) })
    }
}

struct SettingsChoice: View {
    let title: String
    let options: [(String, String)]
    @Binding var selection: String
    var width: CGFloat = 190
    var body: some View {
        if options.contains(where: { $0.1.contains("\t") }) {
            TabbedPreferenceMenu(title: title, options: options, selection: $selection).frame(width: width)
        } else {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
            }.labelsHidden().frame(maxWidth: width)
        }
    }
}

private struct TabbedPreferenceMenu: NSViewRepresentable {
    let title: String
    let options: [(String, String)]
    @Binding var selection: String

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSPopUpButton {
        let menu = AccentPopUpButton()
        menu.target = context.coordinator
        menu.action = #selector(Coordinator.selectItem(_:))
        return menu
    }
    func updateNSView(_ menu: NSPopUpButton, context: Context) {
        let titles = options.map(\.1)
        if menu.itemTitles != titles {
            menu.removeAllItems()
            menu.addItems(withTitles: titles)
            let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
            let widths = titles.map { (($0.components(separatedBy: "\t")[0]) as NSString).size(withAttributes: [.font: font]).width }
            let style = NSMutableParagraphStyle()
            style.tabStops = [NSTextTab(textAlignment: .left, location: max(64, (widths.max() ?? 0) + 24))]
            for item in menu.itemArray {
                item.attributedTitle = NSAttributedString(string: item.title, attributes: [.paragraphStyle: style, .font: font])
            }
        }
        menu.setAccessibilityLabel(title)
        menu.selectItem(at: options.firstIndex { $0.0 == selection } ?? -1)
        context.coordinator.select = { index in
            if options.indices.contains(index) { selection = options[index].0 }
        }
    }
    final class Coordinator: NSObject {
        var select: ((Int) -> Void)?
        @objc func selectItem(_ menu: NSPopUpButton) { select?(menu.indexOfSelectedItem) }
    }
}
