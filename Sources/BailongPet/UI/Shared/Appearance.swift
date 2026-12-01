import AppKit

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
    private static let linearSRGB = NSColorSpace(cgColorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!)!
    static var textOnFill:NSColor {textColor(on:color)}
    static func textColor(on fill:NSColor) -> NSColor {
        guard let rgb = fill.usingColorSpace(linearSRGB) else {return .alternateSelectedControlTextColor}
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
