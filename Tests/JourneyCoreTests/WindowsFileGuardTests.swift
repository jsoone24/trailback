import Testing
@testable import JourneyCore

struct WindowsFileGuardTests {
    @Test func deviceNamesAndTrailingDotsOrSpacesCannotBeOpened() {
        for name in ["CON.jpg", "con.JPG", "NUL", "com1.png", "LPT9.heic", "aux.tar.jpg", "a .jpg.", "photo.jpg ", "x."] {
            #expect(WindowsFileGuard.isUnopenableName(name), "\(name)")
        }
    }

    @Test func ordinaryNamesPass() {
        for name in ["a .jpg", "IMG_0001.JPG", "console.jpg", "COM10.jpg", "사진 🌅.jpg", "Thumbs.db", "desktop.ini", ".hidden"] {
            #expect(!WindowsFileGuard.isUnopenableName(name), "\(name)")
        }
    }
}

struct WindowsPathMendingTests {
    @Test func bentPathsAreMended() {
        let cases: [(String, String)] = [
            ("C:/Users/someone/photos/X:/P1.jpg", "X:/P1.jpg"),
            ("/localhost/C$/photos/교토 여행 📷/P1.jpg", "//localhost/C$/photos/교토 여행 📷/P1.jpg"),
            ("/X:/a/b.jpg", "X:/a/b.jpg"),
            ("D:\\a\\b.jpg", "D:/a/b.jpg"),
        ]
        for (bent, mended) in cases { #expect(WindowsFileGuard.mendedWindowsPath(bent) == mended, "\(bent)") }
    }

    @Test func pathsThatWereNotBentStay() {
        for path in ["C:/Users/someone/a b/c.jpg", "//host/share/a.jpg", "X:/P1.jpg", "C:/a/사진 🌅.jpg"] {
            #expect(WindowsFileGuard.mendedWindowsPath(path) == path, "\(path)")
        }
    }
}
