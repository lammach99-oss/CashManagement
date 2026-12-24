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
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isSelected ? LedgerColors.onAccent : .primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 6)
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
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(LedgerColors.accent)
                .frame(width: badgeSize, height: badgeSize)
                .background(LedgerColors.accent.opacity(0.12), in: Circle())
                .accessibilityHidden(true)

            Text(text)
                .font(.body)
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bước \(number): \(text)")
    }
}
