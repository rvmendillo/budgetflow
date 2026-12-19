import XCTest
@testable import BudgetFlowCore

struct FakeVerifier: LicenseVerifier {
    var valid = true
    func isValid(signature: Data, message: Data, keyID: String) -> Bool { valid && signature == Data("sig".utf8) && keyID == "k1" }
}

final class LicenseTests: XCTestCase {
    func token(ent: [String], exp: Int, v: Int = 1) -> String {
        let json = #"{"v":\#(v),"sub":"usr_1","email":"a@b.c","plan":"pro_monthly","ent":\#(ent.debugDescription),"iat":0,"exp":\#(exp),"kid":"k1"}"#
        func b64u(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
        return b64u(Data(json.utf8)) + "." + b64u(Data("sig".utf8))
    }

    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testActiveGraceExpired() {
        let t = Int(now.timeIntervalSince1970)
        let active = License.status(token: token(ent: ["pro"], exp: t + 100), verifier: FakeVerifier(), now: now)
        XCTAssertTrue(active.allows(.mlForecast))
        XCTAssertFalse(active.allows(.developerAPI))
        guard case .grace(_, let days) = License.status(token: token(ent: ["pro"], exp: t - 86_400), verifier: FakeVerifier(), now: now) else { return XCTFail() }
        XCTAssertEqual(days, 6)
        let expired = License.status(token: token(ent: ["pro"], exp: t - 8 * 86_400), verifier: FakeVerifier(), now: now)
        XCTAssertEqual(expired.entitlements, [])
        XCTAssertFalse(expired.allows(.cryptoForecast))
        XCTAssertTrue(License.needsRefresh(expired, now: now))
        XCTAssertTrue(License.needsRefresh(active, now: now))
        XCTAssertFalse(License.needsRefresh(License.status(token: token(ent: ["pro"], exp: t + 30 * 86_400), verifier: FakeVerifier(), now: now), now: now))
    }

    func testOwnerUnlocksEverythingAndBadTokensFail() {
        let t = Int(now.timeIntervalSince1970)
        let owner = License.status(token: token(ent: ["owner"], exp: t + 100), verifier: FakeVerifier(), now: now)
        XCTAssertTrue(ProFeature.allCases.allSatisfy(owner.allows))
        XCTAssertEqual(License.status(token: token(ent: ["pro"], exp: t + 100), verifier: FakeVerifier(valid: false), now: now), .invalid)
        XCTAssertEqual(License.status(token: "garbage", verifier: FakeVerifier(), now: now), .invalid)
        XCTAssertEqual(License.status(token: token(ent: ["pro"], exp: t + 100, v: 2), verifier: FakeVerifier(), now: now), .invalid)
        XCTAssertEqual(License.status(token: nil, verifier: FakeVerifier(), now: now), .none)
        XCTAssertEqual(License.status(token: token(ent: ["unknown"], exp: t + 100), verifier: FakeVerifier(), now: now).entitlements, [])
    }
}

final class EngineAPITests: XCTestCase {
    func ledger(days: Int = 300) -> [String: Any] {
        var tx: [[String: Any]] = []
        let start = CivilDate(year: 2025, month: 1, day: 1).dayNumber
        for i in 0..<days {
            let d = CivilDate(dayNumber: start + i)
            tx.append(["date": d.iso, "amount": -300 - Double(i % 7) * 40, "category": "Food"])
            if d.day == 15 || d.day == 28 { tx.append(["date": d.iso, "amount": 20000, "category": "Salary"]) }
        }
        return ["currency": "PHP", "time_zone": "Asia/Manila", "accounts": [["id": "main", "balance": 40000]], "transactions": tx]
    }

    func testForecastRoundTripThroughJSON() throws {
        var req = ledger()
        req["op"] = "forecast"; req["horizon_days"] = 30
        let out = EngineAPI.run(json: try JSONSerialization.data(withJSONObject: req), now: Date(timeIntervalSince1970: 1_767_000_000))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: out) as? [String: Any])
        XCTAssertNil(obj["error"])
        XCTAssertEqual((obj["points"] as? [Any])?.count, 30)
        XCTAssertEqual(obj["start_balance"] as? Double ?? .nan, 40000, accuracy: 0.01)
        XCTAssertEqual((obj["consensus"] as? [String: Any])?["converged"] as? Bool, true)
    }

    func testAnalyticsAndValidation() throws {
        var req = ledger()
        req["op"] = "analytics"
        let a = EngineAPI.handle(req)
        XCTAssertEqual(a["net_worth"] as? Double ?? .nan, 40000, accuracy: 0.01)
        XCTAssertFalse((a["recurring"] as? [Any] ?? []).isEmpty)
        func code(_ r: [String: Any]) -> String? { (EngineAPI.handle(r)["error"] as? [String: Any])?["code"] as? String }
        XCTAssertEqual(code(["op": "nope"]), "bad_op")
        XCTAssertEqual(code(["op": "forecast"]), "no_transactions")
        XCTAssertEqual(code(["op": "forecast", "transactions": [["date": "2025-13-40", "amount": 1]]]), "bad_date")
        XCTAssertEqual(code(["op": "forecast", "transactions": [["date": "2025-01-01", "amount": "x"]]]), "bad_amount")
        XCTAssertEqual(code(["op": "forecast", "currency": "PESO", "transactions": [["date": "2025-01-01", "amount": 1]]]), "bad_currency")
        var h = ledger(); h["op"] = "forecast"; h["horizon_days"] = 5000
        XCTAssertEqual(code(h), "bad_horizon")
        let bad = EngineAPI.run(json: Data("[1]".utf8))
        XCTAssertTrue(String(decoding: bad, as: UTF8.self).contains("bad_json"))
    }

    func testCryptoOp() {
        let r = EngineAPI.handle(["op": "crypto_forecast", "holdings": [["asset": "USDT", "quantity": 10]], "usdt_rate": 2, "horizon_days": 5])
        XCTAssertEqual(r["today"] as? Double, 20)
    }

    func testHomeSectionsOptionalForOldData() throws {
        let old = try JSONEncoder().encode(LedgerSettings())
        var dict = try XCTUnwrap(JSONSerialization.jsonObject(with: old) as? [String: Any])
        dict.removeValue(forKey: "homeSections")
        let s = try JSONDecoder().decode(LedgerSettings.self, from: JSONSerialization.data(withJSONObject: dict))
        XCTAssertNil(s.homeSections)
    }
}
