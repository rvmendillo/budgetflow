import Foundation

/// Groups the leaf categories found in Wallet (BudgetBakers) exports under their top-level group,
/// so analytics can roll "Restaurant, fast-food" up into "Food & Drinks" and so on.
/// Unknown categories are kept as their own group.
public enum CategoryTaxonomy {
    public static let incomeGroup = "Income"
    public static let transferGroup = "Transfers"
    public static let othersGroup = "Others"

    /// Top-level groups and their leaves. Leaf names are matched case-insensitively and
    /// with punctuation/spacing normalized, so "Clothes & shoes" and "Clothes & Footwear" both match.
    public static let groups: [(group: String, leaves: [String])] = [
        ("Food & Drinks", ["Groceries", "Restaurant, fast-food", "Bar, cafe"]),
        ("Shopping", ["Clothes & shoes", "Clothes & Footwear", "Jewels, accessories", "Health and beauty",
                      "Kids", "Home, garden", "Pets, animals", "Electronics, accessories", "Gifts, joy",
                      "Stationery, tools", "Free time", "Drug-store, chemist"]),
        ("Housing", ["Rent", "Mortgage", "Energy, utilities", "Services", "Maintenance, repairs",
                     "Property insurance"]),
        ("Transportation", ["Public transport", "Taxi", "Long distance", "Business trips"]),
        ("Vehicle", ["Fuel", "Parking", "Vehicle maintenance", "Rentals", "Vehicle insurance", "Leasing"]),
        ("Life & Entertainment", ["Health care, doctor", "Active sport, fitness", "Fitness", "Wellness, beauty",
                                  "Culture, sport events", "Life events", "Hobbies", "Education, development",
                                  "Books, audio, subscriptions", "TV, Streaming", "Holiday, trips, hotels",
                                  "Charity, gifts", "Alcohol, tobacco", "Lottery, gambling"]),
        ("Communication, PC", ["Telephony, mobile phone", "Phone, cell phone", "Internet",
                               "Software, apps, games", "Postal services"]),
        ("Financial expenses", ["Taxes", "Insurances", "Loans, interests", "Loan, interests", "Fines",
                                "Advisory", "Charges, Fees", "Child Support"]),
        ("Investments", ["Realty", "Vehicles, chattels", "Financial investments", "Savings", "Collections"]),
        (incomeGroup, ["Wage, invoices", "Interests, dividends", "Sale", "Rental income", "Dues & grants",
                       "Lending, renting", "Checks, coupons", "Gambling", "Refunds (tax, purchase)", "Gifts"]),
        (transferGroup, ["Transfer, withdraw", "Transfer"]),
        (othersGroup, ["Missing"])
    ]

    private static let leafToGroup: [String: String] = {
        var map: [String: String] = [:]
        for (group, leaves) in groups {
            map[normalize(group)] = group
            for leaf in leaves where map[normalize(leaf)] == nil {
                map[normalize(leaf)] = group
            }
        }
        return map
    }()

    public static func normalize(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "&" })
    }

    /// Top-level group for a category. Direction keeps charts sensible: income records with an
    /// expense-side category land in "Income", expense records with an income-side category in "Others".
    public static func parent(of category: String, isIncome: Bool) -> String {
        let trimmed = category.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return othersGroup }
        let group = leafToGroup[normalize(trimmed)] ?? trimmed
        if group == transferGroup { return transferGroup }
        if isIncome && group != incomeGroup { return incomeGroup }
        if !isIncome && group == incomeGroup { return othersGroup }
        return group
    }

    public static func isKnown(_ category: String) -> Bool {
        leafToGroup[normalize(category)] != nil
    }

    /// Categories that typically represent essential, hard-to-cut spending.
    public static let essentialGroups: Set<String> = ["Housing", "Communication, PC", "Financial expenses", "Transportation"]

    public static func isEssential(category: String) -> Bool {
        let group = parent(of: category, isIncome: false)
        if essentialGroups.contains(group) { return true }
        return normalize(category) == normalize("Groceries")
    }
}
