import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import Testing
@testable import JourneyCore

struct XMLInputTests {
    /// swift-corelibs-foundation's XMLParser crashed the process on these; every platform reads them now.
    @Test func instructionsWithATargetAndNoDataParse() {
        for text in ["<?x?><a/>", "<a><?pi?></a>", "<?x?>ml version=\"1.0\"?><a/>"] {
            _ = XMLInput.parser(Data(text.utf8)).parse()
        }
        #expect(XMLInput.parser(Data("<?x?><a/>".utf8)).parse())
        #expect(XMLInput.parser(Data("<a><?pi?></a>".utf8)).parse())
    }

    @Test func onlyBareInstructionsAreFound() {
        func ends(_ text: String) -> [Int] { Array(text.utf8).withUnsafeBytes { XMLInput.bareInstructionEnds($0) } }
        #expect(ends("<?x?><a/>") == [3])
        #expect(ends("<?xml version=\"1.0\"?><a><?pi data?><?q?></a>") == [38])
        #expect(ends("<a>?></a><??>") == [])
    }
}
