import Foundation

public enum LibraryBookmark {
    public static func create(for url: URL) throws -> Data {
        let access = ScopedAccess(url)
        defer { withExtendedLifetime(access) {} }
        return try ScopedAccess.bookmark(url, readOnly: false)
    }
    public static func resolve(_ data: Data) throws -> URL { try ScopedAccess.resolve(data).url }
}
