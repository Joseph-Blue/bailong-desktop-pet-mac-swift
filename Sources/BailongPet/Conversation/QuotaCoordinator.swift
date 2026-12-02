import AppKit

final class QuotaCoordinator {
    private struct CachedQuota {
        let snapshot:QuotaQuery.Snapshot
        let connectionGeneration:Int

        func isFresh(seconds:TimeInterval,now:Date = Date()) -> Bool {
            let age = now.timeIntervalSince(snapshot.fetchedAt)
            guard age >= 0,age < seconds else {return false}
            let value = snapshot.value
            let map = value["rateLimitsByLimitId"] as? [String:[String:Any]] ?? [:]
            let buckets = map.isEmpty ? (value["rateLimits"] as? [String:Any]).map {[$0]} ?? [] : Array(map.values)
            let resets = buckets.flatMap {bucket in
                ["primary","secondary","individualLimit"].compactMap {key in
                    QuotaPresentation.number((bucket[key] as? [String:Any])?["resetsAt"])
                }
            }
            let expirations = QuotaResetCards(value).expirations.compactMap {expiration -> Double? in
                if case .date(let date) = expiration {return date.timeIntervalSince1970}
                return nil
            }
            return (resets+expirations).allSatisfy {$0 > now.timeIntervalSince1970}
        }
    }
    private let pet:PetController, connection:CodexConnection
    private let directory:() -> String?
    private let isClosing:() -> Bool
    private let localUsage = LocalDailyTokenReader()
    private lazy var monitor: QuotaMonitor = {
        let monitor = QuotaMonitor(pet:pet)
        monitor.onRefresh = { [weak self] in self?.startQuery(background:true) }
        return monitor
    }()
    private var configured = false
    private var requestDirectory: String?
    private var wantsDetails = false
    private var readUsageForDetails = false
    private var lastConnection: Int?
    private var lastAccount: NSDictionary?
    private var requiresLiveRead = false
    private var providerConfirmed = false
    private var quotaSerial = 0, quotaRequestInFlight = false
    private var quotaAccount:[String:Any]?
    private var apiProvider:APIProviderIdentity?
    private var quotaValue:Result<[String:Any],Error>?
    private var dailyUsage = DailyTokenUsage.loading
    private var presented = false, localUsageRequested = false
    private var cachedQuota:CachedQuota?
    private var cachedAPIProviderUsage:APIProviderUsageCache?
    private var cachedAt:Date?
    private var cacheGeneration = 0
    private var preferencesObserver:NSObjectProtocol?
    init(pet:PetController,connection:CodexConnection,directory:@escaping () -> String?,isClosing:@escaping () -> Bool) {
        self.pet = pet; self.connection = connection; self.directory = directory; self.isClosing = isClosing
        preferencesObserver = NotificationCenter.default.addObserver(forName:PetPreferences.didChange,object:pet.preferences,queue:.main) { [weak self] note in
            let keys = note.userInfo?["keys"] as? [String] ?? []
            guard let self else { return }
            if !Set(keys).isDisjoint(with:["quotaPolling","quotaPollMinutes","quotaRing"]) {
                self.configureMonitor(settingsChanged:true)
            }
            guard keys.contains("quotaCacheEnabled") || keys.contains("quotaCacheSeconds") else { return }
            self.cachedQuota = nil; self.cachedAPIProviderUsage = nil; self.cacheGeneration += 1
        }
    }
    deinit {
        if let preferencesObserver {NotificationCenter.default.removeObserver(preferencesObserver)}
    }
    func configureMonitor(identityChanged: Bool = false, settingsChanged: Bool = false) {
        guard !isClosing() else { return }
        let current = directory()
        let changed = current != requestDirectory || identityChanged
        guard changed || settingsChanged || !configured else { return }
        configured = true
        if changed {
            requestDirectory = current
            quotaSerial += 1
            quotaRequestInFlight = false
            cachedQuota = nil
            cachedAPIProviderUsage = nil
            lastAccount = nil
            cacheGeneration += 1
        }
        monitor.configure(workspace:current, identityChanged:identityChanged)
        if changed && pet.quotaActive && pet.bubble.visible && pet.bubble.kind.hasPrefix("quota") {
            dailyUsage = .loading
            startQuery(background:true)
        }
    }

    func cancel() {
        monitor.stop()
        quotaSerial += 1
        quotaRequestInFlight = false
        if pet.quotaActive && pet.bubble.kind.hasPrefix("quota") {pet.bubble.hide()}
        pet.quotaActive = false
    }

    func query(forceRefresh: Bool = false) {
        configureMonitor()
        monitor.retryIfNeeded(workspace:directory())
        if quotaRequestInFlight && wantsDetails && pet.quotaActive && pet.bubble.visible && pet.bubble.kind == "quotaLoading" { return }
        wantsDetails = true
        readUsageForDetails = true
        dailyUsage = .loading
        pet.quotaActive = true
        presented = false
        if !pet.isDocked && !pet.isThrowing {pet.play(pet.catalog.quotaAnimation,"quota")}
        pet.say(pet.preferences.statusLine("quotaLoadingTemplate"),kind:"quotaLoading",personalizeTitle:false,userRequested:true)
        if !quotaRequestInFlight { startQuery(background:false, forceRefresh:forceRefresh) }
    }

    private func startQuery(background: Bool, forceRefresh: Bool = false) {
        guard !isClosing() else { return }
        if quotaRequestInFlight {
            if background { requiresLiveRead = true }
            return
        }
        requiresLiveRead = background || forceRefresh
        providerConfirmed = false
        if background {
            wantsDetails = pet.quotaActive && pet.bubble.visible && pet.bubble.kind.hasPrefix("quota")
            presented = wantsDetails && pet.bubble.kind == "quota"
            readUsageForDetails = wantsDetails && (!presented || dailyUsage.isLoading)
        }
        quotaRequestInFlight = true
        quotaSerial += 1
        let serial = quotaSerial
        let previousProvider = apiProvider
        quotaAccount = nil; apiProvider = nil; quotaValue = nil; cachedAt = nil
        localUsageRequested = false
        if !background { dailyUsage = .loading }
        let generation = cacheGeneration
        connection.connect { [weak self] error in
            guard let self, serial == self.quotaSerial, !self.isClosing() else { return }
            if let error { self.finishFailure(serial,error); return }
            let connectionID = self.connection.connectionGeneration
            if let previous = self.lastConnection, previous != connectionID {
                self.monitor.configure(workspace:self.directory(),identityChanged:true,requestRefresh:false)
            }
            self.lastConnection = connectionID
            var params: [String:Any] = ["includeLayers":false]
            if let cwd = self.requestDirectory, !cwd.isEmpty { params["cwd"] = cwd }
            self.connection.call("config/read",params) { result in
                guard serial == self.quotaSerial, !self.isClosing() else { return }
                if case .success(let value) = result { self.providerConfirmed = value["config"] is [String:Any] }
                if !self.providerConfirmed {
                    let error: Error
                    if case .failure(let cause) = result { error = cause }
                    else { error = PetFailure(message:"未读到工作区供应商配置") }
                    if background { self.finishFailure(serial,error); return }
                    self.monitor.unavailable(error.localizedDescription)
                }
                if case .success(let value) = result, let config = value["config"] as? [String:Any],
                   let provider = APIProviderDirectory.thirdParty(in:config) {
                    self.apiProvider = provider
                    if previousProvider != provider && self.wantsDetails {
                        self.dailyUsage = .loading
                        self.readUsageForDetails = true
                    }
                    self.cachedQuota = nil
                    self.monitor.provider(provider)
                    if !self.requiresLiveRead, let usage = self.cachedAPIProviderUsage?.reusable(
                        provider:provider,generation:generation,enabled:self.pet.preferences.bool("quotaCacheEnabled"),
                        seconds:self.pet.preferences.number("quotaCacheSeconds")) {
                        self.dailyUsage = usage
                        self.cachedAt = self.cachedAPIProviderUsage?.fetchedAt
                        self.quotaResult(serial,.success([:]),loadUsage:false)
                    } else {self.quotaResult(serial,.success([:]),loadUsage:self.readUsageForDetails)}
                } else if !self.requiresLiveRead, let cached = self.freshCache() {
                    self.connection.call("account/read",["refreshToken":false]) { result in
                        guard serial == self.quotaSerial, !self.isClosing() else {return}
                        switch result {
                        case .failure(let error): self.finishFailure(serial,error)
                        case .success(let response):
                            if !self.requiresLiveRead, generation == self.cacheGeneration, self.freshCache() != nil,
                               let account = response["account"] as? [String:Any], let previous = cached.snapshot.account,
                               NSDictionary(dictionary:previous).isEqual(to:account) {
                                self.quotaAccount = account
                                if self.providerConfirmed { self.monitor.record(cached.snapshot) }
                                self.cachedAt = cached.snapshot.fetchedAt
                                self.quotaResult(serial,.success(cached.snapshot.value))
                            } else {self.requestQuota(serial,cacheGeneration:generation)}
                        }
                    }
                } else {
                    if previousProvider != nil && self.wantsDetails {
                        self.dailyUsage = .loading
                        self.readUsageForDetails = true
                    }
                    self.requestQuota(serial,cacheGeneration:generation)
                }
            }
        }
    }

    private func finishFailure(_ serial: Int, _ error: Error) {
        cachedQuota = nil
        monitor.unavailable(error.localizedDescription)
        quotaResult(serial,.failure(error),loadUsage:readUsageForDetails)
    }
    private func freshCache() -> CachedQuota? {
        guard pet.preferences.bool("quotaCacheEnabled"),let cachedQuota,connection.isConnected,
              cachedQuota.connectionGeneration == connection.connectionGeneration,
              cachedQuota.isFresh(seconds:pet.preferences.number("quotaCacheSeconds")) else {
            cachedQuota = nil; return nil
        }
        return cachedQuota
    }
    private func requestQuota(_ serial:Int,cacheGeneration:Int) {
        cachedQuota = nil
        let connectionGeneration = connection.connectionGeneration
        let query = QuotaQuery { [weak self] result in
            guard let self,serial == self.quotaSerial,!self.isClosing() else {return}
            switch result {
            case .success(let snapshot):
                if self.providerConfirmed { self.monitor.record(snapshot) }
                self.quotaAccount = snapshot.account
                if self.apiProvider == nil,self.pet.preferences.bool("quotaCacheEnabled"),cacheGeneration == self.cacheGeneration,
                   connectionGeneration == self.connection.connectionGeneration,snapshot.account != nil {
                    self.cachedQuota = CachedQuota(snapshot:snapshot,connectionGeneration:connectionGeneration)
                }
                self.quotaResult(serial,.success(snapshot.value),loadUsage:self.readUsageForDetails)
            case .failure(let error):self.finishFailure(serial,error)
            }
        }
        query.start { [connection] method,params,reply in
            connection.call(method,params) { [weak self] response in
                guard let self, self.quotaSerial == serial, !self.isClosing() else { return }
                if method == "account/read", case .success(let value) = response {
                    let account = value["account"] as? NSDictionary
                    if let previous = self.lastAccount, previous != account {
                        self.monitor.configure(workspace:self.directory(),identityChanged:true,requestRefresh:false)
                        if case .failure(let error) = self.quotaValue { self.monitor.unavailable(error.localizedDescription) }
                    }
                    self.lastAccount = account
                }
                reply(response)
            }
        }
    }
    func quotaResult(_ serial: Int, _ result: Result<[String:Any],Error>,loadUsage:Bool = true) {
        guard serial == quotaSerial && !isClosing() else{return}
        quotaRequestInFlight = false
        quotaValue = result
        guard wantsDetails, pet.quotaActive, pet.bubble.visible, pet.bubble.kind.hasPrefix("quota") else {return}
        render(serial)
        guard loadUsage else {localUsageRequested = true; return}
        guard !localUsageRequested else {return}
        localUsageRequested = true
        // 先排版额度与账号信息，下一次主队列调度再启动本机日志读取。
        DispatchQueue.main.async { [weak self] in
            guard let self,serial == self.quotaSerial,self.pet.quotaActive,!self.isClosing(),
                  self.pet.bubble.visible,self.pet.bubble.kind == "quota" else {return}
            let provider = self.apiProvider
            self.localUsage.query(provider:provider?.id) { [weak self] usage in
                guard let self,serial == self.quotaSerial,self.pet.quotaActive,!self.isClosing() else {return}
                self.dailyUsage = usage
                if let provider,self.pet.preferences.bool("quotaCacheEnabled"),usage.usage != nil {
                    self.cachedAPIProviderUsage = APIProviderUsageCache(provider:provider,usage:usage,
                        fetchedAt:Date(),generation:self.cacheGeneration)
                }
                self.render(serial)
            }
        }
    }
    private func render(_ serial:Int) {
        guard serial == quotaSerial,pet.quotaActive,!isClosing(),let result = quotaValue else {return}
        // 同次回执只更新仍在显示的额度页，不重开已关闭或被替换的气泡。
        if presented && (!pet.bubble.visible || pet.bubble.kind != "quota") {return}
        var overview:QuotaOverview
        var failure:AppFailure?
        if let apiProvider {
            overview = QuotaPresentation.api(apiProvider,usage:dailyUsage)
        } else {
            switch result {
            case .success(let value):overview = QuotaPresentation.overview(value,account:quotaAccount)
            case .failure(let error):
                overview = QuotaPresentation.unavailable(account:quotaAccount)
                failure = AppFailure.codex(error.localizedDescription)
            }
        }
        if apiProvider == nil {
            overview.rows.append(QuotaRow(title:L10n.text(.usage,"quotaCoordinator.render.title"),value:dailyUsage.value,detail:dailyUsage.detail,remaining:nil,retry:dailyUsage.failed,wrapsValue:true,loading:dailyUsage.isLoading,usage:dailyUsage.usage,subtitle:L10n.text(.usage,"quotaCoordinator.render.subtitle")))
        }
        if pet.bubble.kind != "quota" {pet.say(L10n.text(.usage,"quotaCoordinator.render.text"),body:" ",kind:"quota")}
        let preserveScroll = presented
        presented = true
        pet.bubble.quotaRows(overview,scale:Double(pet.bubblePercent)/100,failure:failure,cachedAt:cachedAt,retry:{ [weak self] in self?.query(forceRefresh:true) },preserveScroll:preserveScroll)
        pet.placeBubble()
    }
}
