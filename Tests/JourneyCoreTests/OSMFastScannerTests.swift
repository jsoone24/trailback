import Foundation
import Testing
@testable import JourneyCore

/// The byte scanner must build exactly what `XMLParser` builds, and where it is unsure leave the file to
/// `XMLParser` (same network, same error message). Synthetic documents only.
struct OSMFastScannerTests {
    private static let base = """
    <?xml version="1.0" encoding="UTF-8"?>
    <osm version="0.6" generator="synthetic">
      <bounds minlat="1" minlon="2" maxlat="3" maxlon="4"/>
      <node id="1" lat="10.5000000" lon="20.0000000" version="2" user="a&amp;b"/>
      <node id="2" lat="10.5010000" lon="20.0010000">
        <tag k="name" v="Caf&#233; &quot;Rest&quot; &lt;1&gt; &#x1F600;"/>
        <tag k='ref' v='it&apos;s'/>
      </node>
      <node id="3" lat="10.5020000" lon="20.0020000"/>
      <node id="4" lat="10.5020000" lon="20.0000000"/>
      <way id="10" visible="true">
        <nd ref="1"/><nd ref="2"/><nd ref="3"/>
        <tag k="highway" v="residential"/><tag k="name" v="길"/>
      </way>
      <way id="11">
        <nd ref="1"/><nd ref="3"/><nd ref="4"/><nd ref="1"/>
        <tag k="building" v="yes"/><tag k="name" v="집"/>
      </way>
      <way id="12"><nd ref="3"/><nd ref="4"/><tag k="route" v="ferry"/></way>
      <relation id="20">
        <member type="way" ref="10" role="from"/><member type="way" ref="12" role=""/>
        <tag k="type" v="restriction"/>
      </relation>
      <relation id="21"><member type="way" ref="12" role=""/><tag k="type" v="route"/><tag k="route" v="ferry"/></relation>
    </osm>
    """

    private enum Outcome: Equatable {
        case network(nodes: [Int64: NetworkNode], ways: [NetworkWay], restrictions: [NetworkRelation], warnings: [String],
                     places: [NetworkWay]?, indoor: [NetworkWay]?)
        case failed(String)
    }

    private func outcome(_ text: String, fast: Bool, transport: Bool = true) -> Outcome {
        do {
            let network = try OSMNetworkParser.parseXML(Data(text.utf8), includeTransportWays: transport, fast: fast)
            return .network(nodes: network.nodes, ways: network.ways, restrictions: network.restrictions, warnings: network.warnings,
                            places: network.namedPlaceAreas, indoor: network.indoorReferenceWays)
        } catch { return .failed("\(error)") }
    }

    private func scans(_ text: String) -> Bool {
        OSMFastScanner.scan(Data(text.utf8), into: OSMReader(includeTransportWays: true))
    }

    @Test func ordinaryOSMIsReadByTheScannerAndBuildsTheSameNetwork() {
        #expect(scans(Self.base))
        for transport in [false, true] {
            let fast = outcome(Self.base, fast: true, transport: transport), slow = outcome(Self.base, fast: false, transport: transport)
            #expect(fast == slow)
            if case .network(let nodes, let ways, let restrictions, _, _, _) = fast {
                #expect(nodes.count == 4 && !ways.isEmpty && restrictions.count == 1)
                #expect(nodes[2]?.tags["name"] == "Café \"Rest\" <1> 😀")
                #expect(nodes[2]?.tags["ref"] == "it's")
                #expect(nodes[1]?.tags.isEmpty == true)
            } else { Issue.record("the base document must parse") }
        }
    }

    @Test(arguments: [
        "<!-- note -->", "<![CDATA[x]]>", "&bogus;", "&#0;", "&#xFFFE;", "&#X41;", "&amp",
    ])
    func whatTheScannerDoesNotKnowIsLeftToXMLParser(_ insert: String) {
        for (at, text) in [Self.base.replacingOccurrences(of: "<bounds", with: insert + "<bounds"),
                           Self.base.replacingOccurrences(of: "user=\"a&amp;b\"", with: "user=\"\(insert)\"")] .enumerated() {
            #expect(outcome(text, fast: true) == outcome(text, fast: false), "insert \(insert) at \(at)")
        }
        #expect(!scans(Self.base.replacingOccurrences(of: "<bounds", with: insert + "<bounds")))
    }

    /// Overpass writes `<note>The data included ...</note>` before the nodes: text inside an element.
    @Test func textInsideAnElementIsSkippedLikeXMLParserDoesAndOddTextIsLeftToIt() {
        let overpass = Self.base.replacingOccurrences(of: "<bounds", with: "<note>The data included in this document is from www.openstreetmap.org. 길 é</note>\n  <bounds")
        #expect(scans(overpass))
        #expect(outcome(overpass, fast: true) == outcome(overpass, fast: false))
        #expect(outcome(overpass, fast: true) == outcome(Self.base, fast: false))
        for odd in ["a &amp; b", "a ]]> b", "a \u{1} b", "a \u{FFFE} b", "a \u{FFFF} b", "a &#0; b"] {
            let text = Self.base.replacingOccurrences(of: "<bounds", with: "<note>\(odd)</note><bounds")
            #expect(outcome(text, fast: true) == outcome(text, fast: false), "text \(odd)")
            #expect(!scans(text), "text \(odd)")
        }
        for outside in ["stray " + Self.base, Self.base + " stray", Self.base.replacingOccurrences(of: "<osm ", with: "x<osm ")] {
            #expect(outcome(outside, fast: true) == outcome(outside, fast: false))
            #expect(!scans(outside))
        }
    }

    @Test func brokenDocumentsGiveTheSameResultOnBothPaths() {
        let broken = [
            Self.base.replacingOccurrences(of: "</osm>", with: ""),
            Self.base.replacingOccurrences(of: "</way>", with: "</node>"),
            Self.base.replacingOccurrences(of: "<nd ref=\"2\"/>", with: "<nd ref=\"x\"/>"),
            Self.base.replacingOccurrences(of: "id=\"2\" lat", with: "id=\"1\" lat"),
            Self.base.replacingOccurrences(of: "lat=\"10.5010000\"", with: "lat=\"95\""),
            Self.base.replacingOccurrences(of: "lat=\"10.5010000\" lon", with: "lat=\"10.5\" lat=\"11\" lon"),
            Self.base.replacingOccurrences(of: "version=\"0.6\"", with: "version=0.6"),
            Self.base.replacingOccurrences(of: "version=\"0.6\" generator", with: "version=\"0.6\"generator"),
            Self.base.replacingOccurrences(of: "encoding=\"UTF-8\"", with: "encoding=\"ISO-8859-1\""),
            Self.base.replacingOccurrences(of: "<osm ", with: "<osn "),
            Self.base + "<osm/>",
            " " + Self.base,
            "<osm/>", "", "<osm>", "<?xml version=\"1.0\"?><osm><node id=\"1\" lat=\"1\" lon=\"2\"/></osm>",
            Self.base.replacingOccurrences(of: "v=\"길\"", with: "v=\"\u{1}\""),
            Self.base.replacingOccurrences(of: "v=\"길\"", with: "v=\"a\tb\""),
            Self.base.replacingOccurrences(of: "v=\"길\"", with: "v=\"\u{FFFE}\""),
        ]
        for (index, text) in broken.enumerated() { #expect(outcome(text, fast: true) == outcome(text, fast: false), "document \(index)") }
    }

    /// Found by the independent review: what libxml2 or Foundation treats differently from a plain reading.
    @Test func declarationCaseValueEdgesAndLimitsAreLeftToXMLParser() {
        let declaration = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
        var cases: [(String, String)] = []
        for changed in ["<?XML version=\"1.0\" encoding=\"UTF-8\"?>", "<?xml VERSION=\"1.0\" encoding=\"UTF-8\"?>",
                        "<?xml version=\"1.0\" ENCODING=\"UTF-8\"?>", "<?xml version=\"1.0\" standalone=\"YES\"?>"] {
            cases.append((changed, Self.base.replacingOccurrences(of: declaration, with: changed)))
        }
        for value in ["\u{FEFF}Cafe", "&#xFEFF;Cafe", "&#65279;Cafe", "\u{FEFF}", "a\u{FEFF}b"] {
            cases.append(("value \(value.unicodeScalars.map(\.value))", Self.base.replacingOccurrences(of: "v=\"길\"", with: "v=\"\(value)\"")))
        }
        cases.append(("long name", Self.base.replacingOccurrences(of: "<bounds", with: "<" + String(repeating: "a", count: 60_000) + "/><bounds")))
        cases.append(("long value", Self.base.replacingOccurrences(of: "v=\"길\"", with: "v=\"" + String(repeating: "a", count: 2_000_000) + "\"")))
        let nest = 300
        cases.append(("deep", Self.base.replacingOccurrences(of: "<bounds", with: String(repeating: "<a>", count: nest) + String(repeating: "</a>", count: nest) + "<bounds")))
        for (name, text) in cases {
            #expect(outcome(text, fast: true) == outcome(text, fast: false), "\(name)")
        }
        for (name, text) in cases where name != "<?XML version=\"1.0\" encoding=\"UTF-8\"?>" {
            #expect(!scans(text), "\(name)")
        }
        #expect(scans(Self.base.replacingOccurrences(of: declaration, with: "<?xml version=\"1.0\" encoding=\"utf-8\"?>")))
    }

    @Test func mutatedDocumentsGiveTheSameResultOnBothPaths() {
        var state: UInt64 = 0x9E3779B97F4A7C15
        func next(_ bound: Int) -> Int {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Int(state % UInt64(bound))
        }
        let alphabet: [String] = ["<", ">", "&", "\"", "'", "/", "=", " ", "\n", ";", "#", "x", "&amp;", "&#10;", "<!--", "-->", "\u{1}", "\u{FFFE}", "é", "x y", "]]>", "</", "/>", "<?", "?>", "1", "-"]
        let characters = Array(Self.base)
        var accepted = 0, refused = 0
        for round in 0..<6000 {
            var mutated = characters
            for _ in 0..<(1 + next(3)) {
                let at = next(mutated.count)
                switch next(3) {
                case 0: mutated.remove(at: at)
                case 1: mutated.insert(contentsOf: Array(alphabet[next(alphabet.count)]), at: at)
                default: mutated[at] = Array(alphabet[next(alphabet.count)]).first!
                }
            }
            let text = String(mutated)
            let fast = outcome(text, fast: true), slow = outcome(text, fast: false)
            #expect(fast == slow, "round \(round): \(text.prefix(0))")
            if fast != slow { Issue.record("differs for: \(text)"); break }
            if scans(text) { accepted += 1 } else { refused += 1 }
        }
        #expect(accepted > 500 && refused > 500, "accepted \(accepted), refused \(refused)")
    }

    @Test func aLargeAreaBuildsTheSameNetworkFasterWithTheScanner() {
        var text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<osm version=\"0.6\">\n"
        let side = 220
        for row in 0..<side { for column in 0..<side {
            text += " <node id=\"\(row * side + column + 1)\" lat=\"\(10 + Double(row) * 0.0001)\" lon=\"\(20 + Double(column) * 0.0001)\" version=\"1\" timestamp=\"2023-01-01T00:00:00Z\" uid=\"1\" user=\"u\" changeset=\"1\"/>\n"
        } }
        for row in 0..<side {
            text += " <way id=\"\(row + 1)\" version=\"1\" timestamp=\"2023-01-01T00:00:00Z\" uid=\"1\" user=\"u\" changeset=\"1\">\n"
            for column in 0..<side { text += "  <nd ref=\"\(row * side + column + 1)\"/>\n" }
            text += "  <tag k=\"highway\" v=\"residential\"/>\n </way>\n"
        }
        text += "</osm>\n"
        let data = Data(text.utf8)
        let clock = ContinuousClock()
        var fast: RoadNetwork?, slow: RoadNetwork?
        let fastTime = clock.measure { fast = try? OSMNetworkParser.parseXML(data, includeTransportWays: false, fast: true) }
        let slowTime = clock.measure { slow = try? OSMNetworkParser.parseXML(data, includeTransportWays: false, fast: false) }
        print("OSM parse of \(data.count / 1_000_000) MB: scanner \(fastTime), XMLParser \(slowTime)")
        #expect(fast != nil && fast?.nodes == slow?.nodes && fast?.ways == slow?.ways)
        #expect(fast?.nodes.count == side * side)
    }

    /// A large file is read in pieces side by side; whatever the whole file would refuse or read differently
    /// (an ID repeated in another piece, a comment, a `<node` nested inside a line) gives the same outcome.
    @Test func aLargeFileReadInPiecesMatchesTheWholeFile() {
        func file(_ anomaly: (Int) -> String?) -> String {
            var text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<osm version=\"0.6\">\n"
            for id in 1...30_000 {
                text += " <node id=\"\(id)\" lat=\"\(10 + Double(id % 300) * 0.0001)\" lon=\"\(20 + Double(id / 300) * 0.0001)\" user=\"someone\"/>\n"
                if let extra = anomaly(id) { text += extra }
            }
            for way in 1...3_000 {
                text += " <way id=\"\(way)\">"
                for step in 0..<10 { text += "<nd ref=\"\((way * 10 + step) % 30_000 + 1)\"/>" }
                text += "<tag k=\"highway\" v=\"residential\"/></way>\n"
            }
            return text + "</osm>\n"
        }
        let width = max(2, RoutingTuning.workers)
        let clean = file { _ in nil }
        #expect(OSMFastScanner.scanParts(Data(clean.utf8), includeTransportWays: false, width: width) != nil)
        let variants = [clean,
                        file { $0 == 25_000 ? " <node id=\"3\" lat=\"1\" lon=\"1\"/>\n" : nil },
                        file { $0 == 15_000 ? " <!-- <node id=\"99999\" lat=\"1\" lon=\"1\"/> -->\n" : nil },
                        file { $0 % 997 == 0 ? " <way id=\"\(900_000 + $0)\">\n <node id=\"\(800_000 + $0)\" lat=\"1\" lon=\"1\"/>\n </way>\n" : nil }]
        for text in variants {
            #expect(outcome(text, fast: true, transport: false) == outcome(text, fast: false, transport: false))
        }
    }
}

struct OSMWayRunsSideBySideTests {
    @Test func manyWaysKeepTheFileOrderAndTheFirstHundredWarnings() throws {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<osm version=\"0.6\">\n"
        for id in 1...3_000 { xml += "<node id=\"\(id)\" lat=\"\(10 + Double(id) * 0.0001)\" lon=\"20\"/>\n" }
        var expected: [Int64] = [], missing: [Int64] = []
        for id in Int64(1)...24_000 {
            let a = (id % 2_999) + 1, b = id % 7 == 0 ? 9_000_000 + id : (id % 2_998) + 2
            let tag = id % 5 == 0 ? "<tag k=\"building\" v=\"yes\"/>" : "<tag k=\"highway\" v=\"residential\"/>"
            xml += "<way id=\"\(id)\"><nd ref=\"\(a)\"/><nd ref=\"\(b)\"/>\(tag)</way>\n"
            guard id % 5 != 0 else { continue }
            if id % 7 == 0 { missing.append(id) } else if a != b { expected.append(id) }
        }
        xml += "</osm>\n"
        let network = try OSMNetworkParser.parse(Data(xml.utf8))
        #expect(network.ways.map(\.id) == expected)
        #expect(network.warnings == missing.prefix(100).map { "Way \($0) has missing nodes; excluded rather than bridging absent geometry." })
    }
}
