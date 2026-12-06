import Foundation

// Debts, shopping lists and record rules — Wallet app features that its API doesn't expose,
// kept on this device.

public enum DebtDirection: String, Codable, CaseIterable, Sendable {
    /// You lent money: they owe you.
    case lent
    /// You borrowed money: you owe them.
    case borrowed

    public var title: String { self == .lent ? "I lent" : "I borrowed" }
}

public struct DebtPayment: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var date: Date
    /// Positive amount repaid.
    public var amount: Decimal

    public init(id: String = UUID().uuidString, date: Date, amount: Decimal) {
        self.id = id
        self.date = date
        self.amount = amount
    }
}

public struct Debt: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var person: String
    public var direction: DebtDirection
    /// Positive original amount in the reference currency.
    public var amount: Decimal
    public var date: Date
    public var dueDate: Date?
    public var note: String
    public var payments: [DebtPayment]

    public init(id: String = UUID().uuidString, person: String, direction: DebtDirection, amount: Decimal, date: Date = Date(),
                dueDate: Date? = nil, note: String = "", payments: [DebtPayment] = []) {
        self.id = id
        self.person = person
        self.direction = direction
        self.amount = amount
        self.date = date
        self.dueDate = dueDate
        self.note = note
        self.payments = payments
    }

    public var repaid: Decimal { payments.reduce(0) { $0 + $1.amount } }
    public var remaining: Decimal { max(0, amount - repaid) }
    public var isSettled: Bool { remaining <= 0 }
    /// Signed effect on net worth: + owed to you, − you owe.
    public var signedRemaining: Decimal { direction == .lent ? remaining : -remaining }

    public func isOverdue(now: Date = Date()) -> Bool { !isSettled && (dueDate.map { $0 < now } ?? false) }
}

public struct ShoppingItem: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var quantity: Double
    /// Expected unit price in the reference currency.
    public var price: Decimal?
    public var isDone: Bool

    public init(id: String = UUID().uuidString, name: String, quantity: Double = 1, price: Decimal? = nil, isDone: Bool = false) {
        self.id = id
        self.name = name
        self.quantity = quantity
        self.price = price
        self.isDone = isDone
    }

    public var total: Decimal { (price ?? 0) * Decimal(quantity) }
}

public struct ShoppingList: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var items: [ShoppingItem]

    public init(id: String = UUID().uuidString, name: String, items: [ShoppingItem] = []) {
        self.id = id
        self.name = name
        self.items = items
    }

    public var expected: Decimal { items.reduce(0) { $0 + $1.total } }
    public var remaining: Decimal { items.filter { !$0.isDone }.reduce(0) { $0 + $1.total } }
}

public enum RuleField: String, Codable, CaseIterable, Sendable {
    case payee, note, any
    public var title: String {
        switch self {
        case .payee: return "Payee"
        case .note: return "Note"
        case .any: return "Payee or note"
        }
    }
}

/// "When payee contains X, set category Y and add labels" — like Wallet's automatic rules.
public struct RecordRule: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var field: RuleField
    public var contains: String
    /// nil = any, true = income only, false = expenses only.
    public var incomeOnly: Bool?
    public var setCategory: String?
    public var addLabels: [String]
    /// When false, the rule only fills in records that have no real category yet.
    public var overrideCategory: Bool
    public var isEnabled: Bool

    public init(id: String = UUID().uuidString, field: RuleField = .any, contains: String, incomeOnly: Bool? = nil,
                setCategory: String? = nil, addLabels: [String] = [], overrideCategory: Bool = false, isEnabled: Bool = true) {
        self.id = id
        self.field = field
        self.contains = contains
        self.incomeOnly = incomeOnly
        self.setCategory = setCategory
        self.addLabels = addLabels
        self.overrideCategory = overrideCategory
        self.isEnabled = isEnabled
    }

    public func matches(_ t: LedgerTransaction) -> Bool {
        let needle = contains.trimmingCharacters(in: .whitespaces).lowercased()
        guard isEnabled, !needle.isEmpty, !t.isTransfer else { return false }
        if let inc = incomeOnly, inc != (t.amount > 0) { return false }
        let hay: String
        switch field {
        case .payee: hay = t.payee
        case .note: hay = t.note
        case .any: hay = t.payee + "\n" + t.note
        }
        return hay.lowercased().contains(needle)
    }
}

public enum RecordRules {
    static let unknown: Set<String> = ["", "others", "other", "unknown", "unknown expense", "unknown income", "uncategorized", "missing"]

    public static func isUncategorized(_ category: String) -> Bool { unknown.contains(category.lowercased()) }

    /// Applies rules in order (first matching category wins; labels accumulate). Returns how many records changed.
    @discardableResult
    public static func apply(_ rules: [RecordRule], to transactions: inout [LedgerTransaction]) -> Int {
        let active = rules.filter { $0.isEnabled }
        guard !active.isEmpty else { return 0 }
        var changed = 0
        for i in transactions.indices {
            var t = transactions[i]
            var categorySet = false
            for r in active where r.matches(t) {
                if !categorySet, let c = r.setCategory, !c.isEmpty, r.overrideCategory || isUncategorized(t.category) {
                    t.category = c
                    categorySet = true
                }
                for l in r.addLabels where !l.isEmpty && !t.labels.contains(l) { t.labels.append(l) }
            }
            if t != transactions[i] { transactions[i] = t; changed += 1 }
        }
        return changed
    }
}

extension LedgerSnapshot {
    public var debtList: [Debt] {
        get { debts ?? [] }
        set { debts = newValue }
    }
    public var shoppingListsAll: [ShoppingList] {
        get { shoppingLists ?? [] }
        set { shoppingLists = newValue }
    }
    public var ruleList: [RecordRule] {
        get { recordRules ?? [] }
        set { recordRules = newValue }
    }
}
