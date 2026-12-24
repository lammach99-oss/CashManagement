import CashCore
import Foundation
import SwiftUI

struct GuillochePattern: View {
    let colorIndex: Int

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let variant = Double(((colorIndex % LedgerColors.noteCount) + LedgerColors.noteCount) % LedgerColors.noteCount)
            let midY = size.height / 2
            let amplitude = Double(size.height) * 0.42
            let freq1 = 30.0 + variant * 5.0
            let freq2 = 95.0 + variant * 9.0
            let step: CGFloat = 6
            let shading = GraphicsContext.Shading.color(LedgerColors.onNote.opacity(0.12))
            let stroke = StrokeStyle(lineWidth: 0.8)

            for k in 0..<13 {
                let kd = Double(k)
                var path = Path()
                var x: CGFloat = 0
                var isFirst = true
                while x <= size.width + step {
                    let xd = Double(x)
                    let y = midY + CGFloat(sin(xd / freq1 + kd * 0.24) * amplitude * cos(xd / freq2 + kd * 0.11))
                    let point = CGPoint(x: x, y: y)
                    if isFirst {
                        path.move(to: point)
                        isFirst = false
                    } else {
                        path.addLine(to: point)
                    }
                    x += step
                }
                context.stroke(path, with: shading, style: stroke)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PocketContainer<Content: View>: View {
    var showsShadow: Bool = true
    var horizontalPadding: CGFloat = 24
    var verticalPadding: CGFloat = 22
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(LedgerColors.pocket)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        LedgerColors.pocketStitch,
                        style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
                    )
                    .padding(8)
                    .allowsHitTesting(false)
            }
            .shadow(
                color: showsShadow ? LedgerColors.pocketShadow : .clear,
                radius: showsShadow ? 10 : 0,
                x: 0,
                y: showsShadow ? -4 : 0
            )
    }
}

struct TactilePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var pressedScale: CGFloat = 0.985
    var pressedOpacity: Double = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1)
            .opacity(configuration.isPressed ? pressedOpacity : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct WalletSegmentedControl<Option: Hashable>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let options: [Option]
    let selection: Option
    let title: (Option) -> String
    let onSelect: (Option) -> Void

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 4) {
                    buttons
                }
            } else {
                HStack(spacing: 4) {
                    buttons
                }
            }
        }
        .padding(4)
        .background(
            LedgerColors.segmentTrack,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    @ViewBuilder
    private var buttons: some View {
        ForEach(options, id: \.self) { option in
            let isSelected = selection == option
            Button {
                onSelect(option)
            } label: {
                Text(title(option))
                    .font(AppFont.labelStrong)
                    .foregroundStyle(isSelected ? LedgerColors.onAccent : .primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.8)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(LedgerColors.accent)
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}

struct GuideStepRow: View {
    @ScaledMetric(relativeTo: .footnote) private var badgeSize: CGFloat = 24
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(verbatim: "\(number)")
                .font(AppFont.labelStrong)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.accent)
                .frame(width: badgeSize, height: badgeSize)
                .background(LedgerColors.accent.opacity(0.12), in: Circle())
                .accessibilityHidden(true)

            Text(text)
                .font(AppFont.body)
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bước \(number): \(text)")
    }
}

struct AmountKeypad: View {
    let keyHeight: CGFloat
    let onKey: (String) -> Void
    let onDelete: () -> Void

    init(
        keyHeight: CGFloat = 58,
        onKey: @escaping (String) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.keyHeight = keyHeight
        self.onKey = onKey
        self.onDelete = onDelete
    }

    private static let digitRows: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"]
    ]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(Self.digitRows, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { key in
                        KeypadKeyButton(label: key, voiceOverLabel: key, height: keyHeight) {
                            onKey(key)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                KeypadKeyButton(label: "000", voiceOverLabel: "Ba số không", height: keyHeight) {
                    onKey("000")
                }

                KeypadKeyButton(label: "0", voiceOverLabel: "0", height: keyHeight) {
                    onKey("0")
                }

                Button(action: onDelete) {
                    Image(systemName: "delete.left")
                        .font(AppFont.key)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: keyHeight, maxHeight: keyHeight)
                        .background(
                            LedgerColors.surface,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.85))
                .accessibilityLabel("Xóa chữ số")
            }
        }
    }
}

private struct KeypadKeyButton: View {
    let label: String
    let voiceOverLabel: String
    let height: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: label)
                .font(AppFont.key)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
                .background(
                    LedgerColors.surface,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.85))
        .accessibilityLabel(voiceOverLabel)
    }
}

struct CalculatorKeypad: View {
    let keyHeight: CGFloat
    let operationsEnabled: Bool
    let onKey: (String) -> Void
    let onOperation: (AmountExpression.Operation) -> Void
    let onDelete: () -> Void
    let onClear: () -> Void

    @State private var clearFeedbackCount = 0

    init(
        keyHeight: CGFloat = 44,
        operationsEnabled: Bool = true,
        onKey: @escaping (String) -> Void,
        onOperation: @escaping (AmountExpression.Operation) -> Void,
        onDelete: @escaping () -> Void,
        onClear: @escaping () -> Void
    ) {
        self.keyHeight = keyHeight
        self.operationsEnabled = operationsEnabled
        self.onKey = onKey
        self.onOperation = onOperation
        self.onDelete = onDelete
        self.onClear = onClear
    }

    var body: some View {
        VStack(spacing: 6) {
            digitRow(["1", "2", "3"], operation: .divide)
            digitRow(["4", "5", "6"], operation: .multiply)
            digitRow(["7", "8", "9"], operation: .subtract)

            HStack(spacing: 6) {
                KeypadKeyButton(label: "000", voiceOverLabel: "Ba số không", height: keyHeight) {
                    onKey("000")
                }

                KeypadKeyButton(label: "0", voiceOverLabel: "0", height: keyHeight) {
                    onKey("0")
                }

                Button(action: onDelete) {
                    Image(systemName: "delete.left")
                        .font(AppFont.key)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: keyHeight, maxHeight: keyHeight)
                        .background(
                            LedgerColors.surface,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.85))
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                        clearFeedbackCount += 1
                        onClear()
                    }
                )
                .accessibilityLabel("Xóa chữ số")
                .accessibilityHint("Giữ để xóa tất cả")
                .accessibilityAction(named: "Xóa tất cả") {
                    clearFeedbackCount += 1
                    onClear()
                }

                CalculatorOperationButton(operation: .add, height: keyHeight, isEnabled: operationsEnabled) {
                    onOperation(.add)
                }
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: clearFeedbackCount)
    }

    private func digitRow(_ keys: [String], operation: AmountExpression.Operation) -> some View {
        HStack(spacing: 6) {
            ForEach(keys, id: \.self) { key in
                KeypadKeyButton(label: key, voiceOverLabel: key, height: keyHeight) {
                    onKey(key)
                }
            }
            CalculatorOperationButton(operation: operation, height: keyHeight, isEnabled: operationsEnabled) {
                onOperation(operation)
            }
        }
    }
}

private struct CalculatorOperationButton: View {
    let operation: AmountExpression.Operation
    let height: CGFloat
    let isEnabled: Bool
    let action: () -> Void

    private var symbol: String {
        switch operation {
        case .add: return "+"
        case .subtract: return "\u{2212}"
        case .multiply: return "×"
        case .divide: return "÷"
        }
    }

    private var voiceOverLabel: String {
        switch operation {
        case .add: return "cộng"
        case .subtract: return "trừ"
        case .multiply: return "nhân"
        case .divide: return "chia"
        }
    }

    var body: some View {
        Button(action: action) {
            Text(verbatim: symbol)
                .font(AppFont.heading)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .foregroundStyle(LedgerColors.accent.opacity(isEnabled ? 1 : 0.35))
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
                .background(
                    LedgerColors.accent.opacity(isEnabled ? 0.14 : 0.06),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.85))
        .disabled(!isEnabled)
        .accessibilityLabel(voiceOverLabel)
    }
}

struct PrivacyEyeButton: View {
    private var privacy: Privacy { Privacy.shared }

    var body: some View {
        let hides = LedgerFormat.hidesAmounts
        Button {
            #if DEBUG
            if DemoScreen.current != nil { return }
            #endif
            privacy.hidesAmounts.toggle()
        } label: {
            Image(systemName: hides ? "eye.slash" : "eye")
                .font(AppFont.body)
                .foregroundStyle(LedgerColors.pocketSecondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.92, pressedOpacity: 0.75))
        .accessibilityLabel(hides ? "Hiện số tiền" : "Che số tiền")
    }
}
