import AppKit

// 桌面观察器提供的本轮状态，只保留发送和任务概览需要的公开字段。
struct ObservedDesktopTurn {
    let key: String
    let threadID: String
    let turnID: String
    let status: String
    let start: Date
    let end: Date?
    let title: String
    let activity: TaskActivity?
    let connectionFailed: Bool
    let directory:String
    let fileEdits:[FileEditSummary]
    var active: Bool {activeStatuses.contains(status)}
}

// 外部 Codex 会话的发送、待确认和只读设置状态；不持有内置 CodexConnection。
final class DesktopConversationSession {
    enum ModelNotice {
        case awaitingFirstSend, connecting, viewInCodex, failure(String)

        var message:String {
            switch self {
            case .awaitingFirstSend: return L10n.text(.conversation,"desktopConversationSession.awaitingFirstSend")
            case .connecting: return L10n.text(.conversation,"desktopConversationSession.connecting")
            case .viewInCodex: return L10n.text(.conversation,"desktopConversationSession.viewInCodex")
            case .failure(let message): return message
            }
        }
        var canRetry:Bool {
            if case .failure = self {return true}
            return false
        }
    }

    private enum NavigationRecovery {case existingConnection, none}
    private struct ColdPreparation {
        let request:UUID
        let thread:String
        let deadline:Date
        let send:(DesktopReply.PreparedConnection) -> Void
    }
    private let store:HistoryStore
    private let preferences:PetPreferences
    var observedTurns = [ObservedDesktopTurn]()
    private var queueProcesses = [String:Process]()
    private struct UnconfirmedSubmission {
        let channel:ProjectSendChannel
        let request:UUID
        let text:String
        let entry:ChatEntry
    }
    private var unconfirmedSubmissions = [String:UnconfirmedSubmission]()
    private var queuedAfterTurn = [String:String]()
    private let canSend:() -> Bool, isClosing:() -> Bool
    var onChange:() -> Void = {}, onPersist:() -> Void = {}
    var onSubmitted:(String,String,ChatEntry) -> Void = {_,_,_ in}
    var openThreadForReply:(String,@escaping () -> Bool,@escaping (Result<Bool,Error>) -> Void) -> Void = CodexConnection.openConversationForReply
    var queueDestination:() throws -> DesktopQueue.Destination = DesktopQueue.Destination.running
    var reopenThreadForReply:(String,@escaping () -> Bool) -> Void = CodexConnection.reopenConversationForReply
    var coldReopenOffsets:[TimeInterval] = [2.5,7.5,14.0]
    var coldDiscoveryTimeout:TimeInterval = 1.5
    var coldRetryInterval:TimeInterval = 0.25
    var coldTotalTimeout:TimeInterval = 60
    private var desktopSettings = [String:DesktopReply.Settings]()
    private var desktopModelNotes = [String:ModelNotice]()
    private var desktopModelChecked = [String:Date]()
    private var desktopModelRequests = [String:UUID]()
    private var settingsReady = Set<String>()
    private struct PendingSend {
        let id:UUID
        let trace:TerminalMonitor.Send?
        let channel:ProjectSendChannel
        var waitingForQueue = false
        var locatingComposer = false
    }
    private var desktopSending = [String:PendingSend]()
    private var coldPreparing = [String:ColdPreparation]()
    private var desktopUnconfirmed = Set<String>()
    private var desktopReplyNotes = [String:[ProjectSendChannel:String]]()

    init(store:HistoryStore,preferences:PetPreferences,canSend:@escaping () -> Bool,isClosing:@escaping () -> Bool) {
        self.store = store
        self.preferences = preferences
        self.canSend = canSend; self.isClosing = isClosing
    }
    var hasPendingSend:Bool {!desktopSending.isEmpty}
    func sending(_ key:String) -> Bool {desktopSending[key] != nil}
    func preparing(_ key:String) -> Bool {coldPreparing[key] != nil || desktopSending[key]?.waitingForQueue == true || desktopSending[key]?.locatingComposer == true}
    func cancelPreparation(_ key:String) {
        guard preparing(key),let pending = desktopSending.removeValue(forKey:key) else {return}
        coldPreparing.removeValue(forKey:key)
        pending.trace?.step(L10n.text(.conversation,"desktopConversationSession.cancelPreparation.text.2"),.warning)
        if pending.channel == .legacy {desktopModelRequests.removeValue(forKey:key)}
        desktopReplyNotes[key,default:[:]][pending.channel] = L10n.text(.conversation,"desktopConversationSession.cancelPreparation.text"); onChange()
    }
    func unconfirmed(_ key:String) -> Bool {desktopUnconfirmed.contains(key)}
    func replyNote(_ key:String,turnID:String? = nil) -> String? {
        let channel:ProjectSendChannel
        if let pending = desktopSending[key] {channel = pending.channel}
        else if desktopUnconfirmed.contains(key) {channel = unconfirmedSubmissions[key]?.channel ?? .legacy}
        else {channel = preferences.projectSendChannel == .core ? .modern : preferences.projectSendChannel}
        if let note = desktopReplyNotes[key]?[channel] {return note}
        guard channel == .modern,let turnID,queuedAfterTurn[key] == turnID else {return nil}
        return L10n.text(.conversation,"desktopConversationSession.replyNote.text")
    }
    func modelSettings(_ key:String) -> DesktopReply.Settings? {desktopSettings[key]}
    func modelNote(_ key:String) -> ModelNotice? {desktopModelNotes[key]}
    func canReply(_ key:String) -> Bool {settingsReady.contains(key)}
    func forget(_ key:String) {
        cancelPreparation(key)
        desktopSettings.removeValue(forKey:key)
        settingsReady.remove(key)
        queuedAfterTurn.removeValue(forKey:key); unconfirmedSubmissions.removeValue(forKey:key)
        desktopUnconfirmed.remove(key); desktopReplyNotes.removeValue(forKey:key)
        desktopModelNotes.removeValue(forKey:key); desktopModelChecked.removeValue(forKey:key); desktopModelRequests.removeValue(forKey:key)
    }
    func clear() {
        for key in desktopSending.keys.filter(preparing) {cancelPreparation(key)}
        desktopSettings.removeAll()
        settingsReady.removeAll()
        queuedAfterTurn.removeAll(); unconfirmedSubmissions.removeAll()
        desktopUnconfirmed.removeAll(); desktopReplyNotes.removeAll()
        desktopModelNotes.removeAll(); desktopModelChecked.removeAll(); desktopModelRequests.removeAll()
    }
    func target(_ conversation:Conversation,includingWaiting:Bool = false) -> (id:String,mode:DesktopReply.Mode,start:Date)? {
        if let live = observedTurns.first(where:{$0.threadID == conversation.threadID}) {
            guard let mode = DesktopReply.mode(for:live.status,includingWaiting:includingWaiting) else {return nil}
            return (live.turnID,mode,live.start)
        }
        // 读取未完成或失败时，不用旧历史中的执行状态开放插话。
        guard let last = conversation.turns.max(by:{$0.date < $1.date}),let id = last.id,
              DesktopReply.mode(for:last.status) == .start else {return nil}
        return (id,.start,last.date)
    }
    func refreshSettings(_ conversations:[Conversation]) {
        for conversation in conversations where conversation.external {refreshSettings(conversation)}
    }
    func refreshSettings(_ conversation:Conversation,force:Bool = false) {
        guard conversation.coreSidecar != true, preferences.projectSendChannel == .legacy,!isClosing(),let thread = conversation.threadID else {return}
        let key = conversation.key
        guard !sending(key),desktopModelRequests[key] == nil,force || Date().timeIntervalSince(desktopModelChecked[key] ?? .distantPast) >= 5 else {return}
        if force {desktopSettings.removeValue(forKey:key); settingsReady.remove(key); desktopModelNotes.removeValue(forKey:key)}
        let request = UUID(); desktopModelRequests[key] = request; desktopModelChecked[key] = Date()
        DesktopReply.prepareConnection(thread:thread,timeout:12) { [weak self,weak conversation] result in
            guard let self,let conversation,!self.isClosing(),self.desktopModelRequests[key] == request else {return}
            self.desktopModelRequests.removeValue(forKey:key)
            guard self.store.conversations.contains(where:{$0 === conversation}) else {return}
            switch result {
            case .success(let connection):
                self.desktopSettings[key] = connection.settings; self.desktopModelNotes.removeValue(forKey:key); self.settingsReady.insert(key)
            case .failure(let error):
                self.desktopSettings.removeValue(forKey:key)
                self.settingsReady.remove(key)
                if error is DesktopSocket.Unavailable || error is DesktopReply.OwnerUnavailable {
                    self.desktopModelNotes[key] = .awaitingFirstSend
                } else {
                    self.desktopModelNotes[key] = .failure(L10n.text(.conversation,"desktopConversationSession.refreshSettings.text")+error.localizedDescription)
                }
            }
            self.onChange()
        }
    }
    func submit(_ text:String,to conversation:Conversation,entry:ChatEntry,nextTurnAfter:String? = nil) {
        let key = conversation.key
        guard !isClosing(),canSend(),desktopSending[key] == nil,!desktopUnconfirmed.contains(key),
              let thread = conversation.threadID else {return}
        let channel = preferences.projectSendChannel
        let target = target(conversation,includingWaiting:nextTurnAfter != nil)
        if let nextTurnAfter {
            guard channel == .modern || channel == .core else {return}
            guard target?.id == nextTurnAfter else {
                desktopReplyNotes[key,default:[:]][.modern] = L10n.text(.conversation,"desktopConversationSession.submitQueued.message")
                onChange(); return
            }
        }
        guard let target else {return}
        if channel == .modern || channel == .core {
            guard nextTurnAfter != nil || target.mode == .start else {return}
            queuedAfterTurn.removeValue(forKey:key)
            submitQueued(text,to:conversation,entry:entry,thread:thread,previousTurn:target.id,nextTurn:nextTurnAfter != nil)
            return
        }
        queuedAfterTurn.removeValue(forKey:key)
        if channel == .accessibility {
            submitUsingAccessibility(text,to:conversation,entry:entry,thread:thread,turn:target.id)
            return
        }
        let request = UUID()
        let trace = TerminalMonitor.active?.begin(.ipc,
            context:TerminalMonitor.context(key)+L10n.text(.conversation,"desktopConversationSession.trace.text")+TerminalMonitor.tag(request.uuidString),
            event:target.mode == .steer ? L10n.text(.conversation,"desktopConversationSession.submit.text") : L10n.text(.conversation,"desktopConversationSession.submit.text.2"))
        desktopSending[key] = PendingSend(id:request,trace:trace,channel:.legacy)
        desktopModelRequests.removeValue(forKey:key)
        desktopReplyNotes[key,default:[:]][.legacy] = L10n.text(.conversation,"desktopConversationSession.connecting"); onChange()
        let needsOpen = !settingsReady.contains(key)
        let send:(NavigationRecovery) -> Void = { [weak self,weak conversation] recovery in
            guard let self,let conversation else {return}
            self.sendReply(text,to:conversation,entry:entry,thread:thread,target:target,request:request,recovery:recovery,deadline:Date().addingTimeInterval(20))
        }
        if needsOpen {
            openForReply(conversation,thread:thread,request:request) { [weak self,weak conversation] launched in
                guard let self,let conversation else {return}
                if launched {self.prepareColdReply(text,to:conversation,entry:entry,thread:thread,target:target,request:request)}
                else {send(.none)}
            }
        }
        else {send(.existingConnection)}
    }
    private func submitUsingAccessibility(_ text:String,to conversation:Conversation,entry:ChatEntry,thread:String,turn:String) {
        let key = conversation.key, request = UUID()
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let event = L10n.text(.conversation,"desktopAccessibility.start")+" · macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion) · Codex "+(preferences.desktopVersion?.display ?? "—")
        let trace = TerminalMonitor.active?.begin(.desktopAccessibility,context:TerminalMonitor.context(key,turn:turn),event:event)
        func note(_ value:String) {
            desktopReplyNotes[key,default:[:]][.accessibility] = value
            onChange()
        }
        func failed(_ message:String) {trace?.step(message,.warning); note(message)}
        guard !desktopSending.values.contains(where:{$0.channel == .accessibility}) else {
            failed(L10n.text(.conversation,"desktopAccessibility.busy")); return
        }
        guard DesktopAccessibility.requestPermission() else {
            failed(L10n.text(.conversation,"desktopAccessibility.permission")); return
        }
        desktopSending[key] = PendingSend(id:request,trace:trace,channel:.accessibility,locatingComposer:true)
        note(L10n.text(.conversation,"desktopAccessibility.locating"))
        let isCurrent = { [weak self,weak conversation] in
            guard let self,let conversation else {return false}
            return self.isCurrent(conversation,thread:thread,request:request)
        }
        var awaitingOpen = true
        DispatchQueue.main.asyncAfter(deadline:.now()+coldTotalTimeout) { [weak self] in
            guard awaitingOpen,isCurrent(),let self else {return}
            self.desktopSending.removeValue(forKey:key)
            failed(L10n.text(.conversation,"desktopAccessibility.navigation"))
        }
        CodexConnection.openReplyDestination(thread,isCurrent:isCurrent) { [weak self] result in
            awaitingOpen = false
            guard let self,isCurrent() else {return}
            switch result {
            case .failure(let error):
                self.desktopSending.removeValue(forKey:key); trace?.step(TerminalMonitor.errorCode(error),.error); note(error.localizedDescription)
            case .success(let destination):
                trace?.step(L10n.text(.conversation,"desktopAccessibility.opened"))
                DesktopAccessibility.submit(text,thread:thread,application:destination.app,trace:trace,validate:{ pressing in
                    guard isCurrent(),self.canSend(),self.target(conversation)?.id == turn else {return false}
                    if pressing {self.desktopSending[key]?.locatingComposer = false}
                    return true
                }) { result in
                    guard isCurrent() else {return}
                    self.desktopSending.removeValue(forKey:key)
                    switch result {
                    case .success:
                        trace?.step(L10n.text(.conversation,"desktopAccessibility.pressed"),.success)
                        self.onSubmitted(key,text,entry)
                        note(L10n.text(.conversation,"desktopAccessibility.pressed"))
                    case .failure(let error):
                        if error is DesktopAccessibility.UnconfirmedPress {
                            self.unconfirmedSubmissions[key] = UnconfirmedSubmission(channel:.accessibility,request:request,text:text,entry:entry)
                            self.desktopUnconfirmed.insert(key)
                        }
                        failed(error.localizedDescription)
                    }
                }
            }
        }
    }
    private func submitQueued(_ text:String,to conversation:Conversation,entry:ChatEntry,thread:String,previousTurn:String,nextTurn:Bool) {
        let key = conversation.key, request = UUID()
        guard let threadID = UUID(uuidString:thread) else {
            desktopReplyNotes[key,default:[:]][.modern] = L10n.text(.conversation,"desktopConversationSession.submitQueued.text"); onChange(); return
        }
        let trace = TerminalMonitor.active?.begin(.desktopQueue,context:TerminalMonitor.context(key),event:L10n.text(.conversation,"desktopConversationSession.trace.event"))
        desktopSending[key] = PendingSend(id:request,trace:trace,channel:.modern,waitingForQueue:true)
        let isCurrent = { [weak self,weak conversation] in
            guard let self,let conversation else {return false}
            return self.isCurrent(conversation,thread:thread,request:request)
        }
        let submitWhenReady:(Result<DesktopQueue.Destination,Error>) -> Void = { [weak self,weak conversation] result in
            guard let self,let conversation,isCurrent() else {return}
            do {
                let destination = try result.get()
                guard !destination.app.isTerminated,self.canSend(),let current = self.target(conversation,includingWaiting:nextTurn),
                      current.id == previousTurn,nextTurn || current.mode == .start else {
                    throw PetFailure(message:L10n.text(.conversation,"desktopConversationSession.submitQueued.message"))
                }
                self.desktopSending[key]?.waitingForQueue = false
                trace?.step(L10n.text(.conversation,"desktopConversationSession.current.text"))
                self.desktopReplyNotes[key,default:[:]][.modern] = L10n.text(.conversation,"desktopConversationSession.submitQueued.text.2"); self.onChange()
                self.queueProcesses[key] = try DesktopQueue.submit(cli:destination.cli,store:destination.store,thread:threadID,text:text) { [weak self] result in
                    guard let self,isCurrent() else {return}
                    self.queueProcesses.removeValue(forKey:key)
                    self.desktopSending.removeValue(forKey:key)
                    self.applyQueueReceipt(result,to:key,thread:threadID,destination:destination,after:previousTurn,
                                           request:request,text:text,entry:entry,trace:trace)
                }
            } catch {
                self.desktopSending.removeValue(forKey:key)
                trace?.step(L10n.text(.conversation,"desktopConversationSession.labels.text")+TerminalMonitor.errorCode(error),.warning)
                self.desktopReplyNotes[key,default:[:]][.modern] = L10n.text(.conversation,"desktopConversationSession.submitQueued.text.3")+error.localizedDescription
                self.onChange()
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+coldTotalTimeout) { [weak self,weak conversation] in
            guard let self,let conversation,isCurrent(),self.preparing(key) else {return}
            self.failBeforeSend(conversation,stage:L10n.text(.conversation,"desktopConversationSession.submitQueued.text.4"),error:PetFailure(message:L10n.text(.conversation,"desktopConversationSession.submitQueued.message.2")))
        }
        let prepare = { [weak self] in
            guard let self else {return}
            self.desktopReplyNotes[key,default:[:]][.modern] = L10n.text(.conversation,"desktopConversationSession.submitQueued.text.5"); self.onChange()
            DesktopQueue.prepare(thread:thread,previousTurn:previousTurn,id:threadID,nextTurn:nextTurn,destination:self.queueDestination,
                                 isCurrent:isCurrent,completion:submitWhenReady)
        }
        if nextTurn {
            // 执行中的原会话已由桌面端持有，可在后台投递。
            prepare()
        } else {
            openForReply(conversation,thread:thread,request:request) { _ in
                trace?.step(L10n.text(.conversation,"desktopConversationSession.self.text"))
                prepare()
            }
        }
    }
    private func applyQueueReceipt(_ result:Result<UUID,DesktopQueue.SubmissionError>,to key:String,thread:UUID,destination:DesktopQueue.Destination,
                                   after previousTurn:String,request:UUID,text:String,entry:ChatEntry,trace:TerminalMonitor.Send?) {
        switch result {
        case .success(let id):
            trace?.step(L10n.text(.conversation,"desktopConversationSession.id.text")+TerminalMonitor.tag(id.uuidString),.success)
            desktopReplyNotes[key]?[.modern] = nil
            queuedAfterTurn[key] = previousTurn
            onSubmitted(key,text,entry)
            DesktopQueue.wake(thread,receipt:id,destination:destination)
        case .failure(let error):
            desktopReplyNotes[key,default:[:]][.modern] = error.localizedDescription
            if case .unconfirmed = error {
                trace?.step(L10n.text(.conversation,"desktopConversationSession.error.text"),.warning)
                unconfirmedSubmissions[key] = UnconfirmedSubmission(channel:.modern,request:request,text:text,entry:entry)
                desktopUnconfirmed.insert(key)
            } else {
                trace?.step(error.localizedDescription,.warning)
            }
        }
        onChange()
    }
    func stopQueueProcesses() {
        for task in queueProcesses.values where task.isRunning {kill(task.processIdentifier,SIGKILL)}
        queueProcesses.removeAll()
    }
    private func isCurrent(_ conversation:Conversation,thread:String,request:UUID) -> Bool {
        !isClosing() && desktopSending[conversation.key]?.id == request && conversation.threadID == thread &&
            store.conversations.contains(where:{$0 === conversation})
    }
    private func failBeforeSend(_ conversation:Conversation,stage:String,error:Error) {
        let key = conversation.key
        guard let pending = desktopSending.removeValue(forKey:key) else {return}
        coldPreparing.removeValue(forKey:key)
        pending.trace?.step(stage+"  ·  "+TerminalMonitor.errorCode(error),.error)
        if pending.channel == .legacy {
            settingsReady.remove(key); desktopSettings.removeValue(forKey:key)
            desktopModelNotes[key] = .failure(error.localizedDescription)
        }
        desktopReplyNotes[key,default:[:]][pending.channel] = L10n.text(.conversation,"desktopConversationSession.failBeforeSend.text")+error.localizedDescription; onChange()
    }
    private func prepareColdReply(_ text:String,to conversation:Conversation,entry:ChatEntry,thread:String,
                                  target:(id:String,mode:DesktopReply.Mode,start:Date),request:UUID) {
        guard isCurrent(conversation,thread:thread,request:request) else {return}
        let key = conversation.key
        desktopModelRequests.removeValue(forKey:key)
        desktopSettings.removeValue(forKey:key); settingsReady.remove(key)
        coldPreparing[key] = ColdPreparation(request:request,thread:thread,deadline:Date().addingTimeInterval(coldTotalTimeout)) { [weak self,weak conversation] connection in
            guard let self,let conversation else {return}
            self.sendReply(text,to:conversation,entry:entry,thread:thread,target:target,request:request,recovery:.none,deadline:Date().addingTimeInterval(20),prepared:connection)
        }
        desktopSending[key]?.trace?.step(L10n.text(.conversation,"desktopConversationSession.conversation.text"))
        desktopReplyNotes[key,default:[:]][.legacy] = L10n.text(.conversation,"desktopConversationSession.prepareColdReply.text"); onChange()
        for offset in coldReopenOffsets {
            DispatchQueue.main.asyncAfter(deadline:.now()+offset) { [weak self,weak conversation] in
                guard let self,let conversation,let pending = self.coldPreparing[key],
                      pending.request == request,pending.deadline > Date(),
                      !self.settingsReady.contains(key),
                      self.isCurrent(conversation,thread:thread,request:request) else {return}
                self.reopenThreadForReply(thread) { [weak self,weak conversation] in
                    guard let self,let conversation,self.coldPreparing[key]?.request == request else {return false}
                    return self.isCurrent(conversation,thread:thread,request:request)
                }
            }
        }
        probeColdReply(conversation,request:request)
    }
    private func probeColdReply(_ conversation:Conversation,request:UUID) {
        let key = conversation.key
        guard let pending = coldPreparing[key],pending.request == request,
              isCurrent(conversation,thread:pending.thread,request:request) else {return}
        let remaining = pending.deadline.timeIntervalSinceNow
        guard remaining > 0 else {
            failBeforeSend(conversation,stage:L10n.text(.conversation,"desktopConversationSession.submitQueued.text.4"),error:PetFailure(message:L10n.text(.conversation,"desktopConversationSession.probeColdReply.message"))); return
        }
        let timeout = max(2,min(8,Int(ceil(remaining))))
        let discovery = min(coldDiscoveryTimeout,remaining)
        DesktopReply.prepareConnection(thread:pending.thread,timeout:timeout,discoveryTimeout:discovery,wakeOnOwnerBroadcast:true,qos:.userInitiated) { [weak self,weak conversation] result in
            guard let self,let conversation,let current = self.coldPreparing[key],
                  current.request == request,self.isCurrent(conversation,thread:current.thread,request:request) else {return}
            switch result {
            case .success(let connection):
                self.coldPreparing.removeValue(forKey:key)
                self.desktopSettings[key] = connection.settings
                self.desktopModelNotes.removeValue(forKey:key)
                self.settingsReady.insert(key)
                self.desktopModelChecked[key] = Date()
                guard current.deadline > Date() else {
                    self.failBeforeSend(conversation,stage:L10n.text(.conversation,"desktopConversationSession.submitQueued.text.4"),error:PetFailure(message:L10n.text(.conversation,"desktopConversationSession.probeColdReply.message"))); return
                }
                self.onChange()
                current.send(connection)
            case .failure(let error):
                self.desktopSettings.removeValue(forKey:key)
                self.settingsReady.remove(key)
                if DesktopReply.connectionPending(error),current.deadline.timeIntervalSinceNow > self.coldRetryInterval {
                    self.desktopModelNotes[key] = .connecting
                    self.onChange()
                    DispatchQueue.main.asyncAfter(deadline:.now()+self.coldRetryInterval) { [weak self,weak conversation] in
                        guard let self,let conversation else {return}
                        self.probeColdReply(conversation,request:request)
                    }
                } else if DesktopReply.connectionPending(error) {
                    self.failBeforeSend(conversation,stage:L10n.text(.conversation,"desktopConversationSession.submitQueued.text.4"),error:PetFailure(message:L10n.text(.conversation,"desktopConversationSession.probeColdReply.message")+error.localizedDescription))
                } else {
                    self.failBeforeSend(conversation,stage:L10n.text(.conversation,"desktopConversationSession.probeColdReply.text"),error:error)
                }
            }
        }
    }
    private func openForReply(_ conversation:Conversation,thread:String,request:UUID,completion:@escaping (Bool) -> Void) {
        guard isCurrent(conversation,thread:thread,request:request) else {return}
        let key = conversation.key
        guard let pending = desktopSending[key] else {return}
        pending.trace?.step(L10n.text(.conversation,"desktopConversationSession.key.text"))
        desktopReplyNotes[key,default:[:]][pending.channel] = L10n.text(.conversation,"desktopConversationSession.openForReply.text"); onChange()
        openThreadForReply(thread,{ [weak self,weak conversation] in
            guard let self,let conversation else {return false}
            return self.isCurrent(conversation,thread:thread,request:request)
        }) { [weak self,weak conversation] result in
            guard let self,let conversation,self.isCurrent(conversation,thread:thread,request:request) else {return}
            switch result {
            case .success(let launched):completion(launched)
            case .failure(let error):self.failBeforeSend(conversation,stage:L10n.text(.conversation,"desktopConversationSession.failure"),error:error)
            }
        }
    }
    private func sendReply(_ text:String,to conversation:Conversation,entry:ChatEntry,thread:String,
                           target:(id:String,mode:DesktopReply.Mode,start:Date),request:UUID,recovery:NavigationRecovery,deadline:Date,prepared:DesktopReply.PreparedConnection? = nil) {
        guard isCurrent(conversation,thread:thread,request:request) else {return}
        guard canSend(),let latest = self.target(conversation),latest.id == target.id,latest.mode == target.mode else {
            failBeforeSend(conversation,stage:L10n.text(.conversation,"desktopConversationSession.sendReply.text"),error:PetFailure(message:L10n.text(.conversation,"desktopConversationSession.sendReply.message"))); return
        }
        let key = conversation.key, started = Date()
        desktopReplyNotes[key,default:[:]][.legacy] = L10n.text(.conversation,"desktopConversationSession.sendReply.text.2"); onChange()
        DesktopReply.submit(thread:thread,previousTurn:target.id,cwd:conversation.cwd,text:text,mode:target.mode,connectionDeadline:deadline,prepared:prepared,onConnected:{ [weak self,weak conversation] in
            guard let self,let conversation,self.isCurrent(conversation,thread:thread,request:request) else {return}
            self.desktopSending[key]?.trace?.step(target.mode == .steer ? L10n.text(.conversation,"desktopConversationSession.conversation.text.2") : L10n.text(.conversation,"desktopConversationSession.conversation.text.3"))
            self.desktopReplyNotes[key,default:[:]][.legacy] = L10n.text(.conversation,"desktopConversationSession.sendReply.text.3"); self.onChange()
        }) { [weak self,weak conversation] result in
            guard let self,let conversation,self.isCurrent(conversation,thread:thread,request:request) else {return}
            // 只重试未提交消息的连接阶段；真正发送后的任何错误均不进入此分支。
            if case .failure(let error) = result,error is DesktopReply.ConnectionPending {
                if recovery != .none {
                    self.openForReply(conversation,thread:thread,request:request) { [weak self,weak conversation] launched in
                        guard let self,let conversation else {return}
                        if launched {self.prepareColdReply(text,to:conversation,entry:entry,thread:thread,target:target,request:request)}
                        else {self.sendReply(text,to:conversation,entry:entry,thread:thread,target:target,request:request,recovery:.none,deadline:Date().addingTimeInterval(20))}
                    }
                } else if deadline.timeIntervalSinceNow > 0.25 {
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.25) { [weak self,weak conversation] in
                        guard let self,let conversation else {return}
                        self.sendReply(text,to:conversation,entry:entry,thread:thread,target:target,request:request,recovery:.none,deadline:deadline)
                    }
                } else {
                    self.failBeforeSend(conversation,stage:L10n.text(.conversation,"desktopConversationSession.sendReply.text.4"),error:PetFailure(message:L10n.text(.conversation,"desktopConversationSession.sendReply.message.2")+error.localizedDescription))
                }
                return
            }
            let trace = self.desktopSending.removeValue(forKey:key)?.trace
            switch result {
            case .success(let receipt):
                trace?.step(L10n.text(.conversation,"desktopConversationSession.receipt.text")+TerminalMonitor.tag(receipt.turnID),.success)
                // 观察器与发送回执均以真实 turn ID 合并，避免生成两条记录。
                if let turn = conversation.turns.first(where:{$0.id == receipt.turnID}) {
                    turn.lastMessageAt = started
                    if target.mode == .steer {turn.input += (turn.input.isEmpty ? "" : "\n\n")+L10n.text(.conversation,"desktopConversationSession.sendReply.text.5")+text}
                    else {turn.input = text}
                }
                else {
                    let turn = Turn(); turn.id = receipt.turnID; turn.input = text; turn.owned = false
                    turn.date = target.mode == .steer ? target.start : started; turn.status = receipt.status; turn.lastMessageAt = started; conversation.turns.append(turn)
                }
                self.onSubmitted(key,text,entry)
                self.desktopReplyNotes[key]?[.legacy] = nil
                if case .awaitingFirstSend? = self.desktopModelNotes[key] {self.refreshSettings(conversation,force:true)}
                self.onPersist()
            case .failure(let error):
                if let unconfirmed = error as? DesktopReply.Unconfirmed {
                    trace?.step(L10n.text(.conversation,"desktopConversationSession.unconfirmed.text")+TerminalMonitor.errorCode(unconfirmed.underlying),.warning)
                    self.desktopUnconfirmed.insert(key)
                } else {
                    trace?.step(L10n.text(.conversation,"desktopConversationSession.unconfirmed.text.2")+TerminalMonitor.errorCode(error),.error)
                }
                self.desktopReplyNotes[key,default:[:]][.legacy] = error.localizedDescription
                // 回执只更新原会话状态。用户已切换或关闭窗口时不弹模态框、激活应用。
                self.onChange()
            }
        }
    }
    func checkDelivery(_ conversation:Conversation,parent:NSWindow) {
        let key = conversation.key
        guard desktopUnconfirmed.contains(key) else {return}
        CodexConnection.openConversation(conversation.threadID)
        let alert = NSAlert(); alert.messageText = L10n.text(.conversation,"desktopConversationSession.checkDelivery.messageText")
        if let submission = unconfirmedSubmissions[key] {
            alert.messageText = L10n.text(.conversation,"desktopConversationSession.checkDelivery.messageText.2")
            alert.informativeText = L10n.text(.conversation,"desktopConversationSession.checkDelivery.informativeText")
            alert.addButton(withTitle:L10n.text(.conversation,"desktopConversationSession.checkDelivery.button"))
            alert.addButton(withTitle:L10n.text(.conversation,"desktopConversationSession.checkDelivery.button.2"))
            alert.addButton(withTitle:L10n.text(.conversation,submission.channel == .accessibility ? "desktopConversationSession.checkDelivery.button.4" : "desktopConversationSession.checkDelivery.button.3"))
            alert.applyAccent()
            alert.beginSheetModal(for:parent) { [weak self] response in
                guard let self,self.unconfirmedSubmissions[key]?.request == submission.request,
                      self.store.conversations.contains(where:{$0 === conversation}),
                      response == .alertSecondButtonReturn || response == .alertThirdButtonReturn else {return}
                self.unconfirmedSubmissions.removeValue(forKey:key)
                self.desktopUnconfirmed.remove(key); self.desktopReplyNotes[key]?[submission.channel] = nil
                if response == .alertSecondButtonReturn {self.onSubmitted(key,submission.text,submission.entry)}
                self.onChange()
            }
            return
        }
        alert.informativeText = L10n.format(.conversation,"desktopConversationSession.checkDelivery.informativeText.2",String(describing:conversation.title))
        alert.addButton(withTitle:L10n.text(.conversation,"desktopConversationSession.checkDelivery.button")); alert.addButton(withTitle:L10n.text(.conversation,"desktopConversationSession.checkDelivery.button.4")); alert.applyAccent()
        alert.beginSheetModal(for:parent) { [weak self] response in
            guard response == .alertSecondButtonReturn,let self,self.store.conversations.contains(where:{$0 === conversation}) else {return}
            self.desktopUnconfirmed.remove(key); self.desktopReplyNotes[key]?[.legacy] = nil; self.onChange()
        }
    }
}
