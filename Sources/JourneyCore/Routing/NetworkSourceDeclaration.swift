import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Self-declared metadata from a generated interchange file, always shown for
/// user review. XML format does not establish an OSM origin or data license.
public struct NetworkSourceDeclaration: Sendable {
    public let format: String
    public let attribution: String
    public let licenseURL: String

    public static func read(at url: URL) throws -> Self? {
        let access = ScopedAccess(url); defer { withExtendedLifetime(access) {} }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        return parse(try OSMFileContents.declarationPrefix(handle.read(upToCount: 131_072) ?? Data()))
    }
    static func parse(_ prefix: Data) -> Self? {
        guard let text = String(data: prefix, encoding: .utf8), !text.uppercased().contains("<!DOCTYPE"),
              !text.uppercased().contains("<!ENTITY") else { return nil }
        let reader = DeclarationReader()
        let parser = XMLInput.parser(prefix); parser.shouldResolveExternalEntities = false; parser.delegate = reader
        _ = parser.parse()
        return reader.value
    }
}

private final class DeclarationReader: NSObject, XMLParserDelegate {
    var value: NetworkSourceDeclaration?
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        defer { parser.abortParsing() }
        guard name == "osm", attributes["source_format"] == "GTFS",
              let credit = attributes["source_attribution"], !credit.isEmpty, credit.count <= 2000,
              let license = attributes["source_license"], license.count <= 2000,
              let url = URL(string: license), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil else { return }
        value = .init(format: "GTFS", attribution: credit, licenseURL: license)
    }
}
