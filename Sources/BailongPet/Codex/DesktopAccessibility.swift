import AppKit
import ApplicationServices

/// 只在用户主动发送时操作刚刚打开的桌面端。所有 AX 往返在工作队列执行。
enum DesktopAccessibility {
    struct UnconfirmedPress:LocalizedError {
        var errorDescription:String? {message("unconfirmed")}
    }

    private static let queue = DispatchQueue(label:"BailongPet.Codex.Accessibility",qos:.userInitiated)
    private static func message(_ key:String) -> String {L10n.text(.conversation,"desktopAccessibility."+key)}
    private static func failure(_ key:String) -> PetFailure {PetFailure(message:message(key))}

    static func requestPermission() -> Bool {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary)
    }

    static func submit(_ text:String,thread:String,application:NSRunningApplication,
                       trace:TerminalMonitor.Send?,validate:@escaping (Bool) -> Bool,
                       completion:@escaping (Result<Void,Error>) -> Void) {
        queue.async {
            let result = Result {
                let app = AXUIElementCreateApplication(application.processIdentifier)
                AXUIElementSetMessagingTimeout(app,1)
                // Electron 支持显式启用 AX 树，已有原生 AX 树的宿主可直接读取。
                var canEnable = DarwinBoolean(false)
                let manual = "AXManualAccessibility" as CFString
                if AXUIElementIsAttributeSettable(app,manual,&canEnable) == .success && canEnable.boolValue {
                    guard AXUIElementSetAttributeValue(app,manual,kCFBooleanTrue) == .success else {throw failure("tree")}
                }
                func log(_ event:String) {
                    if let trace {DispatchQueue.main.async {trace.step(event)}}
                }
                func validateRequest(pressing:Bool = false) throws {
                    guard DispatchQueue.main.sync(execute:{validate(pressing)}) else {throw failure("changed")}
                }
                let pid = application.processIdentifier
                func isFrontmost() -> Bool {
                    DispatchQueue.main.sync {NSWorkspace.shared.frontmostApplication?.processIdentifier == pid}
                }
                // UUID 已足够时无需依赖名称或查询桌面历史。
                lazy var desktopName = Result {try DesktopHistoryReader.uniqueDesktopName(thread)}
                let name = {try desktopName.get()}
                let deadline = ProcessInfo.processInfo.systemUptime + 12
                var target:(window:AXUIElement,page:AXUIElement,editor:AXUIElement)?
                var missing = "navigation", detail = "", previousDetail = ""
                while ProcessInfo.processInfo.systemUptime < deadline {
                    try validateRequest()
                    if application.isTerminated {throw failure("navigation")}
                    let front = isFrontmost()
                    let window = element(app,kAXFocusedWindowAttribute)
                    let focused = element(app,kAXFocusedUIElementAttribute)
                    missing = front ? "navigation" : "foreground"
                    detail = "front=\(front) · AXFocusedWindow=\(window != nil) · AXFocusedUIElement=\(focused.flatMap {attribute($0,kAXRoleAttribute) as? String} ?? "—")"
                    if let window {
                        var evidence = ""
                        if let match = try currentPage(window,thread:thread,focused:focused,name:name,evidence:&evidence) {
                            if front,let editor = match.editor {
                                log(message("matched")+" · "+match.source)
                                target = (window,match.page,editor); break
                            }
                            if front {missing = "editor"}
                        }
                        detail += " · "+evidence
                    }
                    if detail != previousDetail {log(detail); previousDetail = detail}
                    Thread.sleep(forTimeInterval:0.25)
                }
                guard let target else {throw failure(missing)}
                log(message("editorFound"))
                func checkTarget() throws {
                    try validateRequest()
                    var evidence = ""
                    guard isFrontmost(),let window = element(app,kAXFocusedWindowAttribute),
                          CFEqual(window,target.window),let match = try currentPage(window,thread:thread,
                            focused:element(app,kAXFocusedUIElementAttribute),name:name,evidence:&evidence),
                          CFEqual(match.page,target.page),let editor = match.editor,CFEqual(editor,target.editor)
                    else {throw failure("changed")}
                }
                try checkTarget()
                guard let original = attribute(target.editor,kAXValueAttribute) as? String else {throw failure("read")}
                guard original.isEmpty else {throw failure("draft")}
                // 空正文但已有附件等可提交内容时，主按钮已经可用。
                if let originalButton = try primaryButton(for:target.editor,page:target.page),
                   submitLabel(originalButton) != nil {throw failure("draft")}
                func hasEditorFocus() -> Bool {
                    focusedComposer(element(app,kAXFocusedUIElementAttribute),in:target.page).map {CFEqual($0,target.editor)} == true
                }
                if !hasEditorFocus() {
                    let focus = AXUIElementSetAttributeValue(target.editor,kAXFocusedAttribute as CFString,kCFBooleanTrue)
                    guard focus == .success else {throw failure("focus")}
                }
                try checkTarget()
                guard hasEditorFocus(),
                      attribute(target.editor,kAXValueAttribute) as? String == "" else {throw failure("changed")}
                let writable = [kAXSelectedTextAttribute,kAXValueAttribute].first { name in
                    var settable = DarwinBoolean(false)
                    return AXUIElementIsAttributeSettable(target.editor,name as CFString,&settable) == .success && settable.boolValue
                }
                guard let writable else {throw failure("write")}
                let write = AXUIElementSetAttributeValue(target.editor,writable as CFString,text as CFString)
                log("\(writable) · AXError=\(write.rawValue)")
                guard write == .success else {throw failure("write")}
                log(message("filled"))
                let buttonDeadline = ProcessInfo.processInfo.systemUptime + 3
                var readBack = false
                repeat {
                    try checkTarget()
                    guard let value = attribute(target.editor,kAXValueAttribute) as? String else {throw failure("read")}
                    if value == text {
                        readBack = true
                        if let button = try primaryButton(for:target.editor,page:target.page),let name = submitLabel(button) {
                            try checkTarget()
                            guard hasEditorFocus(),attribute(target.editor,kAXValueAttribute) as? String == text,
                                  submitLabel(button) == name else {throw failure("changed")}
                            try validateRequest(pressing:true)
                            log(L10n.format(.conversation,"desktopAccessibility.buttonFound",name))
                            let press = AXUIElementPerformAction(button,kAXPressAction as CFString)
                            if press == .cannotComplete {throw UnconfirmedPress()}
                            guard press == .success else {
                                throw PetFailure(message:L10n.format(.conversation,"desktopAccessibility.pressError",String(press.rawValue)))
                            }
                            return
                        }
                    } else if !value.isEmpty || readBack {throw failure("changed")}
                    Thread.sleep(forTimeInterval:0.15)
                } while ProcessInfo.processInfo.systemUptime < buttonDeadline
                throw failure(readBack ? "button" : "readback")
            }
            DispatchQueue.main.async {completion(result)}
        }
    }

    private static func attribute(_ node:AXUIElement,_ name:String) -> CFTypeRef? {
        var value:CFTypeRef?
        guard AXUIElementCopyAttributeValue(node,name as CFString,&value) == .success else {return nil}
        return value
    }
    private static func element(_ node:AXUIElement,_ name:String) -> AXUIElement? {
        guard let value = attribute(node,name),CFGetTypeID(value) == AXUIElementGetTypeID() else {return nil}
        return (value as! AXUIElement)
    }
    private static func search(_ node:AXUIElement,_ key:String,limit:Int = 100,text:String? = nil) -> [AXUIElement]? {
        var result:CFTypeRef?
        var query:[String:Any] = ["AXSearchKey":key,"AXResultsLimit":limit,"AXDirection":"AXDirectionNext"]
        if let text {query["AXSearchText"] = text}
        let status = AXUIElementCopyParameterizedAttributeValue(node,"AXUIElementsForSearchPredicate" as CFString,query as CFDictionary,&result)
        guard status == .success,let hits = result as? [AXUIElement],hits.count < limit else {return nil}
        return hits
    }
    // 嵌入的网页、浏览器预览和其他窗口各自拥有独立的 AXWebArea。
    private static func belongs(_ node:AXUIElement,to page:AXUIElement) -> Bool {
        var current:AXUIElement? = node
        while let parent = current {
            if CFEqual(parent,page) {return true}
            if attribute(parent,kAXRoleAttribute) as? String == "AXWebArea" {return false}
            current = element(parent,kAXParentAttribute)
        }
        return false
    }
    private static func currentPage(_ window:AXUIElement,thread:String,focused:AXUIElement?,name:() throws -> String?,
                                    evidence:inout String) throws -> (page:AXUIElement,source:String,editor:AXUIElement?)? {
        var pending = [window], found = [(AXUIElement,String,AXUIElement?)](), pages = [String]()
        var visited = 0
        while let node = pending.popLast() {
            visited += 1
            guard visited <= 200 else {evidence = "AXWindow scan limit"; return nil}
            if attribute(node,kAXRoleAttribute) as? String == "AXWebArea" {
                guard let url = address(node),url.scheme == "app",url.host == "-" else {
                    pages.append("AXURL outside Codex"); continue
                }
                let activeEditor = focusedComposer(focused,in:node)
                let editor = activeEditor ?? composer(in:node)
                var reason = ""
                if let source = try identitySource(node,url:url,window:window,thread:thread,editor:editor,name:name,evidence:&reason) {
                    found.append((node,source,editor)); reason = source
                }
                pages.append(reason+" · composer="+(activeEditor != nil ? "focused" : editor != nil ? "unique" : "unresolved"))
            } else {
                pending += attribute(node,kAXChildrenAttribute) as? [AXUIElement] ?? []
            }
        }
        evidence = "AXWebArea=\(pages.count) ["+pages.joined(separator:", ")+"]"
        return found.count == 1 ? found.first : nil
    }
    private static func address(_ node:AXUIElement,_ key:String = kAXURLAttribute) -> URL? {
        let value = attribute(node,key)
        if let url = value as? URL {return url}
        return (value as? String).flatMap(URL.init(string:))
    }
    private static func route(_ url:URL) -> UUID? {
        if url.scheme == "codex",url.host == "threads",url.pathComponents.count == 2 {return UUID(uuidString:url.lastPathComponent)}
        guard url.scheme == "app",url.host == "-" else {return nil}
        let path = url.fragment.flatMap {$0.hasPrefix("/") ? $0 : nil} ?? url.path
        let fields = path.split(separator:"/")
        guard fields.count == 2,fields[0] == "local" else {return nil}
        return UUID(uuidString:String(fields[1]))
    }
    private static func identitySource(_ page:AXUIElement,url:URL,window:AXUIElement,thread:String,editor:AXUIElement?,
                                       name:() throws -> String?,evidence:inout String) throws -> String? {
        guard let wanted = UUID(uuidString:thread) else {evidence = "invalid thread ID"; return nil}
        if let id = route(url) {evidence = "AXURL other thread"; return id == wanted ? "AXURL" : nil}
        guard ["","/","/index.html"].contains(url.path),url.fragment?.isEmpty != false else {
            evidence = "AXURL other page"; return nil
        }
        if let document = address(window,kAXDocumentAttribute),let id = route(document) {
            evidence = "AXDocument other thread"; return id == wanted ? "AXDocument" : nil
        }
        if let editor {
            // Codex 在主聊天标签面板上按 clientThreadId 生成 DOM id。
            let prefix = "app-shell-tab-panel-fullscreen-primary:"
            var ancestor = element(editor,kAXParentAttribute)
            while let node = ancestor,!CFEqual(node,page) {
                if let id = attribute(node,"AXDOMIdentifier") as? String,id.hasPrefix(prefix) {
                    evidence = "AXDOMIdentifier other panel"
                    return UUID(uuidString:String(id.dropFirst(prefix.count))) == wanted ? "AXDOMIdentifier" : nil
                }
                ancestor = element(node,kAXParentAttribute)
            }
        }
        let isCurrentRow:(AXUIElement) -> Bool = {
            attribute($0,"AXARIACurrent") as? String == "page" && belongs($0,to:page)
        }
        let links = search(page,"AXLinkSearchKey")?.filter(isCurrentRow) ?? []
        let ids = links.compactMap {address($0).flatMap(route)}
        if !ids.isEmpty {evidence = "current link other thread"; return Set(ids) == [wanted] ? "AXARIACurrent + AXURL" : nil}
        // 桌面侧栏也会把本地会话渲染为按钮。仅核对当前侧栏行，同时确认同一页的聊天框。
        guard editor != nil else {evidence = "shell · composer unresolved"; return nil}
        guard let title = try name() else {evidence = "shell · no unique desktop name"; return nil}
        let buttons = search(page,"AXButtonSearchKey",text:title)
        let namedRows = (buttons ?? []).filter { row in
            isCurrentRow(row) && classes(row).contains("before:sidebar-item") &&
                [kAXTitleAttribute,kAXDescriptionAttribute].contains {attribute(row,$0) as? String == title}
        }
        evidence = "shell · current links=\(links.count) · title buttons=\(buttons.map {String($0.count)} ?? "unavailable") · matching current rows=\(namedRows.count)"
        return namedRows.count == 1 ? "AXARIACurrent + Codex thread name" : nil
    }
    // Chromium 可把焦点报告在富文本编辑器或其子元素上。
    private static func focusedComposer(_ focused:AXUIElement?,in page:AXUIElement) -> AXUIElement? {
        var node = focused
        while let current = node {
            if attribute(current,kAXRoleAttribute) as? String == "AXWebArea" {return nil}
            if classes(current).contains("ProseMirror") {return belongs(current,to:page) ? current : nil}
            node = element(current,kAXParentAttribute)
        }
        return nil
    }
    private static func isComposer(_ node:AXUIElement,in page:AXUIElement) -> Bool {
        classes(node).contains("ProseMirror") && belongs(node,to:page)
    }
    private static func classes(_ node:AXUIElement) -> [String] {attribute(node,"AXDOMClassList") as? [String] ?? []}
    private static func composer(in page:AXUIElement) -> AXUIElement? {
        guard let fields = search(page,"AXTextFieldSearchKey") else {return nil}
        let editors = fields.filter {isComposer($0,in:page)}
        return editors.count == 1 ? editors.first : nil
    }
    // 只接受桌面端主提交控件的可访问名称，排除停止、语音以及历史队列项上的操作。
    private static let submitNames:Set<String> = [
        "Send","Queue","Steer","发送","排队","引导","傳送","加入佇列","引導",
        "送信","キューに追加","今すぐ反映","보내기","대기열에 추가","현재 작업 조정"
    ]
    private static func submitLabel(_ button:AXUIElement) -> String? {
        guard (attribute(button,kAXEnabledAttribute) as? Bool) == true else {return nil}
        return [kAXTitleAttribute,kAXDescriptionAttribute].compactMap {attribute(button,$0) as? String}.first(where:submitNames.contains)
    }
    private static func primaryButton(for editor:AXUIElement,page:AXUIElement) throws -> AXUIElement? {
        var scope = element(editor,kAXParentAttribute)
        while let container = scope,!CFEqual(container,page) {
            guard let buttons = search(container,"AXButtonSearchKey") else {throw failure("button")}
            let primary = buttons.filter {
                let names = classes($0)
                return names.contains("size-token-button-composer") && names.contains("focus-visible:outline-background-composer-primary") && belongs($0,to:container)
            }
            if !primary.isEmpty {
                guard primary.count == 1,let button = primary.first,
                      let editors = search(container,"AXTextFieldSearchKey"),
                      editors.filter({classes($0).contains("ProseMirror")}).count == 1 else {throw failure("button")}
                return button
            }
            // 空聊天框可暂时没有主按钮；已确认所属聊天框后，写入文字让桌面端显示提交动作。
            if classes(container).contains(where:{$0.hasPrefix("ComposerLayoutRoot-")}) {return nil}
            scope = element(container,kAXParentAttribute)
        }
        throw failure("button")
    }
}
