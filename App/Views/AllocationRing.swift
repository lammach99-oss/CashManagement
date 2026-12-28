import CashCore
import SwiftUI

extension AssetSnapshot: AllocationAsset {}

struct AllocationRing: View {
    private typealias Ring = Allocation<AssetSnapshot>
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected: Ring.ID?

    let assets: [AssetSnapshot]

    var body: some View {
        let ring = Ring(assets, selected: selected)
        VStack(spacing: 0) {
            if let center = ring.center {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 12))
                    : AnyLayout(HStackLayout(spacing: 18))
                layout {
                    drawing(ring, center: center)
                    VStack(spacing: 0) {
                        ForEach(ring.slices) { slice in
                            legendRow(slice, ring: ring)
                        }
                    }
                    .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 320)
                }
                .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .center : .leading)
                .padding(.top, 20)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Tỷ trọng tài sản")
                #if DEBUG
                .onAppear {
                    if DemoScreen.variant == .walletRing {
                        selected = ring.slices.dropFirst().first?.id
                    }
                }
                #endif
            }
        }
        // A card that leaves the ring must not come back selected.
        .onChange(of: ring.selected) { _, visible in
            selected = visible
        }
    }

    private func drawing(_ ring: Ring, center: Ring.Slice) -> some View {
        ZStack {
            ForEach(ring.slices) { slice in
                Circle()
                    .trim(from: slice.start, to: slice.end)
                    .stroke(color(slice), lineWidth: Ring.lineWidth)
                    .padding(Ring.lineWidth / 2)
                    .rotationEffect(.degrees(-90))
                    .opacity(ring.selected == nil || ring.selected == slice.id ? 1 : (colorScheme == .dark ? 0.55 : 0.35))
            }
            VStack(spacing: 2) {
                Text(verbatim: center.percentText)
                    .font(AppFont.subtotal)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.action)
                    .lineLimit(1)
                Text(verbatim: center.asset?.name ?? "Các thẻ khác")
                    .font(AppFont.caption)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .dynamicTypeSize(...DynamicTypeSize.large)
            .frame(width: 76, height: 60)
        }
        .frame(width: Ring.diameter, height: Ring.diameter)
        .contentShape(Circle())
        .onTapGesture { point in
            let radius = Ring.diameter / 2
            if let id = ring.hit(x: Double(point.x) - radius, y: Double(point.y) - radius) {
                toggle(id, in: ring)
            }
        }
        .accessibilityHidden(true)
    }

    private func legendRow(_ slice: Ring.Slice, ring: Ring) -> some View {
        let name = slice.asset?.name ?? "Các thẻ khác"
        let selected = ring.selected == slice.id
        let spoken = slice.percent == 0 ? "dưới 1 phần trăm" : "\(slice.percent) phần trăm"
        return Button {
            toggle(slice.id, in: ring)
        } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(color(slice))
                    .frame(width: 10, height: 10)
                Text(verbatim: name)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: slice.percentText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
            .font(selected ? AppFont.table.weight(.semibold) : AppFont.table)
            .foregroundStyle(ring.selected == nil || selected ? LedgerColors.action : LedgerColors.secondaryText)
            .padding(.vertical, typeSize.isAccessibilitySize ? 6 : 0)
            // Few rows share the height of the ring; many stay compact.
            .frame(minHeight: typeSize.isAccessibilitySize ? 44 : max(36, CGFloat(Ring.diameter) / CGFloat(ring.slices.count)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name), \(spoken)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func color(_ slice: Ring.Slice) -> Color {
        guard let asset = slice.asset else { return LedgerColors.secondaryText }
        return LedgerColors.note(asset.colorIndex)
    }

    private func toggle(_ id: Ring.ID, in ring: Ring) {
        var updated = ring
        updated.toggle(id)
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            selected = updated.selected
        }
    }
}
