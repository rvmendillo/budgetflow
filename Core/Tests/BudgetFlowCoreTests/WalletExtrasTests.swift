import XCTest
@testable import BudgetFlowCore

final class WalletExtrasTests: XCTestCase {
    func decode<T: Decodable>(_ t: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    func testMergeMirrorsBudgetsGoalsAndPlannedPayments() throws {
        let profile = try decode(WalletProfile.self, #"{"grantedScopes":["budgets.read","goals.read","standingOrders.read","categories.read","labels.read"],"baseCurrency":"PHP","budgetSettings":{"firstDayOfMonth":1}}"#)
        let cats = try decode([WalletCategory].self, #"[{"id":"c1","name":"Groceries","cardinality":"need"},{"id":"c2","name":"Bar, cafe","cardinality":"want"},{"id":"c3","name":"Loan","cardinality":"none"}]"#)
        let budgets = try decode([WalletBudget].self, #"[{"id":"b1","name":"Needs","limit":1000,"type":"BUDGET_INTERVAL_MONTH","categoryIds":["c1","zz"],"accountIds":["wa1"],"spending":{"current":{"effectiveLimit":1200,"spent":300.5}}},{"id":"b2","name":"Old","limit":5,"closed":true}]"#)
        let goals = try decode([WalletGoal].self, #"[{"id":"g1","name":"Trip","targetAmount":{"value":5000},"desiredDate":"2027-01-31T14:05:45.724Z","state":"active"},{"id":"g2","name":"Empty"}]"#)
        let orders = try decode([WalletStandingOrder].self, #"[{"id":"s1","name":"Loan Mar","amount":5402.99,"type":"expense","currencyCode":"PHP","accountId":"wa1","categoryId":"c3","dueDate":"2027-03-05T04:00:00.000Z"},{"id":"s2","name":"Pay","amount":100,"type":"income","dueDate":"2027-01-10"}]"#)
        var snap = LedgerSnapshot(accounts: [FinanceAccount(id: "a1", name: "Bank", kind: .bank, currency: "PHP")],
                                  budgets: [Budget(name: "Mine", limit: 10)], goals: [SavingsGoal(name: "Mine", target: 1)])
        snap.settings.timeZoneID = "Asia/Manila"
        snap.bankLinks = [BankLink(id: WalletLiveMerger.linkID, provider: "wallet", institutionName: "W", status: "active", createdAt: Date())]
        snap.bankLinks[0].accountMap = ["wa1": "a1"]
        let x = WalletExtras(profile: profile, categories: cats, labels: [], budgets: budgets, goals: goals, standingOrders: orders)
        WalletExtrasMerger.apply(x, into: &snap)
        WalletExtrasMerger.apply(x, into: &snap) // idempotent

        XCTAssertEqual(snap.budgets.count, 2)
        let b = try XCTUnwrap(snap.budgets.first { $0.walletID == "b1" })
        XCTAssertEqual(b.limit, 1200)
        XCTAssertEqual(b.categories, ["Groceries"])
        XCTAssertEqual(b.accountIDs, ["a1"])
        XCTAssertEqual(b.walletSpent, Decimal(string: "300.5"))
        XCTAssertEqual(snap.goals.count, 2)
        XCTAssertEqual(snap.goals.first { $0.walletID == "g1" }?.targetDate, CivilDate(year: 2027, month: 1, day: 31))
        XCTAssertEqual(snap.plannedPayments.count, 2)
        let loan = try XCTUnwrap(snap.plannedPayments.first { $0.walletID == "s1" })
        XCTAssertEqual(loan.amount, Decimal(string: "-5402.99"))
        XCTAssertEqual(loan.start, CivilDate(year: 2027, month: 3, day: 5))
        XCTAssertEqual(loan.accountID, "a1")
        XCTAssertEqual(loan.category, "Loan")
        XCTAssertEqual(snap.plannedPayments.first { $0.walletID == "s2" }?.amount, 100)
        XCTAssertEqual(snap.settings.categoryNature, ["Groceries": "need", "Bar, cafe": "want"])
        XCTAssertEqual(snap.settings.walletCategoryIDs?["Groceries"], "c1")
    }

    func testMissingScopeKeepsExistingItems() throws {
        var snap = LedgerSnapshot()
        var b = Budget(name: "From before", limit: 5); b.walletID = "old"
        snap.budgets = [b]
        WalletExtrasMerger.apply(WalletExtras(profile: try decode(WalletProfile.self, #"{"grantedScopes":[]}"#)), into: &snap)
        XCTAssertEqual(snap.budgets.count, 1)
    }

    func testNewRecordJSON() {
        let r = WalletNewRecord(accountId: "a", amount: -12.5, date: Date(timeIntervalSince1970: 0), categoryId: "c", note: "", counterParty: "Shop")
        XCTAssertEqual(r.json["recordDate"] as? String, "1970-01-01T00:00:00Z")
        XCTAssertNil(r.json["note"])
        XCTAssertEqual(r.json["counterParty"] as? String, "Shop")
    }

    func testBreakdowns() {
        func t(_ id: String, _ v: Decimal, _ cat: String, payee: String = "", labels: [String] = []) -> LedgerTransaction {
            LedgerTransaction(id: id, accountID: "a", date: Date(timeIntervalSince1970: 100), amount: v, currency: "PHP", refAmount: v,
                              category: cat, payee: payee, labels: labels, source: .manual)
        }
        let ts = [t("1", -100, "Groceries", payee: "Shop", labels: ["Family"]), t("2", -50, "Bar, cafe", payee: " shop "),
                  t("3", -25, "Rent"), t("4", 200, "Wage, invoices", labels: ["Family"])]
        let from = Date(timeIntervalSince1970: 0), to = Date(timeIntervalSince1970: 1000)
        let n = Breakdowns.byNature(ts, nature: ["Groceries": "need", "Bar, cafe": "want"], from: from, to: to)
        XCTAssertEqual(n.map(\.key), ["need", "want", "none"])
        XCTAssertEqual(n[0].share, 100.0 / 175, accuracy: 1e-9)
        let p = Breakdowns.byPayee(ts, from: from, to: to)
        XCTAssertEqual(p.count, 1)
        XCTAssertEqual(p[0].spent, 150)
        XCTAssertEqual(p[0].key, "Shop")
        let l = Breakdowns.byLabel(ts, from: from, to: to)
        XCTAssertEqual(l.first?.spent, 100)
        XCTAssertEqual(l.first?.income, 200)
        XCTAssertTrue(Breakdowns.byLabel(ts, from: to, to: to.addingTimeInterval(10)).isEmpty)
    }
}

final class WalletWriteTests: XCTestCase {
    func testRecordPatchDiff() {
        let old = LedgerTransaction(id: "wl-r1", accountID: "a", date: Date(timeIntervalSince1970: 0), amount: -10, currency: "PHP", refAmount: -10,
                                    category: "Groceries", note: "old", payee: "Shop", labels: ["Family"], source: .bank)
        var new = old
        XCTAssertTrue(WalletRecordPatch.diff(from: old, to: new, walletID: "r1", categoryIDs: [:], labelIDs: [:]).isEmpty)
        new.category = "Restaurant, fast-food"
        new.note = ""
        new.labels = ["Family", "Trip"]
        new.amount = -12.5
        let p = WalletRecordPatch.diff(from: old, to: new, walletID: "r1", categoryIDs: ["Restaurant, fast-food": "c9"], labelIDs: ["Family": "l1", "Trip": "l2"])
        let j = p.json
        XCTAssertEqual(j["id"] as? String, "r1")
        XCTAssertEqual(j["categoryId"] as? String, "c9")
        XCTAssertEqual(j["amount"] as? Double, -12.5)
        XCTAssertEqual(j["labelIds"] as? [String], ["l1", "l2"])
        XCTAssertEqual(j["$clear"] as? [String], ["note"])
        XCTAssertNil(j["counterParty"])
        XCTAssertNil(j["recordDate"])
    }
}

final class WalletDeleteSyncTests: XCTestCase {
    func acct(_ id: String, _ name: String) throws -> WalletLiveAccount {
        try JSONDecoder().decode(WalletLiveAccount.self, from: Data(#"{"id":"\#(id)","name":"\#(name)","accountType":"CurrentAccount","currencyCode":"PHP","balance":{"currentBalance":100}}"#.utf8))
    }
    func rec(_ id: String, _ account: String, labels: String = "[]") throws -> WalletLiveRecord {
        try JSONDecoder().decode(WalletLiveRecord.self, from: Data(#"{"id":"\#(id)","accountId":"\#(account)","amount":{"value":-5,"currencyCode":"PHP"},"recordDate":"2026-12-01T10:00:00Z","labels":\#(labels)}"#.utf8))
    }

    func testAccountsDeletedInWalletAreRemoved() throws {
        var snap = LedgerSnapshot()
        _ = WalletLiveMerger.merge(accounts: [try acct("A", "Bank"), try acct("B", "Cash")], records: [try rec("1", "A"), try rec("2", "B")],
                                   baseCurrency: "PHP", into: &snap)
        XCTAssertEqual(snap.accounts.count, 2)
        // Cash gets a hand-made record, Bank doesn't.
        let cashID = try XCTUnwrap(snap.accounts.first { $0.name == "Cash" }?.id)
        snap.transactions.append(LedgerTransaction(id: "man-1", accountID: cashID, date: Date(), amount: -1, currency: "PHP", refAmount: -1, category: "Others", source: .manual))
        let s = WalletLiveMerger.merge(accounts: [], records: [], baseCurrency: "PHP", into: &snap)
        XCTAssertEqual(s.removedAccounts, 0, "an empty list never wipes accounts")
        XCTAssertEqual(snap.accounts.count, 2)
        let s2 = WalletLiveMerger.merge(accounts: [try acct("Z", "Other")], records: [], baseCurrency: "PHP", into: &snap)
        XCTAssertEqual(s2.removedAccounts, 2)
        XCTAssertNil(snap.accounts.first { $0.name == "Bank" })
        let cash = try XCTUnwrap(snap.accounts.first { $0.name == "Cash" }, "kept for its hand-made record")
        XCTAssertNil(cash.bankLinkID)
        XCTAssertEqual(snap.transactions.filter { $0.accountID == cash.id }.map(\.id), ["man-1"])
    }

    func testPendingDeletesStayHidden() throws {
        var snap = LedgerSnapshot()
        snap.settings.pendingWalletDeletes = [PendingWalletDelete(documentType: "records", ids: ["1"]),
                                             PendingWalletDelete(documentType: "accounts", ids: ["B"]),
                                             PendingWalletDelete(documentType: "labels", ids: ["L1"])]
        _ = WalletLiveMerger.merge(accounts: [try acct("A", "Bank"), try acct("B", "Cash")],
                                   records: [try rec("1", "A"), try rec("2", "A", labels: #"[{"id":"L1","name":"Trip"},{"id":"L2","name":"Work"}]"#), try rec("3", "B")],
                                   baseCurrency: "PHP", into: &snap)
        XCTAssertEqual(snap.accounts.map(\.name), ["Bank"])
        XCTAssertEqual(snap.transactions.map(\.id), ["wl-2"])
        XCTAssertEqual(snap.transactions.first?.labels, ["Work"])

        let profile = try JSONDecoder().decode(WalletProfile.self, from: Data(#"{"grantedScopes":["budgets.read","goals.read","standingOrders.read","labels.read"]}"#.utf8))
        let budgets = try JSONDecoder().decode([WalletBudget].self, from: Data(#"[{"id":"b1","name":"A","limit":10},{"id":"b2","name":"B","limit":10}]"#.utf8))
        let goals = try JSONDecoder().decode([WalletGoal].self, from: Data(#"[{"id":"g1","name":"G","targetAmount":{"value":5}},{"id":"g2","name":"H","targetAmount":{"value":5}}]"#.utf8))
        let orders = try JSONDecoder().decode([WalletStandingOrder].self, from: Data(#"[{"id":"s1","amount":5,"dueDate":"2027-01-01"},{"id":"s2","amount":5,"dueDate":"2027-01-02"}]"#.utf8))
        let labels = try JSONDecoder().decode([WalletLabel].self, from: Data(#"[{"id":"L1","name":"Trip"},{"id":"L2","name":"Work"}]"#.utf8))
        snap.settings.pendingWalletDeletes! += [PendingWalletDelete(documentType: "budgets", ids: ["b1"]),
                                                PendingWalletDelete(documentType: "standing-orders", ids: ["s2"])]
        snap.settings.hiddenWalletGoals = ["g1"]
        WalletExtrasMerger.apply(WalletExtras(profile: profile, labels: labels, budgets: budgets, goals: goals, standingOrders: orders), into: &snap)
        XCTAssertEqual(snap.budgets.compactMap(\.walletID), ["b2"])
        XCTAssertEqual(snap.goals.compactMap(\.walletID), ["g2"])
        XCTAssertEqual(snap.plannedPayments.compactMap(\.walletID), ["s1"])
        XCTAssertEqual(snap.settings.walletLabelIDs, ["Work": "L2"])
        XCTAssertEqual(snap.settings.pendingDeleteIDs("records"), ["1"])
    }
}
