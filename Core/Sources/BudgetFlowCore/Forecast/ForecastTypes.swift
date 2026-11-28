import Foundation

/// User-adjustable what-if inputs.
public struct ForecastScenario: Codable, Hashable, Sendable {
    /// −0.2 means spending 20% less on every expense (recurring and variable).
    public var spendingChange: Double
    /// Extra net cash per month, spread evenly over the days (+ income, − obligation).
    public var extraMonthlyNet: Double
    public var includePlannedPayments: Bool

    public init(spendingChange: Double = 0, extraMonthlyNet: Double = 0, includePlannedPayments: Bool = true) {
        self.spendingChange = spendingChange
        self.extraMonthlyNet = extraMonthlyNet
        self.includePlannedPayments = includePlannedPayments
    }

    public var isNeutral: Bool { spendingChange == 0 && extraMonthlyNet == 0 }
}

public struct ForecastRequest: Sendable {
    public var scope: ForecastScope
    public var horizonDays: Int
    public var lookbackDays: Int
    public var scenario: ForecastScenario
    /// Last observed day; defaults to the last day with data.
    public var origin: Int?
    public var seed: UInt64
    public var backtestFolds: Int
    public var backtestStep: Int
    public var monteCarloBatch: Int
    public var monteCarloMaxPaths: Int
    public var monteCarloTolerance: Double
    /// Nominal coverage of the calibrated band.
    public var bandCoverage: Double

    public init(scope: ForecastScope = .everyday, horizonDays: Int = 90, lookbackDays: Int = 365,
                scenario: ForecastScenario = ForecastScenario(), origin: Int? = nil, seed: UInt64 = 20_261_128,
                backtestFolds: Int = 8, backtestStep: Int = 30, monteCarloBatch: Int = 500,
                monteCarloMaxPaths: Int = 20_000, monteCarloTolerance: Double = 0.005, bandCoverage: Double = 0.8) {
        self.scope = scope
        self.horizonDays = max(7, min(horizonDays, 730))
        self.lookbackDays = max(60, lookbackDays)
        self.scenario = scenario
        self.origin = origin
        self.seed = seed
        self.backtestFolds = backtestFolds
        self.backtestStep = backtestStep
        self.monteCarloBatch = monteCarloBatch
        self.monteCarloMaxPaths = monteCarloMaxPaths
        self.monteCarloTolerance = monteCarloTolerance
        self.bandCoverage = bandCoverage
    }
}

/// A labelled number used to show the computation behind a result.
public struct CalcValue: Hashable, Sendable {
    public var label: String
    public var value: Double
    public var unit: Unit

    public enum Unit: String, Sendable {
        case money, percent, days, count, ratio, plain
    }

    public init(_ label: String, _ value: Double, _ unit: Unit = .plain) {
        self.label = label
        self.value = value
        self.unit = unit
    }
}

/// One step of the explained computation.
public struct CalcStep: Identifiable, Hashable, Sendable {
    public var id: String { title }
    public var title: String
    public var formula: String
    public var values: [CalcValue]
    public var note: String

    public init(title: String, formula: String, values: [CalcValue], note: String = "") {
        self.title = title
        self.formula = formula
        self.values = values
        self.note = note
    }
}

public struct BacktestFold: Hashable, Sendable {
    public var origin: Int
    public var horizon: Int
    /// Cumulative actual and predicted net at each checkpoint day.
    public var checkpoints: [Int]
    public var actual: [Double]
    public var predicted: [Double]
    /// Mean absolute error over the checkpoints.
    public var score: Double
    public var endError: Double { (predicted.last ?? 0) - (actual.last ?? 0) }
}

public struct ModelReport: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var family: String
    public var formula: String
    public var parameters: [CalcValue]
    public var folds: [BacktestFold]
    public var mae: Double
    public var rmse: Double
    public var bias: Double
    /// 1 − MAE / MAE(naive recent-average); > 0 beats the naive benchmark.
    public var skill: Double?
    public var priorWeight: Double
    public var finalWeight: Double
    /// Cumulative forecast at the full horizon.
    public var horizonTotal: Double
    public var daily: [Double]
}

public struct ConsensusIteration: Hashable, Sendable {
    public var iteration: Int
    public var consensus: Double
    public var weights: [Double]
    public var maxWeightChange: Double
}

public struct ConsensusReport: Hashable, Sendable {
    public var iterations: [ConsensusIteration]
    public var converged: Bool
    public var scale: Double
    public var tuning: Double
    public var finalConsensus: Double
    /// Share of prior weight held by models inside the consensus window (not rejected by the biweight).
    public var agreement: Double
    public var spread: Double
}

public struct MonteCarloBatch: Hashable, Sendable {
    public var paths: Int
    public var mean: Double
    public var p10: Double
    public var p50: Double
    public var p90: Double
    /// Largest change of any tracked statistic since the previous batch, relative to the band width.
    public var relativeChange: Double
}

public struct MonteCarloReport: Hashable, Sendable {
    public var batches: [MonteCarloBatch]
    public var converged: Bool
    public var paths: Int
    public var blockLength: Int
    public var tolerance: Double
    /// Probability the balance touches ≤ 0 at least once within the horizon.
    public var probabilityBelowZero: Double
    /// End-balance distribution for a histogram (bin lower edges and counts).
    public var histogramEdges: [Double]
    public var histogramCounts: [Int]
    public var savingsRateP10: Double?
    public var savingsRateP50: Double?
    public var savingsRateP90: Double?
}

public struct CalibrationReport: Hashable, Sendable {
    public var folds: Int
    public var nominal: Double
    /// Raw Monte Carlo band coverage in backtests.
    public var rawCoverage: Double?
    /// Conformal scale factor applied to the band.
    public var scale: Double
    public var calibratedCoverage: Double?
}

public struct ForecastPoint: Identifiable, Hashable, Sendable {
    public var id: Int { day }
    public var day: Int
    public var center: Double
    public var lower: Double
    public var upper: Double
    public var rawP10: Double
    public var rawP50: Double
    public var rawP90: Double
    public var probabilityBelowZero: Double
    public var scheduled: Double
}

public struct BalancePoint: Identifiable, Hashable, Sendable {
    public var id: Int { day }
    public var day: Int
    public var balance: Double
}

public struct InterestDay: Hashable, Sendable {
    public var day: Int
    public var balance: Double
    public var annualRatePercent: Double
    public var gross: Double
    public var tax: Double
    public var net: Double
    public var credited: Double
}

public struct InterestProjection: Identifiable, Hashable, Sendable {
    public var id: String { accountID }
    public var accountID: String
    public var accountName: String
    public var startBalance: Double
    public var dailyDrift: Double
    public var schedule: [InterestDay]
    public var totalGross: Double
    public var totalTax: Double
    public var totalNet: Double
    /// Net annualized yield implied by the projection.
    public var effectiveNetAPY: Double
}

public struct RealizedRate: Identifiable, Hashable, Sendable {
    public var id: Int { day }
    public var day: Int
    public var interest: Double
    public var balanceBefore: Double
    /// Annualized rate implied by that day's credit (gross of tax when a schedule is configured).
    public var annualRatePercent: Double
}

public struct GoalProjection: Identifiable, Hashable, Sendable {
    public var id: String { goalID }
    public var goalID: String
    public var name: String
    public var target: Double
    public var current: Double
    public var expectedDay: Int?
    public var conservativeDay: Int?
    public var probabilityByTargetDate: Double?
    public var requiredExtraPerMonth: Double?
}

public struct SavingsRateForecastPoint: Identifiable, Hashable, Sendable {
    public var id: Int { day }
    public var day: Int
    public var isForecast: Bool
    /// Rolling 30-day savings rate mixing history and expected flows.
    public var rolling30: Double?
    /// Pay-cycle-smoothed rate: trailing 30 days of spending vs. average 30 days of income over 90 days.
    public var smoothed30: Double?
    public var expectedIncome: Double
    public var expectedExpense: Double
}

public struct ForecastResult: Sendable {
    public var request: ForecastRequest
    public var origin: Int
    public var startBalance: Double
    public var historyDays: Int
    public var dataAgeDays: Int
    public var history: [BalancePoint]
    public var points: [ForecastPoint]
    public var models: [ModelReport]
    public var consensus: ConsensusReport
    public var monteCarlo: MonteCarloReport
    public var calibration: CalibrationReport
    public var interest: [InterestProjection]
    public var streams: [RecurringStream]
    public var goals: [GoalProjection]
    public var savingsRate: [SavingsRateForecastPoint]
    public var steps: [CalcStep]
    public var warnings: [String]
    public var expectedIncome: Double
    public var expectedExpense: Double

    public var end: ForecastPoint? { points.last }
    public var lowest: ForecastPoint? { points.min { $0.center < $1.center } }
    public var firstLowerBelowZero: ForecastPoint? { points.first { $0.lower < 0 } }
}
