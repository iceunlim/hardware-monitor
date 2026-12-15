import SwiftUI

private func drawAreaLine(
    values: [Double],
    top: Double,
    in context: inout GraphicsContext,
    size: CGSize,
    color: Color,
    lineWidth: CGFloat,
    fillTopOpacity: Double
) {
    guard values.count > 1, top > 0 else { return }
    let step = size.width / CGFloat(values.count - 1)
    var line = Path()
    var area = Path()
    area.move(to: CGPoint(x: 0, y: size.height))

    for (index, value) in values.enumerated() {
        let point = CGPoint(x: CGFloat(index) * step,
                            y: size.height - min(max(value, 0) / top, 1) * size.height)
        if index == 0 {
            line.move(to: point)
        } else {
            line.addLine(to: point)
        }
        area.addLine(to: point)
    }
    area.addLine(to: CGPoint(x: size.width, y: size.height))
    area.closeSubpath()

    context.fill(area, with: .linearGradient(
        Gradient(colors: [color.opacity(fillTopOpacity), color.opacity(0.02)]),
        startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
    context.stroke(line, with: .color(color.opacity(0.95)),
                   style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))
}

/// Filled history line. Values are normalised against `ceiling` when given so
/// a usage series does not jump every tick, or against their own maximum for
/// bursty series such as network throughput.
struct Sparkline: View {
    var values: [Double]
    var color: Color
    var ceiling: Double? = nil
    var lineWidth: CGFloat = 1.6

    var body: some View {
        Canvas { context, size in
            guard let top = scale else { return }
            drawAreaLine(values: values, top: top, in: &context, size: size,
                         color: color, lineWidth: lineWidth, fillTopOpacity: 0.34)
        }
    }

    private var scale: Double? {
        if let ceiling, ceiling > 0 { return ceiling }
        let peak = values.max() ?? 0
        return peak > 0 ? peak * 1.15 : nil
    }
}

/// Two histories in one strip: utilisation as a filled area on a fixed 0…100
/// scale, temperature as a bare line on its own snapped scale, so a hot idle
/// machine and a cool busy one both read clearly.
struct DualSparkline: View {
    var usage: [Double]
    var temperature: [Double]
    var usageColor: Color

    var body: some View {
        Canvas { context, size in
            drawAreaLine(values: usage, top: 100, in: &context, size: size,
                         color: usageColor, lineWidth: 1.5, fillTopOpacity: 0.30)

            guard temperature.count > 1 else { return }
            let range = tempRange
            let step = size.width / CGFloat(temperature.count - 1)
            var line = Path()
            for (index, value) in temperature.enumerated() {
                let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                let point = CGPoint(x: CGFloat(index) * step,
                                    y: size.height - min(max(fraction, 0), 1) * size.height)
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            context.stroke(line, with: .color(Accent.thermal.opacity(0.95)),
                           style: StrokeStyle(lineWidth: 1.4, lineJoin: .round, dash: [4, 3]))
            if let last = temperature.last {
                let fraction = (last - range.lowerBound) / (range.upperBound - range.lowerBound)
                let point = CGPoint(x: size.width,
                                    y: size.height - min(max(fraction, 0), 1) * size.height)
                context.fill(Path(ellipseIn: CGRect(x: point.x - 2, y: point.y - 2,
                                                    width: 4, height: 4)),
                             with: .color(Accent.thermal))
            }
        }
    }

    private var tempRange: ClosedRange<Double> {
        guard let lo = temperature.min(), let hi = temperature.max() else { return 30...70 }
        let lower = max(0, ((lo - 4) / 10).rounded(.down) * 10)
        let span = max(40, ((hi + 4 - lower) / 40).rounded(.up) * 40)
        let upper = min(120, lower + span)
        return max(0, upper - span)...upper
    }
}

/// Dot + caption used for legends above charts and under segmented bars.
struct MiniLegend: View {
    let color: Color
    let text: String
    var dotSize: CGFloat = 4
    var spacing: CGFloat = 4

    var body: some View {
        HStack(spacing: spacing) {
            Circle().fill(color).frame(width: dotSize, height: dotSize)
            Text(text)
                .font(.mono(TypeScale.caption))
                .lineLimit(1)
                .foregroundStyle(.secondary)
        }
    }
}

/// Circular gauge — the headline utilisation number sits inside it.
struct UsageRing: View {
    var percent: Double
    var color: Color
    var lineWidth: CGFloat = 5
    var label: String

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(color.opacity(0.18), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(max(percent / 100, 0), 1))
                .stroke(AngularGradient(colors: [color.opacity(0.55), color], center: .center),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth(duration: 0.45), value: percent)
            VStack(spacing: -1) {
                Text(label)
                    .font(.mono(TypeScale.ring, .semibold))
            }
        }
    }
}

/// Horizontal 0…100 bar, used for VRAM, memory segments and peripheral batteries.
struct LevelBar: View {
    var fraction: Double
    var color: Color
    var height: CGFloat = 5
    var trackColor: Color? = nil
    var minFillWidth: CGFloat = 0
    var animated: Bool = true

    var body: some View {
        GeometryReader { proxy in
            let clamped = max(0, min(1, fraction))
            let width = minFillWidth > 0
                ? max(minFillWidth, clamped * proxy.size.width)
                : clamped * proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(trackColor ?? color.opacity(0.18))
                Capsule()
                    .fill(color)
                    .frame(width: width)
                    .animation(animated ? .smooth(duration: 0.4) : nil, value: fraction)
            }
        }
        .frame(height: height)
    }
}
