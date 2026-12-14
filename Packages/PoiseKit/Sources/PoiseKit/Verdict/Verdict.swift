import Foundation

public enum VerdictStatus: String, Codable, Sendable {
    case goodShape, onTrack, headsUp
}

/// The first day the spending balance goes negative before payday, and by how much.
public struct Crunch: Hashable, Sendable {
    public let date: Date
    public let shortfall: Decimal
    public init(date: Date, shortfall: Decimal) { self.date = date; self.shortfall = shortfall }
}

/// Where you stand against everything due before the next payday.
public struct Ahead: Hashable, Sendable {
    /// Spending balances minus bills due in the window minus committed savings.
    public let amount: Decimal
    public let through: Date
    public let crunch: Crunch?
    /// How the amount was worked out, step by step. Nil only where an Ahead is built by hand (previews, tests).
    public let breakdown: AheadBreakdown?
    public init(amount: Decimal, through: Date, crunch: Crunch?, breakdown: AheadBreakdown? = nil) { self.amount = amount; self.through = through; self.crunch = crunch; self.breakdown = breakdown }
}

/// One thing that moves the spending balance between now and payday.
public struct AheadStep: Hashable, Sendable, Identifiable {
    public enum Kind: String, Hashable, Sendable { case inFlight, card, bill, income, savings }
    public let kind: Kind
    public let name: String
    /// When it leaves (or lands). Nil for money set aside, which has no day.
    public let date: Date?
    /// Signed: negative leaves checking, positive lands in it.
    public let amount: Decimal
    public var id: String { "\(kind.rawValue)|\(name)|\(date?.timeIntervalSinceReferenceDate ?? 0)" }
    public init(kind: Kind, name: String, date: Date?, amount: Decimal) { self.kind = kind; self.name = name; self.date = date; self.amount = amount }
}

/// The working behind Ahead: what's in checking & cash now, and every step down to the number.
public struct AheadBreakdown: Hashable, Sendable {
    /// Spending accounts' balances, the same figure Ahead starts from.
    public let start: Decimal
    /// How much of `start` is deposits that haven't posted yet.
    public let pending: Decimal
    /// The spending accounts it adds up, e.g. "Chase ••7870".
    public let accounts: [String]
    /// In the order they happen; money set aside last.
    public let steps: [AheadStep]
    /// Cards whose statement is due after payday, so they don't count yet.
    public let afterPayday: [(name: String, date: Date)]
    public init(start: Decimal, pending: Decimal, accounts: [String], steps: [AheadStep], afterPayday: [(name: String, date: Date)]) {
        self.start = start; self.pending = pending; self.accounts = accounts; self.steps = steps; self.afterPayday = afterPayday
    }
    public static func == (a: Self, b: Self) -> Bool {
        a.start == b.start && a.pending == b.pending && a.accounts == b.accounts && a.steps == b.steps
            && a.afterPayday.map(\.name) == b.afterPayday.map(\.name) && a.afterPayday.map(\.date) == b.afterPayday.map(\.date)
    }
    public func hash(into h: inout Hasher) { h.combine(start); h.combine(steps) }
}

/// What stayed with you this month: income − net spend, and where that lands at month-end.
/// Transfers into savings are not spend, so they are already kept — adding them again would double count.
public struct Kept: Hashable, Sendable {
    public let keptSoFar: Decimal
    public let expectedIncome: Decimal
    /// Projected kept ÷ expected income for the month. Uses expected income so early-month never reads negative.
    public let onPacePercent: Double
    /// Where the month lands at this pace, in dollars: what's left of expected income by month end. The forward-looking
    /// twin of `onPacePercent` — `keptSoFar` looks back, and reads negative every month until payday lands.
    public let projectedKept: Decimal
    public init(keptSoFar: Decimal, expectedIncome: Decimal, onPacePercent: Double, projectedKept: Decimal? = nil) {
        self.keptSoFar = keptSoFar; self.expectedIncome = expectedIncome; self.onPacePercent = onPacePercent
        self.projectedKept = projectedKept ?? (expectedIncome * Decimal(onPacePercent)).roundedToCents
    }
}

public struct Verdict: Hashable, Sendable {
    public let status: VerdictStatus
    public let ahead: Ahead
    public let kept: Kept
    public init(status: VerdictStatus, ahead: Ahead, kept: Kept) { self.status = status; self.ahead = ahead; self.kept = kept }

    /// The status line. Positive at every size; when it's bad it's an instruction.
    public var sentence: String {
        switch status {
        case .goodShape: return "You’re in good shape."
        case .onTrack: return "On track."
        case .headsUp:
            if let crunch = ahead.crunch {
                let day = crunch.date.formatted(.dateTime.day(.ordinalOfDayInMonth))
                return "Heads up — checking runs short on the \(day)."
            }
            return "Heads up."
        }
    }
}

public struct VerdictInput: Sendable {
    public var accounts: [Account]
    public var transactions: [Transaction]
    public var streams: [RecurringStream]
    public var now: Date
    /// Explicit payday. When nil, derived from the income stream, else 14 days out.
    public var nextPayday: Date?
    /// Expected income for the month. When nil, derived from the income stream, else income so far.
    public var expectedIncome: Decimal?
    /// Kept-pace target. Default until there is a last month to beat.
    public var keptTarget: Double
    public var committedSavings: Decimal
    /// Unacknowledged duplicates, fees, price changes. Any of them is a heads-up.
    public var anomalies: Int
    public var calendar: Calendar
    public var categories: CategorySet

    /// Whether a card's statement leaves checking in full on its due date (else the minimum) — the same switch Next 14 uses.
    /// What a card does when the user hasn't said otherwise for it.
    public var newCardsPay: CardPayment

    public init(accounts: [Account], transactions: [Transaction], streams: [RecurringStream], now: Date, nextPayday: Date? = nil, expectedIncome: Decimal? = nil, keptTarget: Double = 0.20, committedSavings: Decimal = 0, anomalies: Int = 0, calendar: Calendar = .current, categories: CategorySet = .builtIn, newCardsPay: CardPayment = .statement) {
        self.newCardsPay = newCardsPay
        self.accounts = accounts
        self.transactions = transactions
        self.streams = streams
        self.now = now
        self.nextPayday = nextPayday
        self.expectedIncome = expectedIncome
        self.keptTarget = keptTarget
        self.committedSavings = committedSavings
        self.anomalies = anomalies
        self.calendar = calendar
        self.categories = categories
    }
}

public enum VerdictEngine {
    public static func verdict(for input: VerdictInput) -> Verdict {
        let ahead = ahead(input)
        let kept = kept(input)
        return Verdict(status: status(ahead: ahead, kept: kept, target: input.keptTarget, anomalies: input.anomalies), ahead: ahead, kept: kept)
    }

    /// Money only: running short before payday, or spending more than comes in. Things worth a look (a fee, a refund
    /// still owed, a price change) live in Leaks and Watching; they used to tip this into Heads up, which left it red
    /// for weeks over a $72 refund. `anomalies` is kept for callers but no longer moves the status.
    public static func status(ahead: Ahead, kept: Kept, target: Double, anomalies: Int = 0) -> VerdictStatus {
        if ahead.crunch != nil || ahead.amount < 0 || kept.onPacePercent < 0 { return .headsUp }
        if ahead.amount >= 0, kept.onPacePercent >= target { return .goodShape }
        return .onTrack
    }

    /// Next payday: explicit, else the income stream's next occurrence, else two weeks out.
    public static func nextPayday(_ input: VerdictInput) -> Date {
        if let d = input.nextPayday { return d }
        let cal = input.calendar
        if let income = input.streams.filter({ $0.kind == .income }).max(by: { $0.amount < $1.amount }) {
            if let d = income.occurrences(after: input.now, through: cal.date(byAdding: .day, value: 400, to: input.now) ?? input.now, calendar: cal).first { return d }
        }
        return cal.date(byAdding: .day, value: 14, to: input.now) ?? input.now
    }

    /// Walks each day from tomorrow through payday, applying expected outflows (and any income that lands before payday).
    public static func ahead(_ input: VerdictInput) -> Ahead {
        let cal = input.calendar
        let payday = cal.startOfDay(for: nextPayday(input))
        let today = cal.startOfDay(for: input.now)
        let spending = input.accounts.filter { $0.role == .spending }
        let start = spending.reduce(Decimal(0)) { $0 + $1.balance }
        var balance = start
        var steps: [AheadStep] = []
        var later: [(name: String, date: Date)] = []
        // A card payment checking hasn't caught up with yet is money already spoken for (Next 14 counts it today too).
        for p in CashflowEngine.paymentsInFlight(accounts: input.accounts, transactions: input.transactions, now: input.now, calendar: cal) {
            balance -= p.amount
            steps.append(AheadStep(kind: .inFlight, name: p.card, date: today, amount: -p.amount))
        }

        var byDay: [Date: Decimal] = [:]
        // The same picture as Next 14: card charges settle through the statement, and the statement leaves checking.
        let cards = Set(input.accounts.filter { $0.role == .credit }.map(\.id))
        for a in input.accounts where a.role == .credit && !a.hidden {
            guard let next = a.nextDue(now: input.now, calendar: cal), let amount = a.statementPayment(default: input.newCardsPay) else { continue }
            let day = cal.startOfDay(for: next.date)
            if day > today, day <= payday {
                byDay[day, default: 0] -= amount
                steps.append(AheadStep(kind: .card, name: a.name, date: day, amount: -amount))
            } else if day > payday, let horizon = cal.date(byAdding: .day, value: 31, to: payday), day <= horizon {
                later.append((a.name, day))
            }
        }
        for s in input.streams {
            if let a = s.accountID, cards.contains(a) { continue }
            for d in s.occurrences(after: today, through: payday, calendar: cal) {
                let day = cal.startOfDay(for: d)
                if s.kind == .income {
                    if day < payday {   // payday itself is the boundary, not counted
                        byDay[day, default: 0] += s.amount
                        steps.append(AheadStep(kind: .income, name: s.merchant, date: day, amount: s.amount))
                    }
                } else {
                    byDay[day, default: 0] -= s.amount
                    steps.append(AheadStep(kind: .bill, name: s.merchant, date: day, amount: -s.amount))
                }
            }
        }

        var crunch: Crunch?
        var day = cal.date(byAdding: .day, value: 1, to: today) ?? today
        while day <= payday {
            balance += byDay[day] ?? 0
            if balance < 0, crunch == nil { crunch = Crunch(date: day, shortfall: -balance) }
            day = cal.date(byAdding: .day, value: 1, to: day) ?? payday.addingTimeInterval(1)
        }
        steps.sort { ($0.date ?? .distantFuture, $0.kind.rawValue) < ($1.date ?? .distantFuture, $1.kind.rawValue) }
        if input.committedSavings != 0 { steps.append(AheadStep(kind: .savings, name: "Savings", date: nil, amount: -input.committedSavings)) }
        let ids = Set(spending.map(\.id))
        let pending = input.transactions.filter { ids.contains($0.accountID) && $0.pending && $0.amount > 0 }.reduce(Decimal(0)) { $0 + $1.amount }
        let names = spending.filter { !$0.hidden }.map { a in a.mask.map { "\(a.name) ••\($0)" } ?? a.name }
        let breakdown = AheadBreakdown(start: start, pending: pending, accounts: names, steps: steps, afterPayday: later.sorted { $0.date < $1.date })
        return Ahead(amount: balance - input.committedSavings, through: payday, crunch: crunch, breakdown: breakdown)
    }

    public static func kept(_ input: VerdictInput) -> Kept {
        let cal = input.calendar
        guard let month = cal.dateInterval(of: .month, for: input.now) else {
            return Kept(keptSoFar: 0, expectedIncome: 0, onPacePercent: 0)
        }
        let inMonth = input.transactions.filter { month.holds($0.displayDate) && $0.displayDate <= input.now }

        var income: Decimal = 0, spend: Decimal = 0, wants: Decimal = 0, refunds: Decimal = 0
        for t in inMonth {
            switch t.kind {
            case .income: income += t.amount
            case .spend, .untracked:
                let lens = input.categories.lens(t.categoryID)
                if lens == .kept { break }          // a "kept" category is money set aside, never spend
                spend += t.magnitude
                if lens == .wants { wants += t.magnitude }
            case .refund: refunds += t.amount
            case .transfer, .ccPayment: break
            }
        }
        let netSpend = spend - refunds
        let keptSoFar = income - netSpend

        let expected: Decimal = input.expectedIncome ?? {
            let fromStreams = input.streams.filter { $0.kind == .income }.reduce(Decimal(0)) { acc, s in
                acc + s.amount * Decimal(s.occurrences(after: month.start.addingTimeInterval(-1), through: month.end.addingTimeInterval(-1), calendar: cal).count)
            }
            return fromStreams > 0 ? fromStreams : income
        }()

        let dayOfMonth = max(1, cal.component(.day, from: input.now))
        let daysInMonth = cal.range(of: .day, in: .month, for: input.now)?.count ?? 30
        let daysRemaining = Decimal(max(0, daysInMonth - dayOfMonth))
        let avgDailyWants = wants / Decimal(dayOfMonth)
        let billsRemaining = input.streams.filter { $0.kind != .income }.reduce(Decimal(0)) { acc, s in
            acc + s.amount * Decimal(s.occurrences(after: input.now, through: month.end.addingTimeInterval(-1), calendar: cal).count)
        }
        let projectedSpend = netSpend + avgDailyWants * daysRemaining + billsRemaining
        let projectedKept = (expected - projectedSpend).roundedToCents
        let onPace = expected > 0 ? Double(truncating: (projectedKept / expected) as NSDecimalNumber) : 0
        return Kept(keptSoFar: keptSoFar.roundedToCents, expectedIncome: expected, onPacePercent: onPace, projectedKept: projectedKept)
    }
}
