import AIROOMFiles
import XCTest

/// Spelling only, so every host checks the rules of both systems.
final class PathRulesTests: XCTestCase {
    func testAbsolutePathsSplitIntoARootAndNames() throws {
        for (path, root, names) in [("C:\\a\\b", "C:/", ["a", "b"]), ("c:/a//b/", "c:/", ["a", "b"]), ("E:/", "E:/", []),
                                    ("\\\\server\\share\\a", "//server/share/", ["a"]), ("//server/share", "//server/share/", [])] {
            let found = try XCTUnwrap(PathRules.windows.rooted(path), path)
            XCTAssertEqual(found.root, root, path)
            XCTAssertEqual(found.names, names, path)
        }
        for path in ["", "a", "a/b", "C:", "C:a", "CC:/a", "\\a", "/a", "\\\\server", "\\\\\\server\\share",
                     "\\\\?\\C:\\a", "\\\\.\\C:\\a", "//?/C:/a", "é:/a"] {
            XCTAssertFalse(PathRules.windows.isAbsolute(path), path)
        }
        XCTAssertEqual(PathRules.posix.rooted("/a//b")?.names, ["a", "b"])
        XCTAssertFalse(PathRules.posix.isAbsolute("a/b"))
        XCTAssertFalse(PathRules.posix.isAbsolute("C:/a"))
    }

    func testNamesWindowsWouldRewriteOrOpenAsSomethingElse() {
        for name in ["", ".", "..", "...", "a.", "a ", "a:b", "a\\b", "a/b", "a?", "a*", "a<", "a>", "a|", "a\"", "a\u{1f}",
                     "nul", "NUL.txt", "con .txt", "CONIN$", "com1", "COM¹.log", "lpt9", "\u{301}a", "a/\u{301}b", "a:\u{301}b"] {
            XCTAssertFalse(PathRules.windows.isPlainName(name), name)
        }
        for name in ["a", " a", ".env", "a.b.c", "console", "com", "com10", "nulls.txt", "a~1", "範例 %00.txt", "cafe\u{301}"] {
            XCTAssertTrue(PathRules.windows.isPlainName(name), name)
        }
        for name in ["", ".", "..", "a\0b"] { XCTAssertFalse(PathRules.posix.isPlainName(name), name) }
        for name in ["a.", "a ", "a:b", "a\\b", "NUL", "a?"] { XCTAssertTrue(PathRules.posix.isPlainName(name), name) }
    }

    func testTheGitFolderUnderAllItsNames() {
        for name in [".git", ".GIT", "GIT~1", "git~12", "GI2837~1", "gi7eba~3"] {
            XCTAssertTrue(PathRules.windows.isGitFolder(name), name)
        }
        for name in ["git", ".github", "git~", "git~x", "gitx~1", "gi28~1", "backup~1"] {
            XCTAssertFalse(PathRules.windows.isGitFolder(name), name)
        }
        XCTAssertTrue(PathRules.posix.isGitFolder(".Git"))
        XCTAssertFalse(PathRules.posix.isGitFolder("GIT~1"))
    }

    func testComparingPathsAlreadySpelledOneWay() {
        for rules in [PathRules.posix, .windows] {
            XCTAssertEqual(rules.relative("/r/a/b", to: "/r"), "a/b")
            XCTAssertNil(rules.relative("/rx/a", to: "/r"))
            XCTAssertNil(rules.relative("/r", to: "/r"))
        }
        XCTAssertEqual(PathRules.posix.relative("/a", to: "/"), "a")
        XCTAssertEqual(PathRules.windows.relative("E:/a", to: "E:/"), "a")
        XCTAssertNil(PathRules.windows.relative("E:/cafe\u{301}/a", to: "E:/caf\u{e9}"), "NTFS keeps these two folders apart.")
        XCTAssertTrue(PathRules.windows.haveSameRoot("c:/a", "C:\\b"))
        XCTAssertFalse(PathRules.windows.haveSameRoot("C:/a", "D:/a"))
        XCTAssertFalse(PathRules.windows.haveSameRoot("//evil/share/a", "C:/a"))
        XCTAssertFalse(PathRules.windows.haveSameRoot("a", "a"))
        XCTAssertEqual(PathRules.windows.native("C:/a/b"), "C:\\a\\b")
        XCTAssertEqual(PathRules.posix.native("/a\\b"), "/a\\b")
    }

    func testSameIsAboutSpellingOnly() {
        XCTAssertTrue(PathRules.windows.isSame(#"C:\Work\報告"#, "c:/work/報告"))
        XCTAssertTrue(PathRules.windows.isSame("//Server/share/a", #"\\server\Share\A"#))
        XCTAssertFalse(PathRules.windows.isSame("C:/work", "D:/work"))
        XCTAssertFalse(PathRules.windows.isSame("C:/work", "C:/work/a"))
        XCTAssertFalse(PathRules.windows.isSame("C:/caf\u{E9}", "C:/cafe\u{301}"), "NTFS keeps these apart.")
        XCTAssertFalse(PathRules.posix.isSame("/work", "/Work"))
        XCTAssertTrue(PathRules.posix.isSame("/work", "/work"))
    }
}
