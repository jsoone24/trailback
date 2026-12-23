import Foundation
import Testing

@testable import JourneyCore

/// Where a photo folder recorded on a Mac is looked for on another system. Paths only; nothing is read.
struct ForeignSourcePathsTests {
    let home = URL(fileURLWithPath: "/home/someone", isDirectory: true)
    let roots = [URL(fileURLWithPath: "/mnt/c", isDirectory: true), URL(fileURLWithPath: "/media/someone/Expansion", isDirectory: true)]

    @Test func driveFolderLooksOnTheDriveOfTheSameNameFirst() {
        let found = ForeignSourcePaths.candidates(for: "/Volumes/Expansion/Photos/2026", home: home, roots: roots)
        #expect(found.map(\.path) == ["/media/someone/Expansion/Photos/2026", "/mnt/c/Photos/2026"])
    }

    @Test func homeFolderMovesToThisHome() {
        let found = ForeignSourcePaths.candidates(for: "/Users/someone/Pictures/Trip", home: home, roots: roots)
        #expect(found.map(\.path) == ["/home/someone/Pictures/Trip"])
    }

    @Test func decomposedKoreanNameAlsoTriedComposed() {
        let decomposed = "제주".decomposedStringWithCanonicalMapping
        let found = ForeignSourcePaths.candidates(for: "/Users/x/\(decomposed)", home: home, roots: [])
        #expect(found.count == 2)
        #expect(found.last?.lastPathComponent == "제주".precomposedStringWithCanonicalMapping)
    }

    @Test func otherPathsGiveNothing() {
        #expect(ForeignSourcePaths.candidates(for: "/Volumes/Expansion", home: home, roots: roots).isEmpty)
        #expect(ForeignSourcePaths.candidates(for: "/private/tmp/x", home: home, roots: roots).isEmpty)
    }

    @Test func appleDoubleFilesAreHidden() {
        #expect(isDotHidden(URL(fileURLWithPath: "/a/._IMG_0001.HEIC")))
        #expect(!isDotHidden(URL(fileURLWithPath: "/a/IMG_0001.HEIC")))
    }
}

/// The photo browser's words and day headings, the same on every screen.
struct PhotoBrowsingTests {
    @Test func dayTitles() {
        #expect(PhotoBrowsing.dayTitle("undated") == String(localized: "날짜 없음"))
        #expect(PhotoBrowsing.dayTitle("not-a-day") == "not-a-day")
    }

    @Test func emptyLibraryHasNoDays() {
        let display = PhotoCaptureDisplayIndex(photos: [], clockRevisions: [])
        #expect(PhotoBrowsing.days([], display: display).isEmpty)
        #expect(PhotoBrowsing.browsingOrder([]).isEmpty)
    }

    @Test func timeNotes() {
        #expect(PhotoBrowsing.timeNote(.embedded) == nil)
        #expect(PhotoBrowsing.timeNote(.inferred) == String(localized: "추정 시각"))
        #expect(PhotoBrowsing.duplicateNote(0) == nil)
    }
}

struct PhotoImportTextTests {
    @Test func progressLines() {
        #expect(PhotoImportText.progress(.discovering(files: 3, photos: 2)).fraction == nil)
        #expect(PhotoImportText.progress(.reading(completed: 1, total: 4)).fraction == 0.25)
        #expect(PhotoImportText.progress(.reading(completed: 0, total: 0)).fraction == 1)
    }
}
