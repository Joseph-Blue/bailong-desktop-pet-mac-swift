import AppKit

enum SubscriptionManagement {
    case personal, organization, api, bedrock, gcp
    static func forAccount(_ account:[String:Any]?,plan:String) -> Self {
        switch account?["type"] as? String {
        case "apiKey":return .api
        case "amazonBedrock":return .bedrock
        case "gcp":return .gcp
        default:
            return ["Team","Business","Enterprise","Edu","Science"].contains(where:{plan.hasPrefix($0)}) ? .organization : .personal
        }
    }
    var title:String {self == .api || self == .bedrock || self == .gcp ? L10n.text(.usage,"subscriptionManagement.forAccount.text") : L10n.text(.usage,"subscriptionManagement.forAccount.text.2")}
    var destinations:[(String,String)] {
        switch self {
        case .personal:return [(L10n.text(.usage,"subscriptionManagement.forAccount.text.3"),"https://chatgpt.com/settings/billing"),(L10n.text(.usage,"subscriptionManagement.forAccount.text.4"),"https://play.google.com/store/account/subscriptions"),(L10n.text(.usage,"subscriptionManagement.forAccount.text.5"),"https://apps.apple.com/account/subscriptions")]
        case .organization:return [(L10n.text(.usage,"subscriptionManagement.forAccount.text.6"),"https://chatgpt.com/")]
        case .api:return [(L10n.text(.usage,"subscriptionManagement.forAccount.text.7"),"https://platform.openai.com/settings/organization/billing/overview")]
        case .bedrock:return [(L10n.text(.usage,"subscriptionManagement.forAccount.text.8"),"https://console.aws.amazon.com/billing/")]
        case .gcp:return [(L10n.text(.usage,"subscriptionManagement.forAccount.text.9"),"https://console.cloud.google.com/billing")]
        }
    }
}
