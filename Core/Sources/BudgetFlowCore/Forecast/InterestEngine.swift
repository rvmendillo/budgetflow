import Foundation

/// Daily interest accrual with rates that can change on any day, balance caps, withholding tax,
/// and daily or monthly crediting.
public enum InterestEngine {
    /// Projects interest for one account.
    /// - Parameters:
    ///   - startBalance: balance at the end of `origin` (native currency).
    ///   - dailyDrift: expected change of the account's own balance per day, excluding interest.
    public static func project(config: InterestConfig, accountID: String, accountName: String, startBalance: Double,
                               dailyDrift: Double, origin: Int, horizon: Int) -> InterestProjection {
        var schedule: [InterestDay] = []
        schedule.reserveCapacity(horizon)
        var credited = 0.0
        var accrued = 0.0
        var totalGross = 0.0, totalTax = 0.0, totalNet = 0.0
        var balanceSum = 0.0
        for k in 1...max(1, horizon) {
            let dayNumber = origin + k
            let day = CivilDate(dayNumber: dayNumber)
            // Interest for day k is earned on the balance at the end of the previous day.
            let base = max(0, startBalance + dailyDrift * Double(k - 1) + credited)
            balanceSum += base
            let gross = config.grossDailyInterest(balance: base, on: day)
            let tax = gross * config.withholdingTaxPercent / 100
            let net = gross - tax
            totalGross += gross; totalTax += tax; totalNet += net
            var creditedToday = 0.0
            switch config.crediting {
            case .daily:
                creditedToday = net
            case .monthly:
                // Accrues daily; paid on the last day of the month (accrual after the last payday stays pending).
                accrued += net
                if day.day == CivilDate.daysInMonth(year: day.year, month: day.month) {
                    creditedToday = accrued
                    accrued = 0
                }
            }
            credited += creditedToday
            schedule.append(InterestDay(day: dayNumber, balance: base, annualRatePercent: config.period(on: day)?.annualRatePercent ?? 0,
                                        gross: gross, tax: tax, net: net, credited: creditedToday))
        }
        let avgBalance = balanceSum / Double(max(1, horizon))
        let apy = avgBalance > 0 ? totalNet / avgBalance * 365 / Double(max(1, horizon)) : 0
        return InterestProjection(accountID: accountID, accountName: accountName, startBalance: startBalance,
                                  dailyDrift: dailyDrift, schedule: schedule, totalGross: totalGross, totalTax: totalTax,
                                  totalNet: totalNet, effectiveNetAPY: apy)
    }

    /// Annualized rates implied by interest credits already recorded (or synced) on an account.
    /// rate = interest_d / balance_{d−1} × basis × 100, grossed up for withholding tax when a schedule says so.
    public static func realizedRates(account: FinanceAccount, transactions: [LedgerTransaction], clock: DayClock,
                                     referenceCurrency: String) -> [RealizedRate] {
        let txns = transactions.filter { $0.accountID == account.id }.sorted { $0.date < $1.date }
        guard !txns.isEmpty else { return [] }
        let rate = LedgerMerger.referenceRate(for: account, transactions: txns, referenceCurrency: referenceCurrency)
        let opening = LedgerMerger.effectiveOpening(for: account, transactions: txns, referenceRate: rate).doubleValue
        let interestKey = CategoryTaxonomy.normalize("Interests, dividends")
        let basis = account.interest?.dayCountBasis ?? 365
        let tax = account.interest?.withholdingTaxPercent ?? 0
        var balanceByEndOfDay: [Int: Double] = [:]
        var running = opening
        var interestByDay: [Int: Double] = [:]
        for t in txns {
            let d = clock.dayNumber(for: t.date)
            let v = LedgerMerger.nativeAmount(t, account: account, referenceRate: rate).doubleValue
            let isInterest = t.flowClass == .income && (CategoryTaxonomy.normalize(t.category) == interestKey
                || t.note.lowercased().contains("interest") || t.payee.lowercased().contains("interest"))
            if isInterest { interestByDay[d, default: 0] += v }
            running += v
            balanceByEndOfDay[d] = running
        }
        let days = balanceByEndOfDay.keys.sorted()
        var out: [RealizedRate] = []
        for (d, interest) in interestByDay.sorted(by: { $0.key < $1.key }) {
            // Balance at the end of the previous day with any activity.
            guard let prevDay = days.last(where: { $0 < d }), let before = balanceByEndOfDay[prevDay], before > 0 else { continue }
            let gross = tax > 0 ? interest / (1 - tax / 100) : interest
            out.append(RealizedRate(day: d, interest: interest, balanceBefore: before, annualRatePercent: gross / before * basis * 100))
        }
        return out
    }
}
