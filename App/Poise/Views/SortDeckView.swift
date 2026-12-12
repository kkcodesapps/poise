import SwiftUI
import PoiseKit

/// "To sort": every recurring thing Poise found that you haven't named yet, one full-screen card at a time —
/// subscription, bill, or just a purchase. Swipe right for a subscription, up for a bill, left for a purchase,
/// down to skip — or tap. Back undoes the last answer.
/// Answers are kept until the deck closes and saved in one go, so closing halfway keeps what you answered.
struct SortDeckView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let deck: [RecurringStream]

    enum Answer: Equatable {
        case subscription, bill, purchase, skip
        var stamp: String {
            switch self { case .subscription: "Subscription"; case .bill: "Bill"; case .purchase: "Just a purchase"; case .skip: "Skip for now" }
        }
        /// Where the card flies — the same way you'd swipe it.
        var exit: CGSize {
            switch self {
            case .subscription: CGSize(width: 640, height: 60)
            case .purchase: CGSize(width: -640, height: 60)
            case .bill: CGSize(width: 0, height: -1000)
            case .skip: CGSize(width: 0, height: 1000)
            }
        }
        /// The answer a drag is heading for: whichever axis it's gone further along.
        static func heading(_ d: CGSize, past: CGFloat) -> Answer? {
            if abs(d.width) >= abs(d.height) {
                return d.width > past ? .subscription : d.width < -past ? .purchase : nil
            }
            return d.height < -past ? .bill : d.height > past ? .skip : nil
        }
    }

    @State private var index = 0
    @State private var answers: [String: Answer] = [:]
    @State private var drag: CGSize = .zero
    @State private var flying: (index: Int, answer: Answer, offset: CGSize)?
    @State private var tick = 0
    /// The order cards were answered in, so Back can step through them.
    @State private var history: [Int] = []
    @State private var undone: String?
    @State private var undoneTask: Task<Void, Never>?
    /// The four-way compass shows on the first card until the first swipe ever, then never again.
    @AppStorage("sortDeckSwiped") private var hasSwiped = false

    private var done: Bool { index >= deck.count }
    private let swipe: CGFloat = 110

    var body: some View {
        VStack(spacing: 0) {
            header
            if done { summary.transition(.opacity.combined(with: .scale(scale: 0.96))) }
            else { cards; buttons }
        }
        .background(Theme.Bg.base.ignoresSafeArea())
        .overlay { edgeGlow.ignoresSafeArea().allowsHitTesting(false) }
        .sensoryFeedback(.selection, trigger: tick)
        .sensoryFeedback(.success, trigger: done) { _, new in new }
        .onDisappear { save() }
        #if DEBUG
        .task {
            // -sort-deck-back: answer the first card, then take it back — to check Back without a finger. Leaves no answers.
            guard CommandLine.arguments.contains("-sort-deck-back") else { return }
            try? await Task.sleep(for: .seconds(1.5)); answer(.bill)
            try? await Task.sleep(for: .seconds(1.2)); back()
        }
        #endif
    }

    // MARK: header

    private var header: some View {
        VStack(spacing: 16) {
            if deck.count <= 24 {
                HStack(spacing: 4) {
                    ForEach(deck.indices, id: \.self) { i in
                        Capsule().fill(i < index ? Theme.Accent.default : i == index ? Theme.Text.primary.opacity(0.9) : Theme.Text.primary.opacity(0.14))
                            .frame(height: 4)
                    }
                }
            } else {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.Text.primary.opacity(0.14))
                        Capsule().fill(Theme.Accent.default).frame(width: g.size.width * CGFloat(index) / CGFloat(max(deck.count, 1)))
                    }
                }
                .frame(height: 4)
            }
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.Text.secondary)
                        .frame(width: 32, height: 32).background(Theme.Bg.subtle, in: Circle())
                }
                .accessibilityLabel("Close")
                if !history.isEmpty {
                    Button(action: back) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.uturn.backward").font(.system(size: 12, weight: .bold))
                            Text("Back").font(Theme.Font.subheadStrong)
                        }
                        .foregroundStyle(Theme.Text.secondary)
                        .padding(.leading, 10).padding(.trailing, 12).frame(height: 32)
                        .background(Theme.Bg.subtle, in: Capsule())
                    }
                    .disabled(flying != nil)
                    .accessibilityHint("Undoes your last answer")
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
                }
                Spacer()
                if !done {
                    Text("\(index + 1) of \(deck.count)").font(Theme.Font.subhead).foregroundStyle(Theme.Text.secondary)
                        .contentTransition(.numericText()).monospacedDigit()
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 12)
        .animation(.snappy, value: index)
        .animation(.snappy, value: history.isEmpty)
    }

    // MARK: the deck

    private var cards: some View {
        ZStack(alignment: .top) {
            ForEach(Array(deck.indices.reversed()), id: \.self) { i in
                let isFlying = flying?.index == i
                if (i >= index && i <= index + 2) || isFlying {
                    let depth = CGFloat(max(i - index, 0))
                    let offset = isFlying ? flying!.offset : (i == index ? drag : .zero)
                    SortCard(stream: deck[i], charges: model.charges(for: deck[i]), logoURL: model.logoURL(for: deck[i]),
                             symbol: model.categories.symbol(model.categoryID(for: deck[i])))
                        .overlay(alignment: .top) { stamp(for: i, isFlying: isFlying) }
                        .overlay(alignment: .bottom) {
                            if i == index, index == 0, !hasSwiped, flying == nil { compass.opacity(drag == .zero ? 1 : 0).padding(.bottom, 60) }
                        }
                        .scaleEffect(1 - depth * 0.07, anchor: .bottom)
                        .offset(y: depth * 15)
                        .brightness(-0.03 * depth)
                        .offset(offset)
                        .rotationEffect(.degrees(Double(offset.width) / 22), anchor: .bottom)
                        .zIndex(isFlying ? 10 : Double(-i))
                        .allowsHitTesting(i == index && flying == nil)
                        .gesture(i == index ? dragGesture : nil)
                        .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(.horizontal, 24).padding(.top, 28)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// What you're about to say (while dragging) or just said (while it flies off).
    @ViewBuilder private func stamp(for i: Int, isFlying: Bool) -> some View {
        let answer: Answer? = isFlying ? flying?.answer : (i == index ? Answer.heading(drag, past: 20) : nil)
        if let answer {
            let reach = max(abs(drag.width), abs(drag.height))
            let strength = isFlying ? 1 : min(1, reach / swipe)
            let tilt: Double = switch answer { case .subscription: -8; case .purchase: 8; default: 0 }
            let lead: CGFloat = switch answer { case .subscription: -90; case .purchase: 90; default: 0 }
            HStack(spacing: 6) {
                Image(systemName: answer == .skip ? "arrow.down" : "checkmark").font(.system(size: 13, weight: .bold))
                Text(answer.stamp).font(Theme.Font.subheadStrong)
            }
            .foregroundStyle(answer == .skip ? Theme.Text.primary : Theme.Text.onAccent)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(answer == .skip ? AnyShapeStyle(Theme.Bg.elevated) : AnyShapeStyle(Theme.Accent.default), in: Capsule())
            .rotationEffect(.degrees(tilt))
            .opacity(strength)
            .offset(x: lead)
            .padding(.top, answer == .skip ? 250 : 22)
        }
    }

    /// The four answers around a hand, for anyone who hasn't swiped a card yet.
    private var compass: some View {
        VStack(spacing: 6) {
            Label("Bill", systemImage: "arrow.up").font(Theme.Font.captionStrong)
            HStack(spacing: 12) {
                Label("Just a purchase", systemImage: "arrow.left").font(Theme.Font.captionStrong).fixedSize()
                Image(systemName: "hand.draw.fill").font(.system(size: 14)).foregroundStyle(Theme.Text.secondary)
                    .frame(width: 32, height: 32).background(Theme.Text.primary.opacity(0.1), in: Circle())
                HStack(spacing: 3) { Text("Subscription"); Image(systemName: "arrow.right") }
                    .font(Theme.Font.captionStrong).foregroundStyle(Theme.Accent.default).fixedSize()
            }
            HStack(spacing: 3) { Text("Skip"); Image(systemName: "arrow.down") }.font(Theme.Font.captionStrong).foregroundStyle(Theme.Text.tertiary)
        }
        .labelStyle(TightLabel())
        .foregroundStyle(Theme.Text.primary)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Theme.Bg.elevated.opacity(0.97), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.Border.default))
        .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The screen edge you're dragging toward lights up, stronger the closer you are to letting go.
    @ViewBuilder private var edgeGlow: some View {
        if let a = Answer.heading(drag, past: 20), flying == nil {
            let reach = max(abs(drag.width), abs(drag.height))
            let edge: (UnitPoint, UnitPoint) = switch a {
            case .subscription: (.trailing, .leading)
            case .purchase: (.leading, .trailing)
            case .bill: (.top, .bottom)
            case .skip: (.bottom, .top)
            }
            LinearGradient(stops: [.init(color: (a == .skip ? Theme.Text.primary : Theme.Accent.default).opacity(0.28), location: 0), .init(color: .clear, location: 0.22)],
                           startPoint: edge.0, endPoint: edge.1)
                .opacity(min(1, reach / swipe))
        }
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { drag = $0.translation }
            .onEnded { v in
                let thrown = CGSize(width: v.translation.width + (v.predictedEndTranslation.width - v.translation.width) * 0.25,
                                    height: v.translation.height + (v.predictedEndTranslation.height - v.translation.height) * 0.25)
                if let a = Answer.heading(thrown, past: swipe) { hasSwiped = true; answer(a) }
                else { withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { drag = .zero } }
            }
    }

    private func answer(_ a: Answer) {
        guard !done, flying == nil else { return }
        let i = index
        answers[deck[i].id] = a
        history.append(i)
        tick += 1
        flying = (i, a, drag)
        drag = .zero
        withAnimation(.easeIn(duration: 0.3)) { flying?.offset = a.exit }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) { index += 1 }
        Task {
            try? await Task.sleep(for: .milliseconds(320))
            if flying?.index == i { flying = nil }
        }
    }

    /// The last card comes back from where it went, and its answer is cleared.
    private func back() {
        guard flying == nil, let i = history.popLast() else { return }
        let a = answers.removeValue(forKey: deck[i].id)
        tick += 1
        var still = Transaction(); still.disablesAnimations = true
        withTransaction(still) { drag = a?.exit ?? .zero }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) { index = i }
        Task { @MainActor in
            await Task.yield()
            withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { drag = .zero }
        }
        if let a {
            undoneTask?.cancel()
            withAnimation(.snappy) { undone = "Undid “\(a.stamp)” for \(deck[i].displayMerchant)" }
            undoneTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2.2))
                guard !Task.isCancelled else { return }
                withAnimation(.snappy) { undone = nil }
            }
        }
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            ZStack {
                Text("What is it?").font(Theme.Font.subheadStrong).foregroundStyle(Theme.Text.secondary).opacity(undone == nil ? 1 : 0)
                if let undone {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 11, weight: .bold))
                        Text(undone).font(Theme.Font.footnote).lineLimit(1)
                    }
                    .foregroundStyle(Theme.Text.primary)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Theme.Bg.subtle, in: Capsule())
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                }
            }
            HStack(spacing: 10) {
                Button("Subscription") { answer(.subscription) }.buttonStyle(DeckButton(primary: true))
                Button("Bill") { answer(.bill) }.buttonStyle(DeckButton())
            }
            Button("Just a purchase") { answer(.purchase) }.buttonStyle(DeckButton())
            Button("Not sure — skip for now") { answer(.skip) }
                .font(Theme.Font.subheadStrong).foregroundStyle(Theme.Text.tertiary)
                .padding(.vertical, 10).contentShape(Rectangle())
        }
        .padding(.horizontal, 24).padding(.bottom, 4)
        .disabled(flying != nil)
    }

    // MARK: the end

    private var summary: some View {
        let counts: [(String, Int)] = [("Subscriptions", .subscription), ("Bills", .bill), ("Just purchases", .purchase), ("Skipped for now", .skip)]
            .map { name, a in (name, answers.values.filter { $0 == a }.count) }.filter { $0.1 > 0 }
        let skippedAll = !answers.isEmpty && answers.values.allSatisfy { $0 == .skip }
        return VStack(spacing: 12) {
            Spacer()
            Image(systemName: "checkmark").font(.system(size: 40, weight: .bold)).foregroundStyle(Theme.Accent.default)
                .frame(width: 96, height: 96).background(Theme.Accent.subtle, in: Circle())
                .symbolEffect(.bounce, value: done)
                .padding(.bottom, 4)
            Text(skippedAll ? "Saved for later" : "All sorted").font(Theme.Font.titleLG).foregroundStyle(Theme.Text.primary)
            Text(skippedAll ? "They'll wait in Leaks until you're sure." : "Subscriptions now come to \(subscriptionsMonthly.money)/mo.")
                .font(Theme.Font.body).foregroundStyle(Theme.Text.secondary).multilineTextAlignment(.center)
            if !counts.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(counts.enumerated()), id: \.offset) { i, c in
                        HStack {
                            Text(c.0).font(Theme.Font.body).foregroundStyle(Theme.Text.primary)
                            Spacer()
                            Text("\(c.1)").font(Theme.Font.moneyMD).foregroundStyle(Theme.Text.secondary)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 13)
                        if i < counts.count - 1 { RowDivider() }
                    }
                }
                .background(Theme.Bg.elevated, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
                .padding(.top, 10)
            }
            Spacer()
            Button("Done") { dismiss() }.buttonStyle(DeckButton(primary: true))
        }
        .padding(.horizontal, 24).padding(.bottom, 8)
    }

    /// Subscriptions you'd already sorted, plus the ones this deck just called subscriptions.
    private var subscriptionsMonthly: Decimal {
        let kept = model.streams.filter { model.settings.streamKinds[$0.id] == StreamKind.subscription.rawValue && answers[$0.id] == nil }
        let new = deck.filter { answers[$0.id] == .subscription }
        return (kept + new).reduce(0) { $0 + $1.monthlyEquivalent }
    }

    private func save() {
        let sorted = answers.compactMapValues { a -> StreamKind?? in
            switch a {
            case .subscription: .some(.subscription)
            case .bill: .some(.bill)
            case .purchase: .some(nil)
            case .skip: nil
            }
        }
        answers = [:]
        Task { await model.applySort(sorted) }
    }
}

/// One card: who, how much, how often, and the charges it was found from.
private struct SortCard: View {
    @Environment(AppModel.self) private var model
    let stream: RecurringStream
    let charges: [PoiseKit.Transaction]
    let logoURL: String?
    let symbol: String

    var body: some View {
        VStack(spacing: 0) {
            MerchantCircle(logoURL: logoURL, symbol: symbol, size: 56, fill: Theme.Accent.subtle, color: Theme.Accent.default)
            Text(stream.displayMerchant).font(Theme.Font.titleSM).foregroundStyle(Theme.Text.primary)
                .lineLimit(1).minimumScaleFactor(0.8).padding(.top, 12)
            Text(stream.amount.moneyString(cents: true)).font(.system(size: 52, weight: .bold, design: .rounded)).foregroundStyle(Theme.Text.primary)
                .lineLimit(1).minimumScaleFactor(0.5)
            // What it was: an order's contents when Poise has them, else its category; then the card and day it last hit.
            if let latest = charges.first {
                Text(headline(latest)).font(Theme.Font.subhead).foregroundStyle(Theme.Text.primary.opacity(0.85))
                    .lineLimit(2).multilineTextAlignment(.center).padding(.horizontal, 8)
                Text(meta(latest)).font(Theme.Font.footnote).foregroundStyle(Theme.Text.tertiary)
                    .lineLimit(1).minimumScaleFactor(0.85).padding(.top, 3)
            }
            Text(howOften).font(Theme.Font.captionStrong).foregroundStyle(Theme.Text.secondary)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Theme.Text.primary.opacity(0.07), in: Capsule())
                .padding(.top, 10)
            Spacer(minLength: 14)
            VStack(spacing: 0) {
                let shown = Array(charges.prefix(3))
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, t in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(t.displayDate.formatted(t.displayDate.isThisYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year()))
                                .foregroundStyle(Theme.Text.secondary)
                            Spacer()
                            Text(t.magnitude.moneyString(cents: true)).font(Theme.Font.moneySM).foregroundStyle(Theme.Text.primary)
                        }
                        .font(Theme.Font.subhead)
                        Text(rowDetail(t)).font(Theme.Font.footnote).foregroundStyle(Theme.Text.tertiary).lineLimit(1)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    if i < shown.count - 1 { Divider().overlay(Theme.Border.subtle) }
                }
            }
            .background(Theme.Bg.inset.opacity(0.7), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .padding(.horizontal, 16).padding(.top, 24).padding(.bottom, 16)
        .frame(maxWidth: .infinity).frame(height: 466)
        .background(Theme.Bg.subtle, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Theme.Border.subtle))
        .shadow(color: .black.opacity(0.35), radius: 22, y: 14)
    }

    private func category(_ t: PoiseKit.Transaction) -> String { model.categories.name(t.categoryID ?? model.categoryID(for: stream)) }

    private func card(_ t: PoiseKit.Transaction) -> String? {
        guard let a = model.account(id: t.accountID) else { return nil }
        return a.mask.map { "\(a.name) ••\($0)" } ?? a.name
    }

    private func headline(_ t: PoiseKit.Transaction) -> String { model.contents(of: t) ?? category(t) }

    private func meta(_ t: PoiseKit.Transaction) -> String {
        var parts: [String] = []
        if model.contents(of: t) != nil { parts.append(category(t)) }
        if let c = card(t) { parts.append(c) }
        parts.append(t.displayDate.formatted(.dateTime.month(.abbreviated).day()))
        return parts.joined(separator: " · ")
    }

    /// The same line the feed gives this charge: what was in the order, else category and card.
    private func rowDetail(_ t: PoiseKit.Transaction) -> String {
        model.contents(of: t) ?? ([category(t)] + (card(t).map { [$0] } ?? [])).joined(separator: " · ")
    }

    /// "Charged twice, a month apart".
    private var howOften: String {
        let n = max(charges.count, stream.transactionIDs.count)
        let times = n == 2 ? "twice" : "\(n) times"
        let gap: String = switch stream.cadence {
        case .weekly: "a week apart"
        case .biweekly: "two weeks apart"
        case .semimonthly: "twice a month"
        case .monthly: "about a month apart"
        case .quarterly: "about three months apart"
        case .annual: "about a year apart"
        }
        return "Charged \(times), \(gap)"
    }
}

/// Icon and title close together, for the compass.
private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon; configuration.title }
    }
}

private struct DeckButton: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Font.headline)
            .foregroundStyle(primary ? Theme.Text.onAccent : Theme.Text.primary)
            .frame(maxWidth: .infinity).padding(.vertical, 16)
            .background(primary ? Theme.Accent.default : Theme.Bg.subtle, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// Three stacked cards with the count on top — the "to sort" pile.
struct SortPileGlyph: View {
    let count: Int
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.Accent.default.opacity(0.25)).frame(width: 18, height: 30).offset(y: -6)
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.Accent.default.opacity(0.5)).frame(width: 24, height: 30).offset(y: -3)
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.Accent.default).frame(width: 30, height: 32).offset(y: 2)
            Text(count > 99 ? "99+" : "\(count)").font(.system(size: count > 9 ? 13 : 16, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.Text.onAccent).offset(y: 2)
        }
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }
}

extension RecurringStream {
    /// What it costs in an average month.
    var monthlyEquivalent: Decimal {
        switch cadence {
        case .weekly: (amount * 52 / 12).roundedToCents
        case .biweekly: (amount * 26 / 12).roundedToCents
        case .semimonthly: amount * 2
        case .monthly: amount
        case .quarterly: (amount / 3).roundedToCents
        case .annual: (amount / 12).roundedToCents
        }
    }
}

private extension Date {
    var isThisYear: Bool { Calendar.current.isDate(self, equalTo: .now, toGranularity: .year) }
}
