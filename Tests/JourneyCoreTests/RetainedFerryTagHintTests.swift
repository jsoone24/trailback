import Foundation
import Testing
@testable import JourneyCore

struct RetainedFerryTagHintTests {
    @Test func onlySkipsRetainedSourcesWithNoPossibleFerryValue() {
        func raw(_ tags:String) -> Data { Data(("<?xml version='1.0' encoding='utf-8'?><osm>" + tags + "</osm>").utf8) }
        #expect(!RetainedFerryTagHint.mayContainFerryValue(raw("<tag k = 'ferry' v='yes'/><tag k='name' v='quay&#10;road'/>")))
        for tag in ["<tag k='route' v = 'ferry'/>","<tag v=\"ferry\" k='route'/>","<tag k='route' v='f&#101;rry'/>","<tag k='route' v='&#x66;erry'/>"] {
            #expect(RetainedFerryTagHint.mayContainFerryValue(raw(tag)))
        }
        #expect(RetainedFerryTagHint.mayContainFerryValue(Data("<osm/>".utf16.flatMap { [UInt8($0),0] })))
    }
}
