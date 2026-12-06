import XCTest
@testable import BudgetFlowCore

final class ListsTests: XCTestCase {
    func tx(_ id: String, _ v: Decimal, cat: String = "Others", payee: String = "", note: String = "", transfer: Bool = false) -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: "a", date: Date(), amount: v, currency: "PHP", refAmount: v, category: cat, note: note,
                          payee: payee, isTransfer: transfer, source: .manual)
    }

    func testDebtMath() {
        var d = Debt(person: "Ana", direction: .lent, amount: 1000, dueDate: Date(timeIntervalSinceNow: -60))
        XCTAssertTrue(d.isOverdue())
        d.payments.append(DebtPayment(date: Date(), amount: 400))
        XCTAssertEqual(d.remaining, 600)
        XCTAssertEqual(d.signedRemaining, 600)
        d.direction = .borrowed
        XCTAssertEqual(d.signedRemaining, -600)
        d.payments.append(DebtPayment(date: Date(), amount: 700))
        XCTAssertEqual(d.remaining, 0)
        XCTAssertTrue(d.isSettled)
        XCTAssertFalse(d.isOverdue())
    }

    func testShoppingTotals() {
        let l = ShoppingList(name: "Groceries", items: [ShoppingItem(name: "Rice", quantity: 2, price: 50),
                                                        ShoppingItem(name: "Eggs", price: 90, isDone: true),
                                                        ShoppingItem(name: "Salt")])
        XCTAssertEqual(l.expected, 190)
        XCTAssertEqual(l.remaining, 100)
    }

    func testRules() {
        var ts = [tx("1", -100, payee: "GRAB Food"), tx("2", -50, cat: "Restaurant", payee: "grab"), tx("3", 500, note: "grab refund"),
                  tx("4", -20, payee: "Grab", transfer: true), tx("5", -10, payee: "7-Eleven")]
        let rules = [RecordRule(field: .payee, contains: "grab", incomeOnly: false, setCategory: "Taxi", addLabels: ["Grab"]),
                     RecordRule(contains: "grab", setCategory: "Ignored", addLabels: ["Grab", "App"]),
                     RecordRule(contains: "7-eleven", setCategory: "Groceries", isEnabled: false)]
        let changed = RecordRules.apply(rules, to: &ts)
        XCTAssertEqual(changed, 3)
        XCTAssertEqual(ts[0].category, "Taxi")
        XCTAssertEqual(ts[0].labels, ["Grab", "App"])
        XCTAssertEqual(ts[1].category, "Restaurant") // not overridden
        XCTAssertEqual(ts[2].category, "Ignored")     // income: first rule skipped, second applies
        XCTAssertEqual(ts[3].category, "Others")      // transfers untouched
        XCTAssertEqual(ts[4].category, "Others")      // disabled rule
        XCTAssertEqual(RecordRules.apply(rules, to: &ts), 0) // idempotent
        var o = [tx("x", -5, cat: "Restaurant", payee: "Grab")]
        RecordRules.apply([RecordRule(contains: "grab", setCategory: "Taxi", overrideCategory: true)], to: &o)
        XCTAssertEqual(o[0].category, "Taxi")
    }

    func testOldLedgerDecodes() throws {
        let data = try JSONEncoder().encode(LedgerSnapshot())
        var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        obj.removeValue(forKey: "debts")
        let snap = try JSONDecoder().decode(LedgerSnapshot.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertTrue(snap.debtList.isEmpty)
    }
}
