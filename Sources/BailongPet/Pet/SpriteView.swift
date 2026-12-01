import SwiftUI

private struct SpriteFrame: Equatable {
    let image: CGImage
    let rect: CGRect
    let bounds: CGRect
    let transform: CGAffineTransform
    let clipped: Bool
    let backingScale: CGFloat
    static func == (a: Self, b: Self) -> Bool {
        a.image === b.image && a.rect == b.rect && a.bounds == b.bounds && a.transform == b.transform &&
            a.clipped == b.clipped && a.backingScale == b.backingScale
    }
}

private final class SpriteDisplay: ObservableObject {
    @Published var frame: SpriteFrame?
    @Published var fadingFrom: SpriteFrame?
    var fadeStart: TimeInterval = 0
}

private struct SpriteCanvas: View {
    @ObservedObject var display: SpriteDisplay

    var body: some View {
        if let frame = display.frame {
            if let previous = display.fadingFrom {
                TimelineView(.animation) { _ in
                    let elapsed = ProcessInfo.processInfo.systemUptime - display.fadeStart
                    let t = min(1,max(0,elapsed / AnimationTransition.duration))
                    canvas(frame,previous:previous,progress:t*t*(3-2*t))
                }
            } else { canvas(frame,previous:nil,progress:1) }
        } else { Color.clear }
    }
    private func canvas(_ frame: SpriteFrame, previous: SpriteFrame?, progress: Double) -> some View {
        Canvas { context, size in
            if frame.clipped { context.clip(to:Path(CGRect(origin:.zero,size:size))) }
            func draw(_ state: SpriteFrame, opacity: Double) {
                var layer = context
                layer.opacity = opacity
                layer.concatenate(state.transform)
                layer.draw(Image(decorative:state.image,scale:state.backingScale),in:state.rect)
            }
            if let previous {
                draw(previous,opacity:1-progress)
                context.blendMode = .plusLighter
            }
            draw(frame,opacity:progress)
        }
    }
}

// The nonactivating panel delivers pressure, right-click tracking and screen-space drag coordinates here.
final class SpriteView: NSView {
    weak var pet: PetController?
    private let display = SpriteDisplay()
    private var shadowState: SpriteFrame?
    private var pendingFrame: SpriteFrame?
    private var endFade: DispatchWorkItem?
    var transitionImage: CGImage? { pendingFrame?.image ?? display.fadingFrom?.image }

    override init(frame frameRect: NSRect) {
        super.init(frame:frameRect)
        pressureConfiguration = NSPressureConfiguration(pressureBehavior:.primaryDeepClick)
        let host = NSHostingView(rootView:SpriteCanvas(display:display))
        host.sizingOptions = []; host.frame = bounds; host.autoresizingMask = [.width,.height]
        addSubview(host)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector:#selector(motionSettingsChanged),
            name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
    }
    required init?(coder:NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point:NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func layout() {super.layout(); refreshFrame()}
    override func viewDidMoveToWindow() {super.viewDidMoveToWindow(); refreshFrame()}
    override func viewDidChangeBackingProperties() {super.viewDidChangeBackingProperties(); refreshFrame()}

    // 只由已通过请求身份校验的动作交接调用；原动画流仍按原时机释放。
    func prepareTransition(to frame: Frame, clip: Clip) {
        cancelTransition()
        guard let pet, !pet.hidden, pet.preferences.bool("animationSmoothTransition"),
              pet.preferences.bool("bubbleMotion"), !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              pet.current.id != clip.id, !pet.dockAnimating, !pet.isDragTilting, let previous = pet.currentFrame,
              previous.image !== frame.image,
              display.frame?.image === previous.image,
              AnimationTransition.overlap(previous, clip: pet.current, frame, nextClip: clip) >= AnimationTransition.minimumOverlap else { return }
        pendingFrame = display.frame
    }
    @objc private func motionSettingsChanged() {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            cancelTransition()
            pet?.resetDragTilt()
            pet?.landAfterThrow()
            pet?.finishWindowDockMotion()
        }
    }
    func cancelTransition() {
        endFade?.cancel(); endFade = nil; pendingFrame = nil
        if display.fadingFrom != nil { display.fadingFrom = nil }
    }
    deinit { endFade?.cancel(); NSWorkspace.shared.notificationCenter.removeObserver(self) }

    func refreshFrame() {
        guard let pet, !pet.hidden, let frame = pet.currentFrame else {return}
        let state = SpriteFrame(image:frame.image,rect:pet.drawRect,bounds:bounds,transform:pet.transform,
                                clipped:pet.clipsDockedSprite,backingScale:window?.backingScaleFactor ?? 1)
        if display.fadingFrom != nil, let previous = display.frame,
           previous.bounds != state.bounds || previous.transform != state.transform ||
           previous.clipped != state.clipped || previous.backingScale != state.backingScale {
            cancelTransition()
        }
        if state != display.frame {
            if let pendingFrame {
                self.pendingFrame = nil
                display.fadeStart = ProcessInfo.processInfo.systemUptime
                display.fadingFrom = pendingFrame
                let end = DispatchWorkItem { [weak self] in self?.cancelTransition() }
                endFade = end
                DispatchQueue.main.asyncAfter(deadline:.now()+AnimationTransition.duration,execute:end)
            }
            display.frame = state
            pet.diagnostics?.record(frame.image)
        }
        // 起播首帧已提交时，最终 Animation 交接仍要登记这次加载的就绪时间。
        if let animation = pet.animation,let timing = animation.loadTiming,timing.submittedAt == nil {
            let submitted = ProcessInfo.processInfo.systemUptime
            animation.loadTiming?.submittedAt = submitted
            if let transition = timing.monitorTransition,let monitor = TerminalMonitor.active,monitor.showsAnimation,let handed = timing.handedAt {
                let ms = TerminalMonitor.milliseconds
                let stages = [L10n.text(.diagnostics,"spriteView.stages")+ms(timing.readyAt-timing.requestedAt),
                              L10n.text(.diagnostics,"spriteView.refreshFrame.text")+ms(handed-timing.readyAt),L10n.text(.diagnostics,"spriteView.refreshFrame.text.2")+ms(submitted-handed)]
                monitor.write(.animation,([transition]+stages).joined(separator:"  ·  "))
                animation.loadTiming?.monitorTransition = nil
            }
        }
        if window?.hasShadow == true {
            if shadowState != state {window?.invalidateShadow(); shadowState = state}
        } else {shadowState = nil}
    }
    func releaseDisplayTracking() {
        cancelTransition()
        display.frame = nil; shadowState = nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {true}
    override func shouldDelayWindowOrdering(for event:NSEvent) -> Bool {true}
    override func mouseDown(with event: NSEvent) {
        NSApp.preventWindowOrdering(); pet?.mouseDown(event)
    }
    override func mouseDragged(with event: NSEvent) {pet?.mouseDragged(to:NSEvent.mouseLocation,modifiers:event.modifierFlags)}
    override func pressureChange(with event:NSEvent) {
        if event.stage == 2 {pet?.forceClick()}
    }
    override func mouseUp(with event: NSEvent) {pet?.mouseUp(event)}
    override func rightMouseDown(with event: NSEvent) {
        NSApp.preventWindowOrdering(); pet?.rightMouseDown(event)
    }
    override func rightMouseUp(with event: NSEvent) {}
}
