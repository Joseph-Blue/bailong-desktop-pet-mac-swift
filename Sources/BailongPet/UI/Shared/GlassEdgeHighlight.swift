import SwiftUI

struct GlassEdgeHighlight: View {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    var body: some View {
        let dark = scheme == .dark
        let border = LinearGradient(stops: [
            .init(color: .white.opacity(dark ? 0.42 : 0.72), location: 0),
            .init(color: .white.opacity(dark ? 0.08 : 0.16), location: 0.55),
            .init(color: .white.opacity(dark ? 0.22 : 0.36), location: 1)
        ], startPoint: .top, endPoint: .bottom)
        RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(border,lineWidth:1/scale)
            .accessibilityHidden(true)
    }
}
