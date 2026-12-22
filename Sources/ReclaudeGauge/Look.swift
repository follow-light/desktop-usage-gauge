import SwiftUI

private func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }

/// The armour's paint job. Picked from the menu bar; the widget is rebuilt when it changes.
enum Skin: String, CaseIterable {
    /// White armour, navy cockpit, yellow readouts.
    case mecha
    /// Purple armour with fluorescent green trim, a black cockpit and orange command-room readouts.
    case eva
    /// Matte black armour with lime lines and silver edging; the dark-samurai look.
    case bujin
    /// Crimson armour, a gold helmet and trim, ice-blue visor and core.
    case huolin
    /// Soft rose armour with a berry cockpit and champagne details.
    case sakura
    /// Lavender armour with a plum cockpit and mint status accents.
    case lavender
    /// Fresh mint armour with a deep teal cockpit and coral trim.
    case mint

    nonisolated(unsafe) static var current = Skin(rawValue: UserDefaults.standard.string(forKey: "skin") ?? "") ?? .mecha

    var title: String {
        switch self {
        case .mecha: return "白色机甲"
        case .eva: return "EVA 紫绿"
        case .bujin: return "漆黑武士"
        case .huolin: return "火麟飞 赤金"
        case .sakura: return "樱花粉"
        case .lavender: return "薰衣草紫"
        case .mint: return "薄荷青"
        }
    }

    struct Palette {
        var accent, tick, over, roomy, text: Color
        var armor: [Color]              // top → bottom
        var armorEdge: Color            // catch-light just inside the outline
        var panelLight: Color           // the light edge under each engraved line
        var vent: Color
        var trim: Color                 // the small piece on the top plate
        var flank: [Color]              // the panel down the left side
        var stripe: (Color, Color)      // hazard stripe: ground, bars
        var bolt: [Color]
        var display: [Color]
    }

    var palette: Palette {
        switch self {
        case .mecha:
            return Palette(
                accent: rgb(1.0, 0.80, 0.20), tick: .white.opacity(0.5),
                over: rgb(0.98, 0.60, 0.20), roomy: rgb(0.13, 0.83, 0.93), text: .white,
                armor: [Color(white: 0.97), rgb(0.80, 0.82, 0.86)],
                armorEdge: .white.opacity(0.9), panelLight: .white.opacity(0.8),
                vent: Color(white: 0.22), trim: rgb(0.86, 0.16, 0.18),
                flank: [rgb(0.22, 0.40, 0.85), rgb(0.10, 0.22, 0.58)],
                stripe: (rgb(1.0, 0.78, 0.12), Color(white: 0.12)),
                bolt: [Color(white: 0.95), Color(white: 0.55)],
                display: [rgb(0.10, 0.14, 0.25), rgb(0.03, 0.05, 0.11)])
        case .eva:
            return Palette(
                accent: rgb(1.0, 0.55, 0.10), tick: rgb(1.0, 0.55, 0.10).opacity(0.55),
                over: rgb(1.0, 0.30, 0.25), roomy: rgb(0.62, 1.0, 0.24), text: rgb(1.0, 0.94, 0.86),
                armor: [rgb(0.50, 0.32, 0.72), rgb(0.24, 0.12, 0.40)],
                armorEdge: rgb(0.85, 0.75, 1.0).opacity(0.55), panelLight: rgb(0.85, 0.75, 1.0).opacity(0.35),
                vent: rgb(0.10, 0.05, 0.16), trim: rgb(0.62, 1.0, 0.24),
                flank: [rgb(0.70, 1.0, 0.30), rgb(0.36, 0.72, 0.10)],
                stripe: (rgb(1.0, 0.50, 0.08), rgb(0.08, 0.04, 0.10)),
                bolt: [rgb(0.80, 0.70, 0.92), rgb(0.30, 0.18, 0.42)],
                display: [rgb(0.07, 0.04, 0.10), rgb(0.01, 0.01, 0.02)])
        case .bujin:
            // Sampled from the figure: matte black, lime lines, silver edging and bolts. No red anywhere.
            let lime = rgb(0.80, 0.90, 0.16), silver = rgb(0.87, 0.87, 0.89)
            return Palette(
                accent: lime, tick: lime.opacity(0.45),
                over: silver, roomy: rgb(0.45, 0.85, 0.92), text: rgb(0.94, 0.95, 0.96),
                armor: [rgb(0.17, 0.17, 0.18), rgb(0.05, 0.05, 0.06)],
                armorEdge: silver.opacity(0.85), panelLight: silver.opacity(0.3),
                vent: rgb(0.01, 0.01, 0.01), trim: lime,
                flank: [lime, rgb(0.55, 0.66, 0.06)],
                stripe: (lime, rgb(0.05, 0.05, 0.06)),
                bolt: [rgb(0.96, 0.96, 0.98), rgb(0.45, 0.46, 0.50)],
                display: [rgb(0.07, 0.08, 0.07), rgb(0.01, 0.01, 0.01)])
        case .huolin:
            // Crimson armour, gold helmet and trim, silver arm plates, ice-blue visor and chest core.
            let gold = rgb(0.98, 0.76, 0.24)
            return Palette(
                accent: gold, tick: gold.opacity(0.5),
                over: rgb(1.0, 0.42, 0.24), roomy: rgb(0.36, 0.88, 0.98), text: rgb(1.0, 0.96, 0.90),
                armor: [rgb(0.84, 0.15, 0.15), rgb(0.40, 0.04, 0.06)],
                armorEdge: gold.opacity(0.7), panelLight: .white.opacity(0.22),
                vent: rgb(0.08, 0.02, 0.02), trim: gold,
                flank: [rgb(0.93, 0.94, 0.96), rgb(0.55, 0.57, 0.62)],
                stripe: (gold, rgb(0.14, 0.03, 0.03)),
                bolt: [rgb(1.0, 0.90, 0.55), rgb(0.58, 0.38, 0.10)],
                display: [rgb(0.11, 0.03, 0.04), rgb(0.02, 0.0, 0.01)])
        case .sakura:
            // Soft rose armour, berry cockpit and champagne details.
            let champagne = rgb(1.0, 0.78, 0.46)
            return Palette(
                accent: champagne, tick: champagne.opacity(0.5),
                over: rgb(1.0, 0.38, 0.46), roomy: rgb(0.30, 0.88, 0.82),
                text: rgb(1.0, 0.96, 0.97),
                armor: [rgb(1.0, 0.84, 0.89), rgb(0.82, 0.42, 0.57)],
                armorEdge: .white.opacity(0.9), panelLight: .white.opacity(0.7),
                vent: rgb(0.28, 0.05, 0.12), trim: rgb(1.0, 0.42, 0.64),
                flank: [rgb(1.0, 0.68, 0.79), rgb(0.70, 0.22, 0.42)],
                stripe: (champagne, rgb(0.28, 0.04, 0.10)),
                bolt: [rgb(1.0, 0.96, 0.95), rgb(0.60, 0.40, 0.47)],
                display: [rgb(0.20, 0.04, 0.11), rgb(0.06, 0.01, 0.03)])
        case .lavender:
            // Lavender armour, plum cockpit and mint status accents.
            let lilac = rgb(0.88, 0.74, 1.0)
            return Palette(
                accent: lilac, tick: lilac.opacity(0.5),
                over: rgb(1.0, 0.48, 0.66), roomy: rgb(0.45, 0.92, 0.82),
                text: rgb(0.97, 0.94, 1.0),
                armor: [rgb(0.82, 0.73, 0.98), rgb(0.40, 0.27, 0.66)],
                armorEdge: .white.opacity(0.82), panelLight: lilac.opacity(0.6),
                vent: rgb(0.12, 0.04, 0.20), trim: rgb(0.54, 1.0, 0.82),
                flank: [rgb(0.73, 0.56, 1.0), rgb(0.35, 0.20, 0.70)],
                stripe: (lilac, rgb(0.15, 0.04, 0.24)),
                bolt: [rgb(1.0, 0.94, 1.0), rgb(0.46, 0.34, 0.66)],
                display: [rgb(0.12, 0.06, 0.23), rgb(0.03, 0.01, 0.08)])
        case .mint:
            // Fresh mint armour, deep teal cockpit and coral trim.
            let gold = rgb(0.98, 0.80, 0.32)
            return Palette(
                accent: gold, tick: gold.opacity(0.5),
                over: rgb(1.0, 0.42, 0.40), roomy: rgb(0.30, 0.92, 0.72),
                text: rgb(0.94, 1.0, 0.97),
                armor: [rgb(0.78, 1.0, 0.92), rgb(0.24, 0.63, 0.58)],
                armorEdge: .white.opacity(0.86), panelLight: rgb(0.76, 1.0, 0.92).opacity(0.6),
                vent: rgb(0.02, 0.16, 0.16), trim: rgb(1.0, 0.44, 0.52),
                flank: [rgb(0.46, 1.0, 0.84), rgb(0.12, 0.55, 0.55)],
                stripe: (gold, rgb(0.02, 0.16, 0.16)),
                bolt: [rgb(0.96, 1.0, 0.98), rgb(0.40, 0.62, 0.58)],
                display: [rgb(0.03, 0.16, 0.18), rgb(0.01, 0.05, 0.08)])
        }
    }
}

/// The instrument's look; colours come from the current skin.
enum Look {
    static var palette: Skin.Palette { Skin.current.palette }
    /// Small text, badges, the seconds sweep.
    static var accent: Color { palette.accent }
    static var tick: Color { palette.tick }
    /// Ahead of plan.
    static var over: Color { palette.over }
    /// Well behind plan, and the week's share mark: there's room to use more.
    static var roomy: Color { palette.roomy }
    /// Headline numbers and the plan needle.
    static var text: Color { palette.text }

    /// LED blocks on the main arc: few, chunky ones.
    static let leds = 20
    static let band: CGFloat = 12
    static let ledGap = 0.011

    /// The dial sits inside the armour's display recess, so it shrinks a little and rides up.
    static let dialScale: CGFloat = 0.9
    static let dialLift: CGFloat = -4

    static let statusLEDAt = CGPoint(x: 44, y: 6.5)
}

// MARK: - Mecha armour

/// Rectangle with each corner cut by its own amount.
struct ArmorShape: Shape {
    var tl: CGFloat, tr: CGFloat, br: CGFloat, bl: CGFloat
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        var p = Path()
        p.move(to: CGPoint(x: r.minX + tl, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - tr, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + tr))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - br))
        p.addLine(to: CGPoint(x: r.maxX - br, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + bl, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - bl))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + tl))
        p.closeSubpath()
        return p
    }
}

/// White armour plate with a navy cockpit display set into it: panel lines, bolts, a vent,
/// a red trim piece and a hazard stripe. Drawn in the 176pt design space.
struct MechaPlate: View {
    var tint: Color? = nil

    static let armor = ArmorShape(tl: 30, tr: 12, br: 30, bl: 12)
    static let display = ArmorShape(tl: 20, tr: 6, br: 6, bl: 6, inset: 12)
    static let bolts = [CGPoint(x: 6.5, y: 52), CGPoint(x: 169.5, y: 52),
                        CGPoint(x: 6.5, y: 132), CGPoint(x: 169.5, y: 132),
                        CGPoint(x: 30, y: 170), CGPoint(x: 156, y: 6.5)]

    private let c = Look.palette
    private let groove = Color.black.opacity(0.28)

    var body: some View {
        ZStack {
            // Armour
            Self.armor.fill(LinearGradient(colors: c.armor,
                                           startPoint: .top, endPoint: .bottom))
            Self.armor.fill(LinearGradient(colors: [.white.opacity(0.0), .black.opacity(0.10)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
            ArmorShape(tl: 30, tr: 12, br: 30, bl: 12, inset: 1.2)
                .stroke(c.armorEdge, lineWidth: 1)
            ArmorShape(tl: 30, tr: 12, br: 30, bl: 12, inset: 0.5)
                .stroke(Color.black.opacity(0.35), lineWidth: 1)

            panelLines

            // Red trim, top right
            Path { p in
                p.move(to: CGPoint(x: 128, y: 3.5)); p.addLine(to: CGPoint(x: 156, y: 3.5))
                p.addLine(to: CGPoint(x: 152, y: 9.5)); p.addLine(to: CGPoint(x: 124, y: 9.5)); p.closeSubpath()
            }
            .fill(c.trim)

            // Blue armour panel down the left flank
            ArmorShape(tl: 0, tr: 3, br: 3, bl: 0)
                .fill(LinearGradient(colors: c.flank,
                                     startPoint: .top, endPoint: .bottom))
                .overlay(ArmorShape(tl: 0, tr: 3, br: 3, bl: 0).stroke(Color.black.opacity(0.35), lineWidth: 0.6))
                .frame(width: 7, height: 58)
                .position(x: 4.5, y: 92)

            // Hazard stripe, bottom plate
            hazard.frame(width: 70, height: 5.5).position(x: 92, y: 170)

            // Bolts
            ForEach(Array(Self.bolts.enumerated()), id: \.offset) { _, pt in
                bolt.position(pt)
            }

            // Display recess
            Self.display.fill(LinearGradient(colors: c.display,
                                             startPoint: .top, endPoint: .bottom))
            if let tint {
                Self.display.fill(RadialGradient(colors: [tint.opacity(0.18), .clear],
                                                 center: .center, startRadius: 0, endRadius: 80))
            }
            Canvas { ctx, size in
                for y in stride(from: 13.0, to: size.height - 12, by: 3) {
                    ctx.fill(Path(CGRect(x: 12, y: y, width: size.width - 24, height: 0.6)),
                             with: .color(.white.opacity(0.035)))
                }
            }
            .clipShape(Self.display)
            // Recess: shadow on the top edge, catch-light on the bottom
            ArmorShape(tl: 20, tr: 6, br: 6, bl: 6, inset: 12.8)
                .stroke(Color.black.opacity(0.7), lineWidth: 1.6)
            ArmorShape(tl: 20, tr: 6, br: 6, bl: 6, inset: 11.2)
                .stroke(LinearGradient(colors: [Color.black.opacity(0.25), c.armorEdge],
                                       startPoint: .top, endPoint: .bottom), lineWidth: 1)
        }
        .frame(width: 176, height: 176)
    }

    private var panelLines: some View {
        // Engraved: a dark groove with a light edge just below it.
        let lines = Path { p in
            p.move(to: CGPoint(x: 112, y: 0)); p.addLine(to: CGPoint(x: 112, y: 12))
            p.move(to: CGPoint(x: 0, y: 150)); p.addLine(to: CGPoint(x: 12, y: 146))
            p.move(to: CGPoint(x: 164, y: 70)); p.addLine(to: CGPoint(x: 176, y: 76))
            p.move(to: CGPoint(x: 56, y: 164)); p.addLine(to: CGPoint(x: 52, y: 176))
            p.move(to: CGPoint(x: 134, y: 164)); p.addLine(to: CGPoint(x: 138, y: 176))
        }
        return ZStack {
            lines.stroke(c.panelLight, lineWidth: 0.8).offset(x: 0.6, y: 0.6)
            lines.stroke(groove, lineWidth: 0.8)
        }
        .clipShape(Self.armor)
    }

    private var bolt: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: c.bolt,
                                         center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: 3))
            Circle().stroke(Color.black.opacity(0.45), lineWidth: 0.6)
            Rectangle().fill(Color.black.opacity(0.4)).frame(width: 3, height: 0.6).rotationEffect(.degrees(-30))
        }
        .frame(width: 4.6, height: 4.6)
    }

    private var hazard: some View {
        ZStack {
            Rectangle().fill(c.stripe.0)
            Canvas { ctx, size in
                var x: CGFloat = -size.height
                while x < size.width {
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: size.height))
                    p.addLine(to: CGPoint(x: x + size.height, y: 0))
                    p.addLine(to: CGPoint(x: x + size.height + 3, y: 0))
                    p.addLine(to: CGPoint(x: x + 3, y: size.height))
                    p.closeSubpath()
                    ctx.fill(p, with: .color(c.stripe.1))
                    x += 6
                }
            }
        }
        .clipShape(ArmorShape(tl: 1.5, tr: 1.5, br: 1.5, bl: 1.5))
        .overlay(ArmorShape(tl: 1.5, tr: 1.5, br: 1.5, bl: 1.5).stroke(Color.black.opacity(0.35), lineWidth: 0.6))
    }
}
