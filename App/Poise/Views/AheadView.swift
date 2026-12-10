import SwiftUI
import PoiseKit

/// One piece of the money before payday, as the bar and the waterfall draw it.
struct AheadSegment: Identifiable {
    let id: String
    let label: String
    /// Positive: what it takes out (or, for income, what it adds).
    let amount: Decimal
    let isIncome: Bool
    /// The steps folded into it, in the order they happen.
    var steps: [AheadStep] = []
}

extension AheadBreakdown {
    /// Steps folded into what the eye can take in: each card on its own; payments on their way, income, bills
    /// and savings each together. In the order they first happen, so the waterfall reads left to right in time.
    var segments: [AheadSegment] {
        var out: [AheadSegment] = []
        let groupLabel: [AheadStep.Kind: String] = [.inFlight: "Paying", .income: "Income", .bill: "Bills", .savings: "Savings"]
        for s in steps {
            if s.kind == .card {
                out.append(.init(id: s.id, label: Self.chartName(s.name), amount: -s.amount, isIncome: false, steps: [s]))
                continue
            }
            let id = s.kind == .bill ? "bills" : s.kind.rawValue
            guard !out.contains(where: { $0.id == id }) else { continue }
            let group = steps.filter { $0.kind == s.kind }
            let total = group.reduce(Decimal(0)) { $0 + $1.amount }
            guard total != 0 else { continue }
            out.append(.init(id: id, label: group.count == 1 ? Self.chartName(group[0].name) : groupLabel[s.kind] ?? s.name,
                             amount: s.kind == .income ? total : -total, isIncome: s.kind == .income, steps: group))
        }
        return out
    }

    /// A card's name short enough to sit under a bar: "Robinhood Credit Card" → "Robinhood",
    /// "Barclays Cashforward Mastercard" → "Barclays Cashforward". Never empties a name ("Apple Card" stays).
    static func chartName(_ name: String) -> String {
        var n = name.trimmingCharacters(in: .whitespaces)
        for tail in [" Credit Card", " Mastercard", " World Elite", " Signature", " Rewards"] where n.lowercased().hasSuffix(tail.lowercased()) && n.count > tail.count {
            n = String(n.dropLast(tail.count)).trimmingCharacters(in: .whitespaces)
        }
        return n
    }

    /// "Apple Card is due Nov 30, after payday — it comes out of the next one."
    var afterPaydayNote: String? {
        guard !afterPayday.isEmpty else { return nil }
        let parts = afterPayday.map { "\($0.name) is due \($0.date.formatted(.dateTime.month(.abbreviated).day()))" }
        let list = parts.count == 1 ? parts[0] : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
        return "\(list), after payday — \(parts.count == 1 ? "it comes" : "they come") out of the next one."
    }
}

private extension Decimal {
    var double: Double { Double(truncating: self as NSDecimalNumber) }
    /// "$20.8k", "$940", "$1.2M" — for labels on a chart, where cents are noise.
    var compact: String {
        let v = Swift.abs(double)
        if v >= 1_000_000 { return "$" + String(format: "%.1fM", v / 1_000_000) }
        if v >= 100_000 { return "$" + String(format: "%.0fk", v / 1000) }
        if v >= 1000 { return "$" + String(format: "%.1fk", v / 1000) }
        return "$" + String(format: "%.0f", v)
    }
}

/// The greys for what's spoken for: one family, stepping lighter, so the eye reads them as one thing and the indigo as yours.
private func spokenShade(_ i: Int) -> Color {
    let steps: [Double] = [0.55, 0.42, 0.32, 0.24, 0.18]
    return Color.primary.opacity(steps[min(i, steps.count - 1)])
}

/// Under AHEAD / KEPT on Home: what's in checking & cash, and a thin bar of how much of it is yours till payday.
/// No words — the bank icon and the number explain themselves on a tap.
struct AheadMoneyLine: View {
    let ahead: Ahead
    let breakdown: AheadBreakdown
    var onOpen: () -> Void
    @State private var explaining = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s8) {
            Button { explaining = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "building.columns").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.Text.tertiary)
                    Text(breakdown.start.money2).font(Theme.Font.moneySM).foregroundStyle(Theme.Text.secondary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("In checking and cash, \(breakdown.start.money2)")
            .accessibilityHint("Explains what this number is")
            .popover(isPresented: $explaining, arrowEdge: .top) {
                explanation.presentationCompactAdaptation(.popover)
            }
            Button(action: onOpen) {
                AheadBar(ahead: ahead, breakdown: breakdown).frame(height: 6).padding(.vertical, 6).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -6)
            .accessibilityLabel("\(max(ahead.amount, 0).money) of it is yours till payday")
            .accessibilityHint("Shows where the rest goes")
        }
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("In checking & cash").font(Theme.Font.subheadStrong).foregroundStyle(Theme.Text.primary)
            if !breakdown.accounts.isEmpty {
                Text(breakdown.accounts.joined(separator: " + ")).font(Theme.Font.footnote).foregroundStyle(Theme.Text.secondary)
            }
            if breakdown.pending > 0 {
                Text("\(breakdown.pending.money) of it hasn't posted yet.").font(Theme.Font.footnote).foregroundStyle(Theme.Text.secondary)
            }
            Text("Tap the bar to see where it goes before payday.").font(Theme.Font.caption).foregroundStyle(Theme.Text.tertiary).padding(.top, 2)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 240, alignment: .leading)
        .padding(14)
    }
}

/// Indigo for what's yours till payday, then the spoken-for greys in the order they leave.
struct AheadBar: View {
    let ahead: Ahead
    let breakdown: AheadBreakdown

    var body: some View {
        let out = breakdown.segments.filter { !$0.isIncome }
        let yours = max(ahead.amount, 0)
        let parts: [(id: String, value: Double, color: Color)] =
            (yours > 0 ? [("yours", yours.double, Theme.Accent.default)] : [])
            + out.enumerated().map { ($1.id, $1.amount.double, spokenShade($0)) }
        let total = parts.reduce(0) { $0 + $1.value }
        GeometryReader { geo in
            let gap: CGFloat = 2
            let usable = max(0, geo.size.width - gap * CGFloat(max(parts.count - 1, 0)))
            HStack(spacing: gap) {
                ForEach(parts, id: \.id) { p in
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous).fill(p.color)
                        .frame(width: total > 0 ? max(3, usable * p.value / total) : 0)
                }
            }
            .frame(width: geo.size.width, alignment: .leading)
            .clipShape(Capsule())
        }
        .background(Capsule().fill(Theme.Border.subtle))
    }
}

/// A colour per thing that leaves before payday, in a fixed order, so a bill wears the same colour on its bar,
/// its face and its row. Green stays for money coming in, indigo for yours.
private enum AheadHue {
    static let order: [(light: UInt32, dark: UInt32)] = [
        (0x3F7FE0, 0x6FA8FF), (0xC98A12, 0xFFC857), (0xD0568E, 0xF59AC3),
        (0xD2643C, 0xFF9A76), (0x1F95AB, 0x6CD4E8), (0x7E9A22, 0xC3E070),
    ]
    static func spoken(_ i: Int) -> Color {
        let p = order[i % order.count]
        return Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: p.dark) : UIColor(hex: p.light) })
    }
    static let yoursTop = Color(hex: 0x9C8CFF), yoursBottom = Color(hex: 0x5552E8)
    static let shortTop = Color(hex: 0xFF9A88), shortBottom = Color(hex: 0xD9473A)
}

/// One column of the waterfall: where it starts and ends, how it looks, and what a tap says about it.
private struct AheadColumn: Identifiable {
    enum Role { case now, step, yours }
    let id: String
    let role: Role
    let label: String
    let lo: Double, hi: Double
    let value: String
    let color: Color
    let face: AheadFace.Content
    let segment: AheadSegment?
    /// Where the money stands once this column has happened.
    let after: Decimal
}

/// A small round face: a letter or a symbol, tinted with its colour.
private struct AheadFace: View {
    enum Content { case letter(String), symbol(String) }
    let content: Content
    let color: Color
    var size: CGFloat = 28
    var filled = false

    var body: some View {
        ZStack {
            if filled {
                Circle().fill(LinearGradient(colors: [AheadHue.yoursTop, AheadHue.yoursBottom], startPoint: .top, endPoint: .bottom))
            } else {
                Circle().fill(color.opacity(0.18))
            }
            switch content {
            case .letter(let s): Text(s).font(.system(size: size * 0.46, weight: .bold, design: .rounded))
            case .symbol(let s): Image(systemName: s).font(.system(size: size * 0.40, weight: .bold))
            }
        }
        .foregroundStyle(filled ? Color.white : color)
        .frame(width: size, height: size)
    }

    static func content(for step: AheadStep) -> Content {
        switch step.kind {
        case .income: .symbol("arrow.down")
        case .savings: .symbol("lock.fill")
        case .inFlight: .symbol("arrow.right")
        case .card, .bill: .letter(String(step.name.first(where: \.isLetter) ?? "•").uppercased())
        }
    }
}

/// Tap AHEAD or the bar: the money before payday as a waterfall with faces, then when each piece leaves.
/// Tap a bar, a face or a row and all three light up together.
struct AheadSheet: View {
    let ahead: Ahead
    let breakdown: AheadBreakdown
    @State private var picked: String?

    private var segments: [AheadSegment] { breakdown.segments }

    /// Each segment's colour: green for income, otherwise the next spoken-for hue.
    private var colors: [String: Color] {
        var out: [String: Color] = [:]
        var i = 0
        for s in segments {
            if s.isIncome { out[s.id] = Theme.Money.in } else { out[s.id] = AheadHue.spoken(i); i += 1 }
        }
        return out
    }

    private var columns: [AheadColumn] {
        let colors = colors
        var cols: [AheadColumn] = []
        var running = breakdown.start
        cols.append(.init(id: "now", role: .now, label: "In checking & cash", lo: 0, hi: running.double, value: running.compact,
                          color: Theme.Text.primary, face: .symbol("building.columns.fill"), segment: nil, after: running))
        for s in segments {
            let before = running
            running += s.isIncome ? s.amount : -s.amount
            let face: AheadFace.Content = s.steps.count == 1 ? AheadFace.content(for: s.steps[0])
                : s.isIncome ? .symbol("arrow.down") : s.id == "savings" ? .symbol("lock.fill") : s.id == "bills" ? .symbol("doc.text.fill") : .symbol("arrow.right")
            cols.append(.init(id: s.id, role: .step, label: s.label, lo: min(before, running).double, hi: max(before, running).double,
                              value: (s.isIncome ? "+" : "−") + s.amount.compact, color: colors[s.id] ?? Theme.Text.secondary,
                              face: face, segment: s, after: running))
        }
        let end = ahead.amount
        cols.append(.init(id: "yours", role: .yours, label: end < 0 ? "Short by payday" : "Yours until payday",
                          lo: min(0, end.double), hi: max(0, end.double), value: (end < 0 ? "−" : "") + end.compact,
                          color: end < 0 ? Theme.Status.heads : Theme.Accent.default, face: .symbol(end < 0 ? "exclamationmark" : "checkmark"),
                          segment: nil, after: end))
        return cols
    }

    var body: some View {
        let cols = columns
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header.padding(.horizontal, 8).padding(.bottom, 10)
                if !segments.isEmpty {
                    AheadFacesChart(columns: cols, picked: $picked)
                }
                if !breakdown.steps.isEmpty { list }
                yoursCard
                if !breakdown.afterPayday.isEmpty { afterPayday.padding(.horizontal, 8).padding(.top, 6) }
            }
            .padding(.horizontal, 16).padding(.top, 32).padding(.bottom, 24)
        }
        .background(alignment: .topLeading) {
            // A soft indigo light behind the number; the sheet's only ornament.
            RadialGradient(colors: [(ahead.amount < 0 ? Theme.Status.heads : Color(hex: 0x6E6BFF)).opacity(0.22), .clear],
                           center: .center, startRadius: 0, endRadius: 170)
                .frame(width: 360, height: 360).offset(x: -120, y: -150)
                .allowsHitTesting(false)
        }
        .background(Theme.Bg.elevated)
        .sensoryFeedback(.selection, trigger: picked)
        #if DEBUG
        .onAppear {
            // -ahead-pick <n>: open with the nth column tapped, to check the tooltip without a finger.
            if let i = CommandLine.arguments.firstIndex(of: "-ahead-pick"), i + 1 < CommandLine.arguments.count,
               let n = Int(CommandLine.arguments[i + 1]), cols.indices.contains(n) { picked = cols[n].id }
        }
        #endif
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("BEFORE PAYDAY").font(.system(size: 12, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.Text.tertiary)
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Circle().fill(Theme.Accent.default).frame(width: 6, height: 6)
                    Text("Payday · \(ahead.through.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.Text.secondary)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.primary.opacity(0.07), in: Capsule())
            }
            Text((ahead.amount < 0 ? -ahead.amount : ahead.amount).money2)
                .font(.system(size: 52, weight: .bold, design: .rounded))
                .foregroundStyle(ahead.amount < 0 ? Theme.Status.heads : Theme.Text.primary)
                .lineLimit(1).minimumScaleFactor(0.5)
                .contentTransition(.numericText())
            Text(ahead.amount < 0
                 ? "short — more is due before payday than the \(breakdown.start.money2) in checking & cash."
                 : breakdown.steps.isEmpty
                    ? "is yours to spend, all of checking & cash. Nothing's due before payday."
                    : "is yours to spend, of \(breakdown.start.money2) in checking & cash.")
                .font(Theme.Font.subhead).foregroundStyle(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var list: some View {
        let colors = colors
        let owner: [String: AheadSegment] = Dictionary(segments.flatMap { s in s.steps.map { ($0.id, s) } }, uniquingKeysWith: { a, _ in a })
        let steps = breakdown.steps
        return VStack(spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { i, s in
                let seg = owner[s.id]
                let color = seg.flatMap { colors[$0.id] } ?? Theme.Text.secondary
                let lit = seg != nil && picked == seg?.id
                Button {
                    withAnimation(.snappy) { picked = lit ? nil : seg?.id }
                } label: {
                    HStack(spacing: 12) {
                        AheadFace(content: AheadFace.content(for: s), color: color, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.Text.primary)
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            Text(subtitle(s)).font(Theme.Font.footnote).foregroundStyle(Theme.Text.tertiary)
                        }
                        Spacer(minLength: 8)
                        Text(s.amount > 0 ? "+" + s.amount.money2 : s.amount.money2)
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .foregroundStyle(s.amount > 0 ? Theme.Money.in : Theme.Text.primary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 11)
                    .background(color.opacity(lit ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(lit ? .isSelected : [])
                if i < steps.count - 1 {
                    let nextLit = owner[steps[i + 1].id].map { $0.id == picked } ?? false
                    Rectangle().fill(Theme.Border.subtle).frame(height: 1).padding(.leading, 58)
                        .opacity(lit || nextLit ? 0 : 1)
                }
            }
        }
        .padding(6)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Theme.Border.subtle))
    }

    private var yoursCard: some View {
        let short = ahead.amount < 0
        let share = breakdown.start > 0 ? max(0, ahead.amount.double) / breakdown.start.double : 0
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(short ? "Short by payday" : "Yours until payday").font(.system(size: 13, weight: .medium)).opacity(0.8)
                Text(short ? ahead.through.formatted(.dateTime.weekday(.abbreviated).day())
                     : "\(ahead.through.formatted(.dateTime.weekday(.abbreviated).day())) · \(Int((share * 100).rounded()))% of your cash")
                    .font(Theme.Font.footnote).opacity(0.65)
            }
            Spacer(minLength: 8)
            Text((short ? -ahead.amount : ahead.amount).money2)
                .font(.system(size: 26, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20).padding(.vertical, 18)
        .background(
            LinearGradient(colors: short ? [AheadHue.shortBottom, AheadHue.shortTop] : [Color(hex: 0x4B48E0), Color(hex: 0x8E6BFF)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: (short ? AheadHue.shortBottom : Color(hex: 0x6E6BFF)).opacity(0.35), radius: 14, y: 8)
        .accessibilityElement(children: .combine)
    }

    private var afterPayday: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("AFTER PAYDAY").font(.system(size: 12, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.Text.tertiary)
            FlowLayout(spacing: 8) {
                ForEach(Array(breakdown.afterPayday.enumerated()), id: \.offset) { _, c in
                    HStack(spacing: 6) {
                        Text(c.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.Text.secondary)
                        Text(c.date.formatted(.dateTime.month(.abbreviated).day())).font(Theme.Font.footnote).foregroundStyle(Theme.Text.tertiary)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }
            Text(breakdown.afterPayday.count == 1 ? "Comes out of the next paycheck, not this one." : "They come out of the next paycheck, not this one.")
                .font(Theme.Font.footnote).foregroundStyle(Theme.Text.tertiary)
        }
    }

    private func subtitle(_ s: AheadStep) -> String {
        let kind: String = switch s.kind {
        case .inFlight: "payment on its way"
        case .card: "statement"
        case .bill: "bill"
        case .income: "lands before payday"
        case .savings: "you've committed"
        }
        guard let d = s.date else { return "Set aside · " + kind }
        let day = Calendar.current.isDateInToday(d) ? "Today" : d.formatted(.dateTime.weekday(.abbreviated).day())
        return "\(day) · \(kind)"
    }
}

/// From everything in checking & cash, step by step, down to what's yours — each bar in its own colour,
/// named by a face underneath instead of squeezed text. Tapping one says what it is above the chart.
private struct AheadFacesChart: View {
    let columns: [AheadColumn]
    @Binding var picked: String?
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let tipH: CGFloat = 80, valueH: CGFloat = 20, faceH: CGFloat = 44, plotH: CGFloat = 210

    var body: some View {
        let cols = columns
        let top = cols.map(\.hi).max() ?? 1
        let bottom = min(0, cols.map(\.lo).min() ?? 0)
        GeometryReader { geo in
            let w = geo.size.width
            let slot = w / CGFloat(cols.count)
            let bw = min(32, slot * 0.66)
            let span = max(top - bottom, 1)
            let y = { (v: Double) -> CGFloat in tipH + valueH + plotH * CGFloat((top - v) / span) }
            let base = y(0)
            ZStack(alignment: .topLeading) {
                ForEach([0.25, 0.5, 0.75], id: \.self) { f in
                    Rectangle().fill(Color.primary.opacity(0.05)).frame(width: w, height: 1).offset(y: y(bottom + span * f))
                }
                Rectangle().fill(Theme.Border.strong).frame(width: w, height: 1).offset(y: base)
                ForEach(Array(cols.enumerated()), id: \.element.id) { i, c in
                    let x = slot * CGFloat(i) + (slot - bw) / 2
                    let rawTop = y(c.hi), rawBot = y(c.lo)
                    let h = max(5, rawBot - rawTop)
                    let barTop = rawBot - rawTop < 5 ? (rawTop + rawBot) / 2 - 2.5 : rawTop
                    let isPicked = picked == c.id
                    let dim = picked != nil && !isPicked && c.role != .yours
                    if i < cols.count - 1 {
                        // The level the money is at after this bar, dotted across to the next one.
                        let level = y(cols[i].after.double)
                        Path { p in p.move(to: .init(x: x + bw + 2, y: level)); p.addLine(to: .init(x: x + slot - 2, y: level)) }
                            .stroke(Color.primary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    }
                    bar(c)
                        .frame(width: bw, height: h)
                        .shadow(color: isPicked || c.role == .yours ? glow(c).opacity(0.55) : .clear, radius: isPicked ? 10 : 9)
                        .opacity(dim ? 0.45 : 1)
                        .scaleEffect(x: 1, y: shown || reduceMotion ? 1 : 0.001, anchor: .bottom)
                        .animation(.spring(duration: 0.55, bounce: 0.2).delay(Double(i) * 0.06), value: shown)
                        .offset(x: x, y: barTop)
                    Text(c.value)
                        .font(.system(size: slot < 52 ? 11 : 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(valueColor(c, picked: isPicked))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(width: slot - 2)
                        .opacity(dim ? 0.5 : 1)
                        .offset(x: slot * CGFloat(i) + 1, y: barTop - valueH)
                    VStack(spacing: 5) {
                        AheadFace(content: c.face, color: c.role == .now ? Theme.Text.secondary : c.color, filled: c.role == .yours && c.after >= 0)
                            .padding(2)
                            .overlay(Circle().strokeBorder(c.color, lineWidth: 2).opacity(isPicked ? 1 : 0))
                            .opacity(dim ? 0.55 : 1)
                        Circle().fill(c.color).frame(width: 4, height: 4).opacity(isPicked ? 1 : 0)
                    }
                    .frame(width: slot)
                    .offset(x: slot * CGFloat(i), y: base + 10)
                    // The whole column is the tap target, not just the bar.
                    Rectangle().fill(Color.clear).contentShape(Rectangle())
                        .frame(width: slot, height: geo.size.height - tipH)
                        .offset(x: slot * CGFloat(i), y: tipH)
                        .onTapGesture { withAnimation(.snappy) { picked = isPicked ? nil : c.id } }
                        .accessibilityElement()
                        .accessibilityLabel(accessibility(c))
                        .accessibilityAddTraits(.isButton)
                }
                if let i = cols.firstIndex(where: { $0.id == picked }) {
                    let tipW: CGFloat = 210
                    let cx = min(max(slot * (CGFloat(i) + 0.5), tipW / 2), w - tipW / 2)
                    tooltip(cols[i]).frame(width: tipW).offset(x: cx - tipW / 2, y: 4)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
                        .id(cols[i].id)
                } else {
                    Text("Tap a bar").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.Text.tertiary).offset(y: 6)
                }
            }
        }
        .frame(height: tipH + valueH + plotH + faceH)
        .padding(.horizontal, 12).padding(.vertical, 14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Theme.Border.subtle))
        .onAppear { shown = true }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func bar(_ c: AheadColumn) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        switch c.role {
        case .now: shape.fill(LinearGradient(colors: [Color.primary.opacity(0.28), Color.primary.opacity(0.08)], startPoint: .top, endPoint: .bottom))
        case .yours:
            shape.fill(LinearGradient(colors: c.after < 0 ? [AheadHue.shortTop, AheadHue.shortBottom] : [AheadHue.yoursTop, AheadHue.yoursBottom],
                                      startPoint: .top, endPoint: .bottom))
        case .step: shape.fill(LinearGradient(colors: [c.color, c.color.opacity(0.55)], startPoint: .top, endPoint: .bottom))
        }
    }

    private func glow(_ c: AheadColumn) -> Color {
        c.role == .yours ? (c.after < 0 ? AheadHue.shortBottom : Color(hex: 0x6E6BFF)) : c.role == .now ? .clear : c.color
    }

    private func valueColor(_ c: AheadColumn, picked: Bool) -> Color {
        switch c.role {
        case .yours: c.after < 0 ? Theme.Status.heads : Theme.Accent.default
        case .step where c.segment?.isIncome == true: Theme.Money.in
        default: picked ? Theme.Text.primary : Theme.Text.secondary
        }
    }

    private func tooltip(_ c: AheadColumn) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title(c)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.Text.primary).lineLimit(1).minimumScaleFactor(0.8)
            Text(detail(c)).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.Text.secondary).lineLimit(1).minimumScaleFactor(0.8)
            Text(footer(c)).font(Theme.Font.caption).foregroundStyle(Theme.Text.tertiary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Theme.Bg.subtle, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.Border.default))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
    }

    private func title(_ c: AheadColumn) -> String {
        guard let s = c.segment else { return c.label }
        return s.steps.count == 1 ? s.steps[0].name : "\(s.label) · \(s.steps.count)"
    }

    private func detail(_ c: AheadColumn) -> String {
        switch c.role {
        case .now: return c.after.money2
        case .yours: return (c.after < 0 ? -c.after : c.after).money2
        case .step:
            guard let s = c.segment else { return c.value }
            let amount = (s.isIncome ? "+" : "−") + s.amount.money2
            let dates = s.steps.compactMap(\.date)
            guard let first = dates.first else { return amount }
            let day = Calendar.current.isDateInToday(first) ? "today" : first.formatted(.dateTime.weekday(.abbreviated).day())
            return dates.count > 1 ? "\(amount) · from \(day)" : "\(amount) · \(day)"
        }
    }

    private func footer(_ c: AheadColumn) -> String {
        switch c.role {
        case .now: "Where the count starts"
        case .yours: c.after < 0 ? "More is due than you have" : "Spend it, it's not spoken for"
        case .step: "\(c.after.money2) left after"
        }
    }

    private func accessibility(_ c: AheadColumn) -> String {
        "\(title(c)), \(detail(c)). \(footer(c))."
    }
}
