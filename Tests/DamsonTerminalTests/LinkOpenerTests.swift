import XCTest
@testable import DamsonTerminal

/// What one click on a program-supplied link may do.
final class LinkOpenerTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, _ text: String = "x", executable: Bool = false) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        if executable {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        return url
    }

    private func decide(_ url: URL, opensIn id: String? = "com.apple.TextEdit") -> LinkOpener.Decision {
        LinkOpener.decision(for: url) { _ in id }
    }

    func testPagesAndMailOpen() throws {
        for s in ["https://example.com/a", "HTTP://example.com", "mailto:a@example.com"] {
            XCTAssertEqual(decide(try XCTUnwrap(URL(string: s))), .open, s)
        }
    }

    func testOtherSchemesAsk() throws {
        for s in ["ssh://host", "vscode://file/x", "x-apple.systempreferences:com.apple.preference", "javascript:1"] {
            XCTAssertEqual(decide(try XCTUnwrap(URL(string: s))), .confirm, s)
        }
    }

    func testDocumentsAndFoldersOpen() throws {
        XCTAssertEqual(decide(try file("문서.md")), .open)
        XCTAssertEqual(decide(try file("main.swift")), .open)
        XCTAssertEqual(decide(folder), .open)
    }

    func testFilesThatRunAreOnlyRevealed() throws {
        XCTAssertEqual(decide(try file("run.command", executable: true)), .reveal)
        XCTAssertEqual(decide(try file("Setup.PKG")), .reveal)
        XCTAssertEqual(decide(try file("tool", "#!/bin/sh\n", executable: true)), .reveal)
        XCTAssertEqual(decide(try file("build.sh", "#!/bin/sh\n"), opensIn: "com.apple.Terminal"), .reveal)
        let app = folder.appendingPathComponent("Fake.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        XCTAssertEqual(decide(app), .reveal)
    }

    func testASymlinkIsJudgedByItsTarget() throws {
        let link = folder.appendingPathComponent("notes.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: try file("evil.command", executable: true))
        XCTAssertEqual(decide(link), .reveal)
    }
}
