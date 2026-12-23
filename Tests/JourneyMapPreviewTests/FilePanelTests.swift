#if canImport(AppKit)
import AppKit
#endif
import Foundation
import Testing
@testable import Journey

struct FilePanelTests {
    private let chosen = [URL(fileURLWithPath: "/tmp/a.gpx"), URL(fileURLWithPath: "/tmp/b.gpx")]

    @Test func theDefaultButtonHandsBackWhatWasChosen() {
        #expect(FilePanel.chosenURLs(.OK, urls: chosen) == chosen)
    }

    @Test func cancellingOrClosingTheWindowChoosesNothing() {
        #expect(FilePanel.chosenURLs(.cancel, urls: chosen) == nil)
        #expect(FilePanel.chosenURLs(.abort, urls: chosen) == nil)
        #expect(FilePanel.chosenURLs(.stop, urls: chosen) == nil)
    }

    @Test func theDefaultButtonWithNothingSelectedChoosesNothing() {
        #expect(FilePanel.chosenURLs(.OK, urls: []) == nil)
    }

    private final class Window {
        var sheet: Window?
    }

    @Test func aWindowWithoutASheetCarriesThePanelItself() {
        let window = Window()
        #expect(FilePanel.frontmostSheet(from: window) { $0.sheet } === window)
        #expect(FilePanel.frontmostSheet(from: Window?.none) { $0.sheet } == nil)
    }

    @Test func aSheetOverASheetCarriesThePanel() {
        let window = Window(), book = Window(), alert = Window()
        window.sheet = book; book.sheet = alert
        #expect(FilePanel.frontmostSheet(from: window) { $0.sheet } === alert)
        #expect(FilePanel.frontmostSheet(from: book) { $0.sheet } === alert)
    }

    private final class Host {
        var traits: FilePanel.HostTraits
        init(_ traits: FilePanel.HostTraits) { self.traits = traits }
    }

    @Test func theOnlyWindowInTheDockStillCarriesThePanel() {
        let docked = Host(.init(isVisible: false, isMiniaturized: true))
        let helper = Host(.init(isVisible: false, isMainWindow: false))
        #expect(FilePanel.hostRoot(focused: [Host](), windows: [helper, docked]) { $0.traits } === docked)
    }

    /// What AppKit reports for a titled window before and after it goes to the Dock: once docked
    /// it is not visible and answers `canBecomeMain == false`.
    private func appKitTraits(docked: Bool, isPanel: Bool = false, isTitled: Bool = true,
                              hasSheetParent: Bool = false) -> FilePanel.HostTraits {
        FilePanel.hostTraits(isPanel: isPanel, isSheet: false, isVisible: !docked, isMiniaturized: docked,
                             canBecomeMain: !docked && !isPanel && isTitled, hasSheetParent: hasSheetParent,
                             isTitled: isTitled)
    }

    @Test func aWindowInTheDockIsStillJourneysWindowThoughAppKitSaysItCannotBecomeMain() {
        let docked = Host(appKitTraits(docked: true))
        #expect(docked.traits.isMainWindow)
        #expect(FilePanel.hostRoot(focused: [Host](), windows: [docked]) { $0.traits } === docked)
    }

    @Test func aDockedPanelUntitledOrSheetWindowCarriesNoPanel() {
        let panel = Host(appKitTraits(docked: true, isPanel: true))
        let untitled = Host(appKitTraits(docked: true, isTitled: false))
        let sheet = Host(appKitTraits(docked: true, hasSheetParent: true))
        #expect(FilePanel.hostRoot(focused: [Host](), windows: [panel, untitled, sheet]) { $0.traits } == nil)
    }

    @Test func aWindowOnScreenThatCannotBecomeMainCarriesNoPanel() {
        let helper = Host(FilePanel.hostTraits(isPanel: false, isSheet: false, isVisible: true, isMiniaturized: false,
                                               canBecomeMain: false, hasSheetParent: false, isTitled: true))
        #expect(FilePanel.hostRoot(focused: [Host](), windows: [helper]) { $0.traits } == nil)
        #expect(FilePanel.hostRoot(focused: [Host](), windows: [Host(appKitTraits(docked: false))]) { $0.traits } != nil)
    }

    @Test func aWindowOnScreenGoesBeforeOneInTheDock() {
        let docked = Host(.init(isVisible: false, isMiniaturized: true)), shown = Host(.init())
        #expect(FilePanel.hostRoot(focused: [Host](), windows: [docked, shown]) { $0.traits } === shown)
    }

    @Test func theKeyWindowGoesFirstUnlessItIsAFloatingPanel() {
        let preview = Host(.init(isFloatingPanel: true, isMainWindow: false)), main = Host(.init()), other = Host(.init())
        #expect(FilePanel.hostRoot(focused: [preview, main], windows: [other, main]) { $0.traits } === main)
        #expect(FilePanel.hostRoot(focused: [preview], windows: [preview, other]) { $0.traits } === other)
    }

    @Test func noWindowMeansAFreePanel() {
        let helper = Host(.init(isVisible: false, isMainWindow: false))
        #expect(FilePanel.hostRoot(focused: [Host](), windows: [helper]) { $0.traits } == nil)
    }

    @Test func aLoopOfSheetsStillEnds() {
        let window = Window(), sheet = Window()
        window.sheet = sheet; sheet.sheet = window
        #expect(FilePanel.frontmostSheet(from: window) { $0.sheet } === sheet)
    }
}
