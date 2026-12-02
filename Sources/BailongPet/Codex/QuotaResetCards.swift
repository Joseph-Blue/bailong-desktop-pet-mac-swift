import Foundation
import CoreFoundation

struct QuotaResetCards {
    enum Expiration: Hashable {case date(Date), unlimited, unavailable}
    let availableCount: Int?
    let expirations: [Expiration]

    static func count(in response: [String:Any]) -> Int? {
        let summary = response["rateLimitResetCredits"] as? [String:Any]
        guard let n = number(summary?["availableCount"]), n >= 0 else { return nil }
        return Int(exactly:n)
    }

    init(_ response: [String:Any]) {
        let summary = response["rateLimitResetCredits"] as? [String:Any]
        availableCount = Self.count(in:response)
        expirations = (summary?["credits"] as? [[String:Any]] ?? []).filter {$0["status"] as? String == "available"}.map { card in
            // 协议中显式 null 表示不限期；未返回此字段不作相同推断。
            if card["expiresAt"] is NSNull {return .unlimited}
            if let timestamp = Self.number(card["expiresAt"]) {return .date(Date(timeIntervalSince1970:timestamp))}
            return .unavailable
        }
    }
    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {return nil}
        return n.doubleValue
    }
    var amount: String {availableCount.map {L10n.format(.usage,"quotaResetCards.number.text",String(describing:$0))} ?? L10n.text(.usage,"quotaResetCards.number.text.2")}
    var detail: String? {
        if availableCount == 0 {return nil}
        if expirations.isEmpty {return L10n.text(.usage,"quotaResetCards.number.text.3")}
        let groups = Dictionary(grouping:expirations,by:{$0})
        let order = groups.keys.sorted { a,b in
            func rank(_ value: Expiration) -> Double {
                switch value {case .date(let date):return date.timeIntervalSince1970; case .unlimited:return .greatestFiniteMagnitude; case .unavailable:return .infinity}
            }
            return rank(a) < rank(b)
        }
        var lines = order.map { expiration -> String in
            let count = groups[expiration]!.count
            switch expiration {
            case .date(let date):return L10n.format(.usage,"quotaResetCards.date",String(describing:count),String(describing:date.formatted(date:.abbreviated,time:.shortened)))
            case .unlimited:return L10n.format(.usage,"quotaResetCards.unlimited",String(describing:count))
            case .unavailable:return L10n.format(.usage,"quotaResetCards.unavailable",String(describing:count))
            }
        }
        if let availableCount, availableCount > expirations.count {
            lines.append(L10n.format(.usage,"quotaResetCards.rank.text",String(describing:availableCount-expirations.count)))
        }
        return lines.joined(separator:"\n")
    }
}
