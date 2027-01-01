import SwiftUI

/// Points in the original, front-facing MeasurementFigure artwork. The wearer's left
/// is on the right of the picture, even when the interface uses right-to-left layout.
struct TapePosition: Equatable {
    static let artwork = CGRect(x: 0, y: 0, width: 887, height: 1774)
    let start: CGPoint
    let end: CGPoint
    let closeUp: CGRect

    init(_ left: CGFloat, _ right: CGFloat, y: CGFloat, tilt: CGFloat = 0,
         cropX: CGFloat, cropY: CGFloat, side: CGFloat) {
        start = CGPoint(x: left, y: y - tilt)
        end = CGPoint(x: right, y: y + tilt)
        closeUp = CGRect(x: cropX, y: cropY, width: side, height: side)
    }

    func distance(to point: CGPoint) -> CGFloat {
        let x = min(end.x, max(start.x, point.x))
        let fraction = (x - start.x) / (end.x - start.x)
        let y = start.y + fraction * (end.y - start.y)
        return hypot(point.x - x, point.y - y)
    }
}

extension BodyPart {
    var tapePosition: TapePosition {
        switch self {
        case .neck:          .init(374, 507, y: 264, cropX: 208, cropY: 0, side: 468)
        case .shoulders:     .init(221, 661, y: 386, cropX: 146, cropY: 120, side: 590)
        case .chest:         .init(295, 586, y: 458, cropX: 146, cropY: 120, side: 590)
        case .waist:         .init(322, 559, y: 596, cropX: 168, cropY: 352, side: 545)
        case .abdomen:       .init(302, 582, y: 668, cropX: 168, cropY: 352, side: 545)
        case .hips:          .init(252, 629, y: 853, cropX: 146, cropY: 534, side: 590)
        case .leftUpperArm:  .init(579, 666, y: 457, tilt: -7, cropX: 394, cropY: 238, side: 452)
        case .rightUpperArm: .init(215, 302, y: 457, tilt: 7, cropX: 36, cropY: 238, side: 452)
        case .leftThigh:     .init(454, 620, y: 982, cropX: 187, cropY: 725, side: 506)
        case .rightThigh:    .init(259, 426, y: 982, cropX: 187, cropY: 725, side: 506)
        case .leftCalf:      .init(486, 608, y: 1355, cropX: 180, cropY: 1100, side: 518)
        case .rightCalf:     .init(266, 388, y: 1355, cropX: 180, cropY: 1100, side: 518)
        }
    }

    /// Pick the nearest band when the tap areas around two adjacent sites overlap.
    static func nearest(to point: CGPoint, within tolerance: CGFloat) -> BodyPart? {
        let nearest = allCases.min { $0.tapePosition.distance(to: point) < $1.tapePosition.distance(to: point) }
        guard let nearest, nearest.tapePosition.distance(to: point) <= tolerance else { return nil }
        return nearest
    }
}

/// Use the same artwork and tape path for the detail in the entry form and the full guide.
private struct TapeFigure: View {
    let part: BodyPart
    var closeUp = false

    var body: some View {
        let position = part.tapePosition
        let crop = closeUp ? position.closeUp : TapePosition.artwork
        Canvas { context, size in
            let scale = size.width / crop.width
            guard scale.isFinite, scale > 0 else { return }
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -crop.minX, y: -crop.minY)
            context.draw(Image(.measurementFigure), in: TapePosition.artwork)
            drawTape(position, in: &context, scale: scale)
        }
        .clipped()
        .accessibilityHidden(true)
    }

    /// A bowed ribbon with a white edge and graduations stays legible without relying on color.
    private func drawTape(_ band: TapePosition, in context: inout GraphicsContext, scale: CGFloat) {
        let length = band.end.x - band.start.x
        let thickness = 7 / scale
        let bow = min(thickness * 0.5, length * 0.045)
        func point(_ fraction: CGFloat, _ offset: CGFloat) -> CGPoint {
            CGPoint(x: band.start.x + fraction * length,
                    y: band.start.y + fraction * (band.end.y - band.start.y)
                        + offset * thickness + bow * (4 * fraction * (1 - fraction) - 0.5))
        }

        var path = Path()
        path.move(to: point(0, -0.5))
        path.addQuadCurve(to: point(1, -0.5), control: point(0.5, -0.5 + bow / thickness))
        path.addLine(to: point(1, 0.5))
        path.addQuadCurve(to: point(0, 0.5), control: point(0.5, 0.5 + bow / thickness))
        path.closeSubpath()
        context.stroke(path, with: .color(.white), lineWidth: 2 / scale)
        let edge = Color(red: 0.72, green: 0.04, blue: 0.19)
        let gradient = Gradient(colors: [edge, .accentColor, .accentColor, edge])
        context.fill(path, with: .linearGradient(gradient, startPoint: band.start, endPoint: band.end))

        var ticks = Path()
        let count = max(4, Int(length * scale / 3.5))
        for index in 1..<count {
            let fraction = CGFloat(index) / CGFloat(count)
            ticks.move(to: point(fraction, -0.5))
            ticks.addLine(to: point(fraction, index.isMultiple(of: 4) ? 0.16 : -0.16))
        }
        context.stroke(ticks, with: .color(.white), lineWidth: 0.85 / scale)
    }
}

struct MeasurementDiagramRow: View {
    let part: BodyPart
    var onSelect: ((BodyPart) -> Void)?
    @State private var showsGuide = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let side: CGFloat = typeSize.isAccessibilitySize ? 144 : 104
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 16))
        Button {
            showsGuide = true
        } label: {
            layout {
                TapeFigure(part: part, closeUp: true)
                    .frame(width: side, height: side)
                    .background(Color(uiColor: .secondarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 8) {
                    Text(part.placement)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Label("View diagram", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.tint)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .accessibilityLabel("View \(part.name) diagram")
        .accessibilityValue(part.placement)
        .sheet(isPresented: $showsGuide) {
            MeasurementGuide(part: part, onSelect: onSelect)
        }
    }
}

/// Browsing the guide has no effect on the form until the user explicitly chooses a measurement.
private struct MeasurementGuide: View {
    @State private var selection: BodyPart
    let onSelect: ((BodyPart) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    init(part: BodyPart, onSelect: ((BodyPart) -> Void)?) {
        _selection = State(initialValue: part)
        self.onSelect = onSelect
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if typeSize > .xLarge {
                        Picker("Body Part", selection: $selection) {
                            ForEach(BodyPart.allCases) { Text($0.name).tag($0) }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("MeasurementGuidePartPicker")
                        TapeFigure(part: selection)
                            .frame(width: 170, height: 340)
                    } else {
                        Text("Tap a label or the figure to move the tape.\nUse your own left and right.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        BodyMap(selection: $selection)
                            .frame(maxWidth: 424)
                    }
                    VStack(spacing: 6) {
                        Text(selection.name).font(.title2.bold())
                        Text(selection.placement).fixedSize(horizontal: false, vertical: true)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    if let onSelect {
                        Button("Measure \(selection.name)") {
                            onSelect(selection)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("Measurement Guide")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }
}

private struct BodyMap: View {
    @Binding var selection: BodyPart

    /// Stagger adjoining labels so chest and upper arm, and waist and abdomen, remain distinct.
    private func labelPosition(for part: BodyPart) -> (leading: Bool, y: CGFloat) {
        switch part {
        case .neck:          (true, 0.075)
        case .shoulders:     (false, 0.145)
        case .chest:         (true, 0.185)
        case .leftUpperArm:  (false, 0.295)
        case .rightUpperArm: (true, 0.295)
        case .waist:         (false, 0.405)
        case .abdomen:       (true, 0.405)
        case .hips:          (false, 0.515)
        case .leftThigh:     (false, 0.625)
        case .rightThigh:    (true, 0.625)
        case .leftCalf:      (false, 0.78)
        case .rightCalf:     (true, 0.78)
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let figureWidth = min(size.width * 0.56, size.height / 2)
            let scale = figureWidth / TapePosition.artwork.width
            let labelWidth = size.width * 0.25
            ZStack {
                TapeFigure(part: selection)
                    .frame(width: figureWidth, height: figureWidth * 2)
                    .contentShape(Rectangle())
                    .onTapGesture { point in
                        guard scale > 0 else { return }
                        let artworkPoint = CGPoint(x: point.x / scale, y: point.y / scale)
                        if let part = BodyPart.nearest(to: artworkPoint, within: 22 / scale) {
                            selection = part
                        }
                    }
                ForEach(BodyPart.allCases) { part in
                    let anchor = labelPosition(for: part)
                    let band = part.tapePosition
                    let tip = anchor.leading ? band.start : band.end
                    let end = CGPoint(x: (size.width - figureWidth) / 2 + tip.x * scale,
                                      y: size.height / 2 + (tip.y - TapePosition.artwork.midY) * scale)
                    let start = CGPoint(x: anchor.leading ? labelWidth : size.width - labelWidth,
                                        y: anchor.y * size.height)
                    let selected = selection == part
                    let color = selected ? Color.accentColor : Color.secondary
                    Path { path in
                        path.move(to: start)
                        path.addLine(to: end)
                    }
                    .stroke(color.opacity(selected ? 1 : 0.55), lineWidth: selected ? 2 : 1)
                    .allowsHitTesting(false)
                    Circle()
                        .fill(color)
                        .frame(width: selected ? 8 : 5, height: selected ? 8 : 5)
                        .overlay(Circle().stroke(.background, lineWidth: 1))
                        .position(end)
                        .allowsHitTesting(false)
                    Button {
                        selection = part
                    } label: {
                        Text(part.name.replacingOccurrences(of: " Upper Arm", with: "\nUpper Arm"))
                            .font(.subheadline.weight(selected ? .bold : .medium))
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                            .multilineTextAlignment(.center)
                            .frame(width: labelWidth, height: 44)
                            .background(selected ? Color.accentColor.opacity(0.14) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 13))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .position(x: anchor.leading ? labelWidth / 2 : size.width - labelWidth / 2, y: start.y)
                    .accessibilityLabel(part.name)
                    .accessibilityValue(part.placement)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .frame(height: 426)
        .environment(\.layoutDirection, .leftToRight)
    }
}
