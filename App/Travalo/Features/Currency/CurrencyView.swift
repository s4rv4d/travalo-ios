import SwiftUI
import TripCore

/// The Currency tab: yen to rupees (or back) for a price in a shop, typed on a keypad.
struct CurrencyView: View {
    @State private var model = CurrencyModel()
    @State private var showSettings = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                // The reference table only shows when it fits whole above the keypad; it never
                // renders as a sliver. At the largest text sizes the rest scrolls.
                ViewThatFits(in: .vertical) {
                    content(showTable: true)
                    content(showTable: false)
                    ScrollView { content(showTable: false) }
                }
                .frame(height: geo.size.height, alignment: .top)
            }
            .refreshable { await model.refresh(force: true) }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Keypad(model: model)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                    .background(Color.tvPage)
            }
            .pageBackground()
            .navigationTitle("Convert")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showSettings) { RateSettingsSheet(model: model) }
        }
        .task { await model.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.refresh() } }
        }
        #if DEBUG
        .task { applyDebugScreenshot() }
        #endif
    }

    private func content(showTable: Bool) -> some View {
        VStack(spacing: 10) {
            // The rate in use sits on top, where it stays visible above the keypad.
            RateFooter(model: model)
                .padding(.bottom, -6)
            ConverterCard(model: model)
            OptionsRow(model: model, showSettings: $showSettings)
            QuickAmounts(model: model)
            if showTable { ReferenceTable(model: model) }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    #if DEBUG
    /// `-TravaloScreenshot currency | currencySwapped | currencySettings`: ¥1,280 with tax on.
    private func applyDebugScreenshot() {
        guard let shot = DebugScreenshot.current, shot.isCurrency else { return }
        model.set(1280)
        model.addsTax = true
        model.feePercent = shot == .currencySettings ? 2 : 0
        if shot == .currencySwapped { model.swap() }
        if shot == .currencySettings { showSettings = true }
    }
    #endif
}

// MARK: - Converter

/// The big input, the swap button and the big result.
private struct ConverterCard: View {
    let model: CurrencyModel

    private var yenFirst: Bool { model.direction == .yenToRupee }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(yenFirst ? "Price in yen" : "Amount in rupees").tvOverline()
                Text(model.inputText)
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.tvText)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.2), value: model.amount)
                if let tax = model.taxLine {
                    Text(tax).font(.tvCaption.weight(.medium)).foregroundStyle(Color.tvAmber).monospacedDigit()
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 10)
            .accessibilityElement(children: .combine)

            ZStack {
                Rectangle().fill(Color.tvBorder).frame(height: 1)
                Button {
                    withAnimation(.snappy) { model.swap() }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color.tvAccentText)
                        .frame(width: 40, height: 40)
                        .background(Color.tvRaised, in: Circle())
                        .overlay { Circle().strokeBorder(Color.tvBorder, lineWidth: 1) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Swap yen and rupees")
                .sensoryFeedback(.selection, trigger: model.direction)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(yenFirst ? "In rupees" : "In yen").tvOverline()
                Text(model.resultText)
                    .font(.system(size: 52, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.tvAccentText)
                    .lineLimit(1).minimumScaleFactor(0.4)
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.2), value: model.resultText)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.detailLine).tvSecondaryText().monospacedDigit()
                    if let without = model.withoutFeeLine { Text(without).tvSecondaryText().monospacedDigit() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 12)
            .accessibilityElement(children: .combine)
        }
        .background(Color.tvCard, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
    }
}

// MARK: - Options

/// "+10% tax" and the card fee, side by side; the fee opens the rate and fee sheet.
private struct OptionsRow: View {
    @Bindable var model: CurrencyModel
    @Binding var showSettings: Bool

    var body: some View {
        HStack(spacing: 10) {
            if model.direction == .yenToRupee {
                Toggle(isOn: $model.addsTax.animation(.snappy)) {
                    Text("+10% tax").font(.system(.subheadline).weight(.semibold)).foregroundStyle(Color.tvText)
                }
                .tint(Color.tvAccent)
                .padding(.vertical, 8).padding(.leading, 14).padding(.trailing, 10)
                .background(Color.tvCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
            }
            Button { showSettings = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "creditcard").foregroundStyle(model.feePercent > 0 ? Color.tvAmber : Color.tvSecondary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Card fee").font(.caption).foregroundStyle(Color.tvSecondary)
                        Text(CurrencyConversion.percentText(model.feePercent) + (model.usesCustomRate ? " · own rate" : ""))
                            .font(.system(.subheadline).weight(.semibold)).foregroundStyle(Color.tvText).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "slider.horizontal.3").foregroundStyle(Color.tvAccentText)
                }
                .padding(.vertical, 8).padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color.tvCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Card fee and rate, \(CurrencyConversion.percentText(model.feePercent))")
        }
    }
}

/// ¥100 ... ¥10,000 chips that fill the input.
private struct QuickAmounts: View {
    let model: CurrencyModel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize >= .xxxLarge {
            ScrollView(.horizontal, showsIndicators: false) { chips(fill: false) }
        } else {
            chips(fill: true)
        }
    }

    private func chips(fill: Bool) -> some View {
        HStack(spacing: 8) {
            ForEach(model.chipAmounts, id: \.self) { value in
                Button { model.set(value) } label: {
                    Text(model.direction == .yenToRupee ? CurrencyConversion.yenText(value) : CurrencyConversion.rupeeText(value))
                        .font(.system(.footnote, design: .rounded).weight(.semibold)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(model.amount == value ? Color.tvText : Color.tvSecondary)
                        .frame(maxWidth: fill ? .infinity : nil, minHeight: 36)
                        .padding(.horizontal, fill ? 0 : 14)
                        .background(model.amount == value ? Color.tvAccentSurface : Color.tvCard, in: Capsule())
                        .overlay { Capsule().strokeBorder(model.amount == value ? Color.tvAccentText.opacity(0.7) : Color.tvBorder, lineWidth: 1) }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Reference

private struct ReferenceTable: View {
    let model: CurrencyModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("At this rate").tvOverline()
                Spacer()
                if model.addsTax && model.direction == .yenToRupee { Text("with tax").tvSecondaryText() }
                if model.feePercent > 0 { Text("with fee").tvSecondaryText() }
            }
            .padding(.bottom, 8)
            ForEach(Array(model.chipAmounts.enumerated()), id: \.element) { index, value in
                let row = model.referenceRow(value)
                if index > 0 { Divider().overlay(Color.tvHairline) }
                HStack {
                    Text(row.from).foregroundStyle(Color.tvSecondary)
                    Spacer()
                    Text(row.to).foregroundStyle(Color.tvText)
                }
                .font(.system(.callout, design: .rounded).weight(.semibold)).monospacedDigit()
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            }
        }
        .card(padding: 14)
    }
}

/// The rate and how old it is, with a refresh button (at the top of the tab).
private struct RateFooter: View {
    let model: CurrencyModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: model.status == .offline ? "wifi.slash" : (model.usesCustomRate ? "pencil" : "building.columns"))
                .imageScale(.small)
                .foregroundStyle(model.status == .offline ? Color.tvAmber : Color.tvSecondary)
            Text(model.rateLine).tvSecondaryText().monospacedDigit().fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                Task { await model.refresh(force: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.tvAccentText)
                    .opacity(model.status == .loading ? 0.4 : 1)
                    .frame(width: 44, height: 32)
                    .contentShape(Rectangle())
            }
            .disabled(model.status == .loading)
            .accessibilityLabel("Refresh the rate")
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - Keypad

private struct Keypad: View {
    let model: CurrencyModel
    private let spacing: CGFloat = 7

    var body: some View {
        Grid(horizontalSpacing: spacing, verticalSpacing: spacing) {
            GridRow { digit(7); digit(8); digit(9); action("delete.left", key: .backspace, label: "Delete") }
            GridRow { digit(4); digit(5); digit(6); action("C", key: .clear, label: "Clear", tint: .tvWarning) }
            GridRow { digit(1); digit(2); digit(3); text("00", key: .doubleZero) }
            GridRow {
                key("0", key: .digit(0)).gridCellColumns(2)
                key("000", key: .tripleZero).gridCellColumns(2)
            }
        }
        .sensoryFeedback(.selection, trigger: model.amount)
    }

    private func digit(_ d: Int) -> some View { key(String(d), key: .digit(d)) }
    private func text(_ title: String, key k: CurrencyConversion.Key) -> some View { key(title, key: k) }

    private func action(_ symbolOrLetter: String, key k: CurrencyConversion.Key, label: String, tint: Color = .tvSecondary) -> some View {
        Button { model.press(k) } label: {
            Group {
                if symbolOrLetter.count == 1, symbolOrLetter.first!.isLetter {
                    Text(symbolOrLetter).font(.system(.title3, design: .rounded).weight(.bold))
                } else {
                    Image(systemName: symbolOrLetter).font(.system(size: 20, weight: .semibold))
                }
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color.tvPage, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
        }
        .buttonStyle(KeyStyle())
        .accessibilityLabel(label)
    }

    private func key(_ title: String, key k: CurrencyConversion.Key) -> some View {
        Button { model.press(k) } label: {
            Text(title)
                .font(.system(title.count > 1 ? .title3 : .title2, design: .rounded).weight(.semibold))
                .foregroundStyle(Color.tvText)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color.tvCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
        }
        .buttonStyle(KeyStyle())
    }
}

private struct KeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

// MARK: - Rate and fee settings

struct RateSettingsSheet: View {
    @Bindable var model: CurrencyModel
    @State private var customText = ""
    @FocusState private var customFocused: Bool

    private let feePresets: [Double] = [0, 2, 3.5]

    var body: some View {
        FormSheet(title: "Rate and fees", confirmTitle: nil, cancelTitle: "Done") {
            SettingsCard(icon: "creditcard", title: "Card or forex fee", tint: .tvAmber) {
                Text("What your card or forex provider adds on top of the rate. Saved on this phone.")
                    .font(.caption).foregroundStyle(Color.tvSecondary).fixedSize(horizontal: false, vertical: true)
                ChipFlow(spacing: 8) {
                    ForEach(feePresets, id: \.self) { value in
                        Chip(title: CurrencyConversion.percentText(value), tint: .tvAmber, selected: model.feePercent == value) {
                            withAnimation(.snappy) { model.feePercent = value }
                        }
                    }
                }
                feeStepper
            }
            SettingsCard(icon: "pencil", title: "Your own rate",
                         pill: model.usesCustomRate ? (text: "In use", color: .tvGreen, icon: nil) : nil) {
                Text("Use the rate on your forex card instead of the live one. Rupees for one yen.")
                    .font(.caption).foregroundStyle(Color.tvSecondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Text("¥1 = ₹").foregroundStyle(Color.tvSecondary)
                        TextField("", text: $customText, prompt: tvPrompt(CurrencyConversion.rateText(model.stored.rate)))
                            .keyboardType(.decimalPad)
                            .focused($customFocused)
                            .foregroundStyle(Color.tvText)
                            .font(.system(.body, design: .rounded).weight(.semibold)).monospacedDigit()
                    }
                    .tvField(focused: customFocused)
                    Button("Use") { applyCustom() }
                        .buttonStyle(.tvSecondaryCompact)
                        .disabled(parsedCustom == nil)
                }
                if model.usesCustomRate {
                    Button { model.useLiveRate(); customText = "" } label: {
                        Label("Back to the live rate", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(.tvSecondary)
                }
            }
            SettingsCard(icon: "building.columns", title: "Live rate") {
                Text(model.rateLine).font(.tvBody).foregroundStyle(Color.tvText).monospacedDigit()
                FormNote(symbol: "info.circle", text: "A European Central Bank reference rate, updated on working days. It is not what a shop or card will charge, which is why the fee is there.")
            }
        }
        .toolbar { ToolbarItem(placement: .keyboard) { Button("Done") { customFocused = false } } }
        .presentationDetents([.large])
        .onAppear { if let own = model.customRate { customText = CurrencyConversion.rateText(own) } }
    }

    private var parsedCustom: Double? {
        let value = Double(customText.replacingOccurrences(of: ",", with: "."))
        guard let value, value > 0, value < 10 else { return nil }
        return value
    }

    private func applyCustom() {
        guard let value = parsedCustom else { return }
        model.customRate = value
        customFocused = false
    }

    /// A fee in steps of 0.5%, for a rate that is not one of the chips.
    private var feeStepper: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Fee").tvOverline()
                Text(CurrencyConversion.percentText(model.feePercent))
                    .font(.tvTime(.title3)).monospacedDigit().foregroundStyle(Color.tvText)
                    .contentTransition(.numericText(value: model.feePercent))
            }
            Spacer(minLength: 8)
            stepButton("minus", enabled: model.feePercent > 0) { model.feePercent = max(0, model.feePercent - 0.5) }
            stepButton("plus", enabled: model.feePercent < 10) { model.feePercent = min(10, model.feePercent + 0.5) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Fee")
        .accessibilityValue(CurrencyConversion.percentText(model.feePercent))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.feePercent = min(10, model.feePercent + 0.5)
            case .decrement: model.feePercent = max(0, model.feePercent - 0.5)
            @unknown default: break
            }
        }
    }

    private func stepButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy, action) } label: {
            Image(systemName: symbol)
                .font(.system(.body).weight(.bold))
                .foregroundStyle(enabled ? Color.tvAccentText : Color.tvSecondary.opacity(0.4))
                .frame(width: 44, height: 44)
                .background(Color.tvRaised, in: Circle())
                .overlay { Circle().strokeBorder(Color.tvBorder, lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}
