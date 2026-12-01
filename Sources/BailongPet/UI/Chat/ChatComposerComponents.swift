import AppKit

// 纯展示组件：会话选择、设置与操作由调用方持有。
final class ChatReadOnlyModelField: ModelSummary {
    func update(settings:DesktopReply.Settings?,conversation:Conversation?,notice:DesktopConversationSession.ModelNotice?,hookModel:String? = nil) {
        if let settings {
            let effort = settings.effort.map(ChatModelSettings.effortName) ?? L10n.text(.conversation,"composerControls.effort")
            let provider = settings.modelProvider ?? conversation?.modelProvider
            let identity = provider.map {APIProviderDirectory.identity(id:$0)}
            let providerIcon = provider == "openai" ? nil : AppIcons.apiProvider(identity?.catalogID)
            let providerTitle = provider == nil ? L10n.text(.conversation,"composerControls.providerTitle") : ModelPresentation.provider(provider,name:identity?.name,
                usesChatGPTAccount:conversation?.createdWithChatGPT == true)
            let providerSummary = provider == nil ? L10n.text(.conversation,"composerControls.providerTitle") : ModelPresentation.provider(provider,name:identity?.summaryName,
                usesChatGPTAccount:conversation?.createdWithChatGPT == true)
            setSummary(ModelPresentation.summary(model:settings.model,effort:effort,provider:providerSummary)+L10n.text(.conversation,"composerControls.update.text"),
                speed:ChatSpeed(tier:settings.serviceTier) ?? .standard,providerIcon:providerIcon)
            let source = settings.effortFromHistory ? L10n.text(.conversation,"composerControls.source") : ""
            var help = L10n.text(.conversation,"composerControls.help")+source
            if let providerTitle {help += L10n.text(.conversation,"composerControls.update.text.2")+providerTitle}
            help += L10n.text(.conversation,"composerControls.update.text.3")+settings.model+L10n.text(.conversation,"composerControls.update.text.4")+effort
            if let tier = settings.serviceTier {help += L10n.text(.conversation,"composerControls.update.text.5")+CodexServiceTier.displayName(tier)}
            anchor.hoverHelp = help
        } else if let hookModel {
            setSummary(ModelPresentation.name(hookModel),speed:.standard)
            anchor.hoverHelp = hookModel
        } else {
            setSummary(notice?.message ?? L10n.text(.conversation,"composerControls.update.text.6"),speed:.standard)
            anchor.setHoverHelp(title) { [weak self] in guard let self else {return false}; return contentWidth > anchor.bounds.width + 1 }
        }
        accessibilityTitle = L10n.text(.conversation,hookModel == nil ? "composerControls.update.text.7" : "composerControls.hookModel")
    }
}
