import Foundation
import Testing
@testable import JourneyCore

/// The day colours: golden-angle hues folded past the hues each map type swallows.
struct DayPaletteTests {
    typealias RGB = (red: Double, green: Double, blue: Double)
    private func distance(_ a: (L: Double, a: Double, b: Double), _ b: (L: Double, a: Double, b: Double)) -> Double {
        ((a.L - b.L) * (a.L - b.L) + (a.a - b.a) * (a.a - b.a) + (a.b - b.b) * (a.b - b.b)).squareRoot()
    }
    private func hueGap(_ a: Double, _ b: Double) -> Double { let d = abs(a - b).truncatingRemainder(dividingBy: 360); return min(d, 360 - d) }

    @Test func theSameDayAlwaysGetsTheSameColour() {
        for background in DayColorBackground.allCases {
            for day in 1...40 {
                let first = DayPalette.rgb(day, background: background), again = DayPalette.rgb(day, background: background)
                #expect(first == again)
                #expect(BookMapPlan.dayRGB(day, background: background) == first)
                #expect([first.red, first.green, first.blue].allSatisfy { (0...1).contains($0) })
            }
            // A day before the first is drawn as the first.
            #expect(DayPalette.rgb(0, background: background) == DayPalette.rgb(1, background: background))
        }
    }

    @Test func noTwoDaysOfFortyLookAlikeOnEitherMapType() {
        for background in DayColorBackground.allCases {
            let colours = (1...40).map { DayPalette.oklab($0, background: background) }
            // 0.02 in OKLab is about the smallest difference the eye tells apart; within ten days the
            // gap is wider. Past twenty days some pairs are only just apart, which is what is promised.
            for (n, least) in [(10, 0.035), (40, 0.02)] {
                for i in 0..<n { for j in (i + 1)..<n { #expect(distance(colours[i], colours[j]) >= least, "\(background) days \(i + 1) and \(j + 1)") } }
            }
        }
    }

    @Test func theTwentyOneDayGoldenNearRepeatTakesAnotherTone() {
        // 21 is a Fibonacci number, so day d + 21 lands almost on day d's hue; only its tone sets it apart.
        for background in DayColorBackground.allCases {
            for day in 1...19 {
                let a = DayPalette.oklab(day, background: background), b = DayPalette.oklab(day + 21, background: background)
                #expect(hueGap(DayPalette.hue(day, background: background), DayPalette.hue(day + 21, background: background)) < 15)
                #expect(abs(a.L - b.L) >= 0.04 - 1e-9 && distance(a, b) >= 0.04, "\(background) days \(day) and \(day + 21)")
            }
        }
    }

    @Test func neighbouringDaysLieFarApartOnTheWheel() {
        for background in DayColorBackground.allCases {
            for day in 1...39 {
                #expect(hueGap(DayPalette.hue(day, background: background), DayPalette.hue(day + 1, background: background)) >= 85)
            }
        }
    }

    @Test func eachMapTypeSkipsTheHuesItsGroundSwallows() {
        // Yellow-green and green on the standard map; also orange on a satellite photo.
        #expect(DayPalette.banned(.light) == 85...165 && DayPalette.banned(.dark) == 85...165 && DayPalette.banned(.satellite) == 40...165)
        for background in DayColorBackground.allCases {
            let band = DayPalette.banned(background)
            for day in 1...60 {
                let hue = DayPalette.hue(day, background: background)
                #expect(!(band.lowerBound < hue && hue < band.upperBound), "\(background) day \(day) hue \(hue)")
            }
        }
        // The satellite tone is its own, lighter colour, not the standard one.
        for day in 1...15 {
            #expect(DayPalette.rgb(day, background: .satellite) != DayPalette.rgb(day, background: .light))
            #expect(DayPalette.luminance(DayPalette.rgb(day, background: .satellite)) > DayPalette.luminance(DayPalette.rgb(day, background: .light)))
        }
    }

    @Test func everyDayStandsOutFromItsGround() {
        // Sample grounds: the light map's land, a park and the printed page; the dark map's land and a
        // park; a satellite photo's forest, sea and city.
        let grounds: [DayColorBackground: [RGB]] = [
            .light: [(0.96, 0.95, 0.93), (0.80, 0.90, 0.78), (1, 1, 1)],
            .dark: [(0.17, 0.17, 0.18), (0.13, 0.22, 0.15)],
            .satellite: [(0.15, 0.20, 0.12), (0.05, 0.10, 0.20), (0.30, 0.28, 0.24)],
        ]
        for (background, samples) in grounds {
            for day in 1...40 {
                let colour = DayPalette.rgb(day, background: background)
                for ground in samples { #expect(DayPalette.contrast(colour, ground) >= 3, "\(background) day \(day) on \(ground)") }
            }
        }
    }

    @Test func eachRoundOfTenDaysTakesItsOwnTone() {
        for background in DayColorBackground.allCases {
            let tones = DayPalette.lightness(background)
            #expect(tones.count == 4 && Set(tones).count == 4)
            for (day, round) in [(1, 0), (10, 0), (11, 1), (21, 2), (31, 3), (40, 3), (41, 0)] {
                #expect(DayPalette.oklab(day, background: background).L == tones[round], "\(background) day \(day)")
            }
        }
    }
}
