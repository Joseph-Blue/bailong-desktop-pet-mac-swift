import SwiftUI

struct BubbleViewport: NSViewRepresentable {
    let scroll: BubbleBodyScrollView
    let targetHeight: CGFloat

    final class Container: NSView {
        let scroll: BubbleBodyScrollView
        var targetHeight: CGFloat
        init(scroll: BubbleBodyScrollView, targetHeight: CGFloat) {
            self.scroll = scroll
            self.targetHeight = targetHeight
            super.init(frame: .zero)
            addSubview(scroll)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            scroll.setViewport(bounds, targetHeight: targetHeight)
        }
    }

    func makeNSView(context: Context) -> Container { Container(scroll: scroll, targetHeight: targetHeight) }
    func updateNSView(_ view: Container, context: Context) {
        if view.targetHeight != targetHeight {
            view.targetHeight = targetHeight
            view.needsLayout = true
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Container, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }
}
