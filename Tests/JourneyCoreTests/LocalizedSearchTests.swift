import Foundation
import Testing
@testable import JourneyCore

@Suite struct LocalizedSearchTests {
    @Test func caseAccentsWidthAndHangulFormsDoNotMatter() {
        #expect("Canon EOS R5".localizedStandardContains("canon"))
        #expect("Café Münster".localizedStandardContains("cafe"))
        #expect("서울 여행.JPG".precomposedStringWithCanonicalMapping.localizedStandardContains("서울".decomposedStringWithCanonicalMapping))
        #expect("서울 여행.JPG".decomposedStringWithCanonicalMapping.localizedStandardContains("서울"))
        #expect(!"Café".localizedStandardContains("munster"))
        #expect(!"abc".localizedStandardContains(""))
    }
}
