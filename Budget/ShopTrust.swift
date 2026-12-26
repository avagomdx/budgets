import SwiftUI
import SwiftData

/// Shops whose payments don't have to be checked any more: a rule with "Check by itself" on.
@MainActor
@Observable
final class ShopTrust {
    static let shared = ShopTrust()

    struct Offer: Identifiable {
        let id = UUID()
        let pattern: String
        let shop: String
        let category: BudgetCategory
        let count: Int
    }

    /// Asked over the whole app, because the list it came from may be empty (and gone) by then.
    var offer: Offer?

    private static let declinedKey = "trustDeclinedShops"
    static let needed = 3

    /// After you checked a payment: three times the same shop in the same category, so ask whether
    /// that can go by itself from now on. Asked once per shop.
    static func offer(after expense: Expense, context: ModelContext) -> Offer? {
        let key = MerchantKey.make(expense.note)
        guard expense.source == "bank", !key.isEmpty, !expense.hasParts, let category = expense.category,
              !(UserDefaults.standard.stringArray(forKey: declinedKey) ?? []).contains(key) else { return nil }
        let rules = (try? context.fetch(FetchDescriptor<CategoryRule>())) ?? []
        if let rule = AutoCategory.rule(for: expense.note, amount: expense.money, in: rules), rule.isTrusted { return nil }
        let earlier = checked(key: key, context: context).filter { $0.persistentModelID != expense.persistentModelID }
        // With this one that makes three.
        guard earlier.count >= needed - 1,
              earlier.prefix(needed - 1).allSatisfy({ $0.category?.persistentModelID == category.persistentModelID }) else { return nil }
        return Offer(pattern: key, shop: expense.title, category: category, count: earlier.count + 1)
    }

    /// Checked payments to a shop, newest first.
    private static func checked(key: String, context: ModelContext) -> [Expense] {
        let all = (try? context.fetch(FetchDescriptor<Expense>(sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? []
        return all.filter { $0.source == "bank" && !$0.needsReview && MerchantKey.make($0.note) == key }
    }

    static func accept(_ offer: Offer, context: ModelContext) {
        let rules = (try? context.fetch(FetchDescriptor<CategoryRule>())) ?? []
        if let rule = AutoCategory.rule(for: offer.pattern, amount: nil, in: rules),
           rule.category?.persistentModelID == offer.category.persistentModelID {
            rule.isTrusted = true
            context.saveOrReport()
        } else {
            PaymentActions.addRule(RuleOffer(pattern: offer.pattern, merchant: offer.shop, category: offer.category),
                                   trusted: true, context: context)
        }
        Toast.shared.show(L("\(offer.shop) is checked by itself now"))
    }

    static func decline(_ offer: Offer) {
        let declined = UserDefaults.standard.stringArray(forKey: declinedKey) ?? []
        UserDefaults.standard.set(declined + [offer.pattern], forKey: declinedKey)
    }

    /// Much more than you ever paid there: you want to see that one, also at a shop you trust.
    nonisolated static func isUnusual(_ amount: Decimal, earlier: [Decimal]) -> Bool {
        guard let highest = earlier.max() else { return false }
        return amount > max(highest * 2, highest + 25)
    }
}

struct TrustOfferAlert: ViewModifier {
    @Environment(\.modelContext) private var context
    @State private var trust = ShopTrust.shared

    func body(content: Content) -> some View {
        content.alert("Check \(trust.offer?.shop ?? "") by itself?",
                      isPresented: Binding(get: { trust.offer != nil }, set: { if !$0 { trust.offer = nil } }),
                      presenting: trust.offer) { offer in
            Button("Yes, by itself") { ShopTrust.accept(offer, context: context) }
            Button("No, I'll check", role: .cancel) { ShopTrust.decline(offer) }
        } message: { offer in
            Text("You put it in \(offer.category.name) \(offer.count) times. New payments then go there without asking you. A much higher amount than usual still does.")
        }
    }
}
