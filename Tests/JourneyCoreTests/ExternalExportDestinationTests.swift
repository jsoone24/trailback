import Foundation
import Testing
import JourneyCore

struct ExternalExportDestinationTests {
    private func contents(of root: URL) throws -> [String: Data] {
        let manager = FileManager.default
        let entries = try #require(manager.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]))
        var result: [String: Data] = [:]
        for case let url as URL in entries {
            let relative = String(url.path.dropFirst(root.path.count + 1))
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                result[relative + "@"] = Data(try manager.destinationOfSymbolicLink(atPath: url.path).utf8)
            } else if values.isDirectory == true {
                result[relative + "/"] = Data()
            } else { result[relative] = try Data(contentsOf: url) }
        }
        return result
    }

    @Test(arguments: ["catalog", "nested", "directoryAlias", "directoryAliasMissingParents", "otherUppercasePackage", "extensionless", "extensionlessAlias"])
    func rejectsFileDestinationsWithinCatalogs(kind: String) throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let manager = FileManager.default
        let catalog = kind.hasPrefix("extensionless") ? fixture.root.appendingPathComponent("UnextendedCatalog") : fixture.library
        let library = try LibrarySession.create(at: catalog, title: "Synthetic placement fixture")
        var folder = catalog
        switch kind {
        case "nested":
            folder = catalog.appendingPathComponent("Unmanaged/Exports")
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        case "directoryAlias", "directoryAliasMissingParents", "extensionlessAlias":
            folder = fixture.root.appendingPathComponent("CatalogAlias")
            try manager.createSymbolicLink(at: folder, withDestinationURL: catalog)
        case "otherUppercasePackage":
            folder = fixture.root.appendingPathComponent("Other.JOURNEYLIBRARY")
            _ = try LibrarySession.create(at: folder, title: "Other synthetic catalog")
        default: break
        }
        if kind == "directoryAliasMissingParents" { folder.appendPathComponent("Missing/Parents") }
        let destination = folder.appendingPathComponent("New-export.pdf")
        let before = try contents(of: fixture.root)
        #expect(throws: LibraryError.self) { try library.validateExternalExportDestination(destination) }
        #expect(try contents(of: fixture.root) == before)
    }

    @Test(arguments: [false, true])
    func resolvesFinalFileSymlinkBeforeCheckingPlacement(targetExists: Bool) throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Synthetic final-link fixture")
        let retained = fixture.library.appendingPathComponent("Retained.json")
        if targetExists { try Data("retained synthetic catalog bytes".utf8).write(to: retained) }
        let ordinary = fixture.root.appendingPathComponent("Ordinary")
        try FileManager.default.createDirectory(at: ordinary, withIntermediateDirectories: false)
        let destination = ordinary.appendingPathComponent("Existing-export.json")
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: retained)
        let before = try contents(of: fixture.root)
        #expect(throws: LibraryError.self) { try library.validateExternalExportDestination(destination) }
        #expect(try contents(of: fixture.root) == before)
    }

    @Test(arguments: ["folder", "newFile", "directoryAlias", "packageNamedAlias", "existingFile", "newParents"])
    func ordinaryExternalPlacementIsAcceptedWithoutWriting(kind: String) throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Synthetic ordinary placement fixture")
        let folder = fixture.root.appendingPathComponent("Test.journeylibrary-export")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var destination = folder.appendingPathComponent("New-export.pdf")
        switch kind {
        case "folder": destination = folder
        case "directoryAlias", "packageNamedAlias":
            let alias = fixture.root.appendingPathComponent(kind == "packageNamedAlias" ? "Ordinary.journeylibrary" : "OrdinaryAlias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
            destination = alias.appendingPathComponent("New-export.json")
        case "existingFile": try Data("retained ordinary bytes".utf8).write(to: destination)
        case "newParents": destination = folder.appendingPathComponent("New/Parents/New-export.json")
        default: break
        }
        let before = try contents(of: fixture.root)
        try library.validateExternalExportDestination(destination)
        #expect(try contents(of: fixture.root) == before)
    }

    @Test func rejectsNonFileURLsWithoutChangingTheFixture() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Synthetic URL placement fixture")
        let destination = try #require(URL(string: "https://example.invalid/never-requested/export.pdf"))
        let before = try contents(of: fixture.root)
        #expect(throws: LibraryError.self) { try library.validateExternalExportDestination(destination) }
        #expect(try contents(of: fixture.root) == before)
    }

    @Test func unresolvedSymlinkLoopIsRejectedWithoutMutation() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Synthetic loop fixture")
        let first = fixture.root.appendingPathComponent("LoopA.json")
        let second = fixture.root.appendingPathComponent("LoopB.json")
        try FileManager.default.createSymbolicLink(at: first, withDestinationURL: second)
        try FileManager.default.createSymbolicLink(at: second, withDestinationURL: first)
        let before = try contents(of: fixture.root)
        #expect(throws: LibraryError.self) { try library.validateExternalExportDestination(first) }
        #expect(try contents(of: fixture.root) == before)
    }

    @Test(arguments: [false, true])
    func rejectsMissingLeafAfterCatalogSymlinkAndParent(extensionless: Bool) throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let catalog = extensionless ? fixture.root.appendingPathComponent("UnextendedCatalog") : fixture.library
        let library = try LibrarySession.create(at: catalog, title: "Synthetic symlink-parent fixture")
        let child = catalog.appendingPathComponent("Child")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        let alias = fixture.source.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: child)
        let destination = URL(fileURLWithPath: alias.path + "/../New.pdf")
        #expect(destination.path.contains("Alias/../"))
        let before = try contents(of: fixture.root)
        #expect(throws: LibraryError.self) { try library.validateExternalExportDestination(destination) }
        #expect(try contents(of: fixture.root) == before)
    }

    @Test func acceptsMissingLeafAfterOrdinarySymlinkAndParentWithoutWriting() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Synthetic ordinary parent fixture")
        let child = fixture.source.appendingPathComponent("Ordinary/Child")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let alias = fixture.source.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: child)
        let destination = URL(fileURLWithPath: alias.path + "/../New.pdf")
        #expect(destination.path.contains("Alias/../"))
        let before = try contents(of: fixture.root)
        try library.validateExternalExportDestination(destination)
        #expect(try contents(of: fixture.root) == before)
    }

    @Test(arguments: [false, true])
    func rejectsRelativeDanglingLinkThroughCatalogSymlinkAndParent(extensionless: Bool) throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let catalog = extensionless ? fixture.root.appendingPathComponent("UnextendedCatalog") : fixture.library
        let library = try LibrarySession.create(at: catalog, title: "Synthetic relative-link parent fixture")
        let child = catalog.appendingPathComponent("Child")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        let alias = fixture.source.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: child)
        let destination = fixture.source.appendingPathComponent("Dangling-export.json")
        try FileManager.default.createSymbolicLink(atPath: destination.path, withDestinationPath: "Alias/../New.json")
        let before = try contents(of: fixture.root)
        #expect(throws: LibraryError.self) { try library.validateExternalExportDestination(destination) }
        #expect(try contents(of: fixture.root) == before)
    }
}
