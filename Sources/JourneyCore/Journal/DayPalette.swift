import Foundation

/// What a day's line is drawn over. The colours change with it: a line that reads on the light map
/// can vanish on a satellite photo, where greens and earth tones are everywhere.
public enum DayColorBackground: Sendable, Hashable, CaseIterable {
    /// The standard map in light mode, the day strip and the printed book.
    case light
    /// The standard map in dark mode.
    case dark
    /// The satellite (hybrid) map, whatever the appearance.
    case satellite
}

/// The day colours. Each day steps the hue on by the golden angle, so any run of days spreads
/// round the colour wheel and neighbouring days always land far apart, however long the trip.
/// The wheel is folded past the hues the background swallows: on the standard map yellow-green and
/// green (lost on parks and fields), on the satellite map also orange (lost on bare earth). Hues are
/// set in OKLCH, so every day of one background has the same perceived lightness, and each colour
/// keeps as much of the target chroma as sRGB allows at that lightness.
///
/// Past ten days the golden steps start to land near earlier ones, so each round of ten days takes its
/// own lightness, four in turn: day 11 sits beside day 1's hue family only in a different tone, and
/// day 22 (the 21-day golden near-repeat of day 1) in a third. What that guarantees, in OKLab distance:
/// at least 0.035 between any two of the first ten days and at least 0.02 (about the smallest step the
/// eye tells apart) between any two of the first forty. Past twenty days some pairs differ only just,
/// and past forty days two days can look alike; the hover label names the day.
public enum DayPalette {
    /// The fraction of the folded wheel one day steps on: 1 − 1/φ, the golden angle as a share of a turn.
    static let goldenStep = 0.381_966_011_250_105
    /// Where day 1 sits on the folded wheel; it puts day 1 at a clear blue on both map types.
    static let start = 0.2
    static let chroma = 0.16

    /// The hues left out, in OKLCH degrees.
    static func banned(_ background: DayColorBackground) -> ClosedRange<Double> {
        background == .satellite ? 40...165 : 85...165
    }

    /// The four OKLCH lightness steps, one per round of ten days, repeating every forty days. On light
    /// ground the later rounds are darker, on dark ground lighter, on a photo lighter or a little darker,
    /// never so far that the line loses its contrast with the ground.
    static func lightness(_ background: DayColorBackground) -> [Double] {
        switch background {
        case .light: [0.58, 0.50, 0.54, 0.46]
        case .dark: [0.72, 0.82, 0.77, 0.87]
        case .satellite: [0.82, 0.74, 0.78, 0.70]
        }
    }

    /// A day's hue in OKLCH degrees, outside the background's banned band.
    static func hue(_ day: Int, background: DayColorBackground) -> Double {
        let band = banned(background), allowed = 360 - (band.upperBound - band.lowerBound)
        let step = (start + Double(max(1, day) - 1) * goldenStep).truncatingRemainder(dividingBy: 1)
        return (band.upperBound + step * allowed).truncatingRemainder(dividingBy: 360)
    }

    /// A day's colour as OKLab (L, a, b), its chroma reduced only as far as sRGB requires.
    static func oklab(_ day: Int, background: DayColorBackground) -> (L: Double, a: Double, b: Double) {
        let tones = lightness(background)
        let L = tones[((max(1, day) - 1) / 10) % tones.count]
        let angle = hue(day, background: background) * .pi / 180
        func lab(_ c: Double) -> (L: Double, a: Double, b: Double) { (L, c * cos(angle), c * sin(angle)) }
        func fits(_ c: Double) -> Bool {
            let rgb = linearRGB(lab(c))
            return [rgb.red, rgb.green, rgb.blue].allSatisfy { $0 >= -1e-9 && $0 <= 1 + 1e-9 }
        }
        guard !fits(chroma) else { return lab(chroma) }
        var low = 0.0, high = chroma
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if fits(middle) { low = middle } else { high = middle }
        }
        return lab(low)
    }

    /// A day's colour in sRGB (0–1) for the given background. The same day always gives the same colour.
    public static func rgb(_ day: Int, background: DayColorBackground) -> (red: Double, green: Double, blue: Double) {
        let linear = linearRGB(oklab(day, background: background))
        func encoded(_ v: Double) -> Double {
            let v = min(1, max(0, v))
            return v <= 0.003_130_8 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        return (encoded(linear.red), encoded(linear.green), encoded(linear.blue))
    }

    /// OKLab to linear sRGB (Björn Ottosson's published matrices).
    static func linearRGB(_ c: (L: Double, a: Double, b: Double)) -> (red: Double, green: Double, blue: Double) {
        let l = pow(c.L + 0.396_337_777_4 * c.a + 0.215_803_757_3 * c.b, 3)
        let m = pow(c.L - 0.105_561_345_8 * c.a - 0.063_854_172_8 * c.b, 3)
        let s = pow(c.L - 0.089_484_177_5 * c.a - 1.291_485_548_0 * c.b, 3)
        return (4.076_741_662_1 * l - 3.307_711_591_3 * m + 0.230_969_929_2 * s,
                -1.268_438_004_6 * l + 2.609_757_401_1 * m - 0.341_319_396_5 * s,
                -0.004_196_086_3 * l - 0.703_418_614_7 * m + 1.707_614_701_0 * s)
    }

    /// WCAG relative luminance of an sRGB colour.
    static func luminance(_ c: (red: Double, green: Double, blue: Double)) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.040_45 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
    }

    /// The WCAG contrast ratio of two sRGB colours.
    static func contrast(_ a: (red: Double, green: Double, blue: Double), _ b: (red: Double, green: Double, blue: Double)) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
