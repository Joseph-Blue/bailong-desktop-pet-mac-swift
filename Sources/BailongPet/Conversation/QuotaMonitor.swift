import AppKit

/// The same monitor serves all windows and sessions in the selected workspace.
final class QuotaMonitor {
    private unowned let pet: PetController
    private var pipe: CorePipe?
    private var retryTimer: Timer?
    private var workspace: String?
    private var interval: Int?
    private var showsRing = false
    private(set) var scope = 0
    private var presentation = QuotaRingPresentation()
    var onRefresh: (() -> Void)?

    init(pet: PetController) { self.pet = pet }

    func configure(workspace: String?, identityChanged: Bool = false, retry: Bool = false, requestRefresh: Bool = true) {
        let prefs = pet.preferences
        let seconds = prefs.bool("quotaPolling") ? Int(prefs.number("quotaPollMinutes")) * 60 : nil
        let ring = prefs.bool("quotaRing")
        let changed = self.workspace != workspace || identityChanged
        guard ring != showsRing || interval != seconds || changed || retry else { return }
        retryTimer?.invalidate()
        retryTimer = nil
        let first = pipe == nil
        let refresh = first || changed || (seconds != nil && interval == nil)
        self.workspace = workspace
        showsRing = ring
        interval = seconds
        if first || changed {
            scope += 1
            presentation = QuotaRingPresentation()
        }
        if !ring && seconds == nil { stop(); return }
        display()
        do {
            if pipe == nil {
                let core = CorePipe(PetCoreSessions.binary, ["quota"])
                try core.run(receive: { [weak self, weak core] frame in
                    guard let self, let core, self.pipe === core, frame["scope"] as? Int == self.scope else { return }
                    if frame["event"] as? String == "refresh" { self.onRefresh?() }
                    else if frame["event"] as? String == "quota" {
                        self.presentation = QuotaRingPresentation(frame: frame)
                        self.display()
                    }
                }, ended: { [weak self, weak core] reason in
                    guard let self, let core, self.pipe === core else { return }
                    self.failed(reason)
                })
                pipe = core
            }
            try pipe?.send(["action":"configure", "scope":scope, "intervalSeconds":seconds ?? 0, "refresh":refresh && requestRefresh])
        } catch { failed(error.localizedDescription) }
    }

    func retryIfNeeded(workspace: String?) {
        if pipe == nil && (showsRing || interval != nil) { configure(workspace:workspace,retry:true) }
    }

    func record(_ snapshot: QuotaQuery.Snapshot) {
        guard pipe != nil else { return }
        let summary = QuotaPresentation.hoverSummary(snapshot.value,account:snapshot.account)
        send(["action":"snapshot", "heading":summary.heading, "creditSummary":summary.credits as Any? ?? NSNull(),
              "value":snapshot.value, "fetchedAt":snapshot.fetchedAt.timeIntervalSince1970,
              "plan":snapshot.account?["planType"] ?? NSNull()])
    }

    func unavailable(_ message: String) {
        send(["action":"failure", "message":message])
    }

    func provider(_ provider: APIProviderIdentity) {
        send(["action":"snapshot", "value":[:], "fetchedAt":Date().timeIntervalSince1970,
              "provider":provider.name, "heading":provider.heading])
    }

    private func send(_ frame: [String:Any]) {
        guard let pipe else { return }
        var frame = frame
        frame["scope"] = scope
        do { try pipe.send(frame) } catch { failed(error.localizedDescription) }
    }

    private func display() {
        pet.setQuotaRing(showsRing ? presentation : nil)
    }

    private func failed(_ message: String) {
        pipe?.close()
        pipe = nil
        presentation.error = message
        TerminalMonitor.active?.write(.server, message, .error)
        display()
        if let interval {
            retryTimer?.invalidate()
            retryTimer = Timer.scheduledTimer(withTimeInterval:TimeInterval(interval),repeats:false) { [weak self] _ in
                guard let self else { return }
                self.retryIfNeeded(workspace:self.workspace)
            }
        }
    }

    func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
        scope += 1
        pipe?.close()
        pipe = nil
        presentation = QuotaRingPresentation()
        pet.setQuotaRing(nil)
    }
}
