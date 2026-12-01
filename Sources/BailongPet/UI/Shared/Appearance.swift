import AppKit
import CoreImage

// 只覆盖本应用外观；nil 交给 AppKit 随系统明暗模式实时更新。
enum AppAppearance {
    static let choices = [("system",L10n.text(.settings,"appearance.choices")),("light",L10n.text(.settings,"appearance.choices.2")),("dark",L10n.text(.settings,"appearance.choices.3"))]
    static var selection: String {SettingsStorage.defaults.string(forKey:"appearanceMode") ?? "system"}
    private static let systemColorObserver = NotificationCenter.default.addObserver(forName:NSColor.systemColorsDidChangeNotification,object:nil,queue:.main) { _ in
        NotificationCenter.default.post(name:AppAccent.didChange,object:nil)
    }
    static func apply() {
        _ = systemColorObserver
        switch selection {
        case "light": NSApp.appearance = NSAppearance(named:.aqua)
        case "dark": NSApp.appearance = NSAppearance(named:.darkAqua)
        default: NSApp.appearance = nil
        }
        NotificationCenter.default.post(name:AppAccent.didChange,object:nil)
    }
    static func select(_ value: String) {
        SettingsStorage.defaults.set(value,forKey:"appearanceMode")
        apply()
    }
    // 计时器与 Core Animation 不在 AppKit 的绘制上下文中，显式按所属视图解析动态色。
    static func resolvedColor(_ color:NSColor,for appearance:NSAppearance) -> CGColor {
        var result = NSColor.clear.cgColor
        appearance.performAsCurrentDrawingAppearance {result = color.cgColor}
        return result
    }
    static let bubbleTextBackground = NSColor(name:nil) { appearance in
        let preferences = PetPreferences.shared
        guard preferences.usesGlass, !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else {return .windowBackgroundColor}
        let dark = appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
        let gray:CGFloat = dark ? 0.22 : 0.84
        let glass = NSColor(srgbRed:gray,green:gray,blue:gray,alpha:1)
        if preferences.bool("glassFollowsSystem") {return glass}
        let opacity = preferences.number("glassOpacity")
        var background = glass
        appearance.performAsCurrentDrawingAppearance {
            background = glass.blended(withFraction:opacity,of:.windowBackgroundColor) ?? glass
        }
        return background
    }
}

enum AppAccent {
    static let didChange = Notification.Name("BailongAccentDidChange")
    static let choices = [("system",L10n.text(.settings,"appearance.choices")),("blue",L10n.text(.settings,"appearance.choices.4")),("purple",L10n.text(.settings,"appearance.choices.5")),("pink",L10n.text(.settings,"appearance.choices.6")),("red",L10n.text(.settings,"appearance.choices.7")),("orange",L10n.text(.settings,"appearance.choices.8")),("yellow",L10n.text(.settings,"appearance.choices.9")),("green",L10n.text(.settings,"appearance.choices.10")),("gray",L10n.text(.settings,"appearance.choices.11")),("custom",L10n.text(.settings,"appearance.render.text.2"))]
    static var selection: String {SettingsStorage.defaults.string(forKey:"accentStyle") ?? "system"}
    static var color: NSColor {color(for:selection)}
    static let insertionPoint = NSColor(name:nil) { _ in
        selection == "system" ? .textInsertionPointColor : foregroundColor
    }
    static var textOnFill:NSColor {textColor(on:color)}
    static func textColor(on fill:NSColor) -> NSColor {
        guard let rgb = fill.usingColorSpace(NativeAccentTint.workingSpace) else {return .alternateSelectedControlTextColor}
        let luminance = 0.2126*rgb.redComponent + 0.7152*rgb.greenComponent + 0.0722*rgb.blueComponent
        return luminance > 0.179 ? .black : .white
    }
    static func textSelection(in appearance:NSAppearance,active:Bool,background:NSColor) -> (fill:NSColor,text:NSColor) {
        guard active else {return (.unemphasizedSelectedTextBackgroundColor,.unemphasizedSelectedTextColor)}
        guard selection != "system" else {return (.selectedTextBackgroundColor,.selectedTextColor)}
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let accent = foregroundColor(color,for:appearance,increasedContrast:highContrast,backgroundColor:background)
        var fill = accent
        appearance.performAsCurrentDrawingAppearance {
            fill = background.blended(withFraction:highContrast ? 0.55 : 0.36,of:accent) ?? accent
        }
        return (fill,textColor(on:fill))
    }
    // 文字使用独立动态色（固定对象身份以避免属性字典反复新建）；原取样色继续用于按钮、色点和填充。
    static let foregroundColor = NSColor(name:nil) {appearance in foregroundColor(color,for:appearance)}
    static let bubbleForegroundColor = NSColor(name:nil) {appearance in
        foregroundColor(color,for:appearance,backgroundColor:AppAppearance.bubbleTextBackground)
    }
    static func foregroundColor(_ base:NSColor,for appearance:NSAppearance,increasedContrast:Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,backgroundColor:NSColor = .windowBackgroundColor) -> NSColor {
        var source = [CGFloat](), background = [CGFloat]()
        appearance.performAsCurrentDrawingAppearance {
            let rgb = base.usingColorSpace(.sRGB)!
            let backing = backgroundColor.usingColorSpace(.sRGB)!
            source = [rgb.redComponent,rgb.greenComponent,rgb.blueComponent]
            background = [backing.redComponent,backing.greenComponent,backing.blueComponent]
        }
        func linear(_ value:CGFloat) -> CGFloat {value <= 0.04045 ? value/12.92 : pow((value+0.055)/1.055,2.4)}
        func encoded(_ value:CGFloat) -> CGFloat {value <= 0.0031308 ? value*12.92 : 1.055*pow(value,1/2.4)-0.055}
        func luminance(_ rgb:[CGFloat]) -> CGFloat {rgb[0]*0.2126+rgb[1]*0.7152+rgb[2]*0.0722}
        let components = source.map(linear), light = luminance(components)
        let backgroundLight = luminance(background.map(linear))
        let dark = appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
        let contrast:CGFloat = increasedContrast ? 7 : 4.5
        // 以传入底色建立文字基准，不把它当作玻璃后的实际桌面取样。
        let required = min(1,max(0,dark ? contrast*(backgroundLight+0.05)-0.05 : (backgroundLight+0.05)/contrast-0.05))
        let target:CGFloat = dark ? 1 : 0
        let fraction:CGFloat
        if dark ? light < required : light > required {fraction = (required-light)/(target-light)}
        else {fraction = 0}
        let adjusted = components.map {encoded($0+(target-$0)*fraction)}
        return NSColor(srgbRed:adjusted[0],green:adjusted[1],blue:adjusted[2],alpha:1)
    }
    // 浅色沿用原有取样，深色按 macOS 27.2.1 的 controlAccentColor 采样。
    private static let presets: [String:NSColor] = [
        "blue": sampled(0x007AFF), "purple": sampled(0x953D96, dark: 0xA550A7),
        "pink": sampled(0xF74F9E), "red": sampled(0xE0383E, dark: 0xFF5257),
        "orange": sampled(0xF7821B), "yellow": sampled(0xFFC726, dark: 0xFFC600),
        "green": sampled(0x62BA46), "gray": sampled(0x989898, dark: 0x8C8C8C)
    ]
    private static func sampled(_ light: Int, dark: Int? = nil) -> NSColor {
        func srgb(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        let lightColor = srgb(light)
        guard let dark else { return lightColor }
        let darkColor = srgb(dark)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor
        }
    }
    static func color(for key:String) -> NSColor {
        if key == "system" {return .controlAccentColor}
        if key == "custom", let rgb = SettingsStorage.defaults.array(forKey:"accentRGB") as? [Double], rgb.count == 3 {
            return NSColor(srgbRed:rgb[0],green:rgb[1],blue:rgb[2],alpha:1)
        }
        return presets[key] ?? presets["purple"]!
    }
    static func select(_ key: String) {
        SettingsStorage.defaults.set(key,forKey:"accentStyle")
        NotificationCenter.default.post(name:didChange,object:nil)
    }
    static func selectionColor(for appearance: NSAppearance) -> NSColor {
        guard appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua else {return color}
        // 选中背景独立加深，不改变文字用色。
        var fill = color
        appearance.performAsCurrentDrawingAppearance { fill = fill.blended(withFraction:0.18,of:.black) ?? fill }
        return fill
    }
    static func setCustom(_ color: NSColor) {
        guard let rgb = color.usingColorSpace(.sRGB) else {return}
        SettingsStorage.defaults.set([rgb.redComponent,rgb.greenComponent,rgb.blueComponent],forKey:"accentRGB")
        select("custom")
    }
}

enum StatusTextColor {
    static let red = adaptive(.systemRed)
    static let amber = adaptive(NSColor(srgbRed:1,green:0.75,blue:0,alpha:1))
    static let orange = adaptive(.systemOrange)
    static let yellow = adaptive(.systemYellow)
    static let green = adaptive(.systemGreen)
    static let blue = adaptive(.systemBlue)
    static let teal = adaptive(.systemTeal)
    static let purple = adaptive(.systemPurple)
    static let pink = adaptive(.systemPink)
    static let secondary = NSColor(name:nil) {appearance in
        guard appearance.bestMatch(from:[.aqua,.darkAqua]) != .darkAqua else {return .secondaryLabelColor}
        var base = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance {
            base = NSColor.labelColor.withAlphaComponent(1).blended(withFraction:0.28,of:.windowBackgroundColor)!
        }
        return AppAccent.foregroundColor(base,for:appearance,backgroundColor:AppAppearance.bubbleTextBackground)
    }
    private static func adaptive(_ base:NSColor) -> NSColor {
        NSColor(name:nil) {appearance in
            AppAccent.foregroundColor(base,for:appearance,backgroundColor:AppAppearance.bubbleTextBackground)
        }
    }
}

// NSSwitch 没有公开 tint 属性。公开 contentFilters 仅映射原生绘制的颜色，
// 不访问内部子视图、不重画形状，也不替换系统动画、键盘或辅助功能。
enum NativeAccentTint {
    fileprivate static let workingSpace = NSColorSpace(cgColorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!)!
    static func apply(to view:NSView) {
        view.wantsLayer = true
        // 在关闭状态也保留映射，原生动画第一帧就使用应用强调色。
        guard AppAccent.selection != "system" else {view.contentFilters = []; return}
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            let source = NSColor.controlAccentColor.usingColorSpace(workingSpace)!
            let target = AppAccent.color.usingColorSpace(workingSpace)!
            let from = [source.redComponent,source.greenComponent,source.blueComponent]
            let to = [target.redComponent,target.greenComponent,target.blueComponent]
            let mean = from.reduce(0,+)/3
            let chroma = from.map {$0-mean}, norm = from.map {($0-mean)*($0-mean)}.reduce(0,+)
            let filter:CIFilter
            if norm > 0.00001 {
                // 保持黑、白、灰和 alpha；把原生强调色映射到应用选色。
                filter = CIFilter(name:"CIColorMatrix")!
                for (row,key) in ["inputRVector","inputGVector","inputBVector"].enumerated() {
                    let values = (0..<3).map { column in (row == column ? CGFloat(1) : 0)+(to[row]-from[row])*chroma[column]/norm }
                    filter.setValue(CIVector(x:values[0],y:values[1],z:values[2],w:0),forKey:key)
                }
                filter.setValue(CIVector(x:0,y:0,z:0,w:1),forKey:"inputAVector")
                filter.setValue(CIVector(x:0,y:0,z:0,w:0),forKey:"inputBiasVector")
            } else {
                // 系统石墨色没有色度；只对选中的中间灰值着色，黑白端点不变。
                filter = CIFilter(name:"CIColorPolynomial")!
                for (row,key) in ["inputRedCoefficients","inputGreenCoefficients","inputBlueCoefficients"].enumerated() {
                    let adjustment = (to[row]-from[row])/max(0.00001,from[row]*(1-from[row]))
                    filter.setValue(CIVector(x:0,y:1+adjustment,z:-adjustment,w:0),forKey:key)
                }
                filter.setValue(CIVector(x:0,y:1,z:0,w:0),forKey:"inputAlphaCoefficients")
            }
            view.contentFilters = [filter]
        }
    }
}
extension NSAlert {
    // 视觉主操作与回车默认操作分开，审批仍默认拒绝。
    func applyAccent(primary: Int = 0, keyboardDefault: Int? = 0) {
        if buttons.isEmpty {addButton(withTitle:L10n.text(.app,"nativeControls.showError.button"))}
        layout()
        let dangerous = buttons.contains(where: \.hasDestructiveAction)
        for (index,button) in buttons.enumerated() {
            // 默认按钮的底色由 AppKit 单独绘制；保留原底色供 NativeAccentTint 映射。
            let isDefault = !dangerous && index == keyboardDefault
            button.bezelColor = index == primary && !isDefault && !button.hasDestructiveAction ? AppAccent.color : nil
            if button.keyEquivalent == "\r" || button.keyEquivalent == "\u{3}" {button.keyEquivalent = ""}
        }
        if !dangerous, let keyboardDefault, buttons.indices.contains(keyboardDefault) {
            let button = buttons[keyboardDefault]
            button.keyEquivalent = "\r"; window.defaultButtonCell = button.cell as? NSButtonCell
            if AppAccent.selection != "system" {NativeAccentTint.apply(to:button)}
        } else {window.defaultButtonCell = nil}
    }
    func beginDangerousSheet(for parent:NSWindow, completion:@escaping (NSApplication.ModalResponse)->Void) {
        precondition(buttons.contains(where: \.hasDestructiveAction))
        applyAccent(primary:buttons.firstIndex(where: \.hasDestructiveAction)!,keyboardDefault:nil)
        // 连聚焦按钮的回车激活也拦截；仅拦当前确认框，不影响其他窗口。
        let monitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self, parent.attachedSheet === self.window else {return event}
            let target = event.window ?? NSApp.keyWindow
            guard target === self.window || target === parent else {return event}
            if event.keyCode == 36 || event.keyCode == 76 {return nil}
            return event
        }
        beginSheetModal(for:parent) { response in
            if let monitor {NSEvent.removeMonitor(monitor)}
            completion(response)
        }
        window.defaultButtonCell = nil
    }
}
