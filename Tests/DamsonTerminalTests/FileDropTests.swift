import AppKit
import Metal
import XCTest
@testable import DamsonTerminal

/// A dropped file must arrive as its path, as one word, and as nothing else.
final class FileDropTests: XCTestCase {
    func testOrdinaryPathsStayReadable() {
        XCTAssertEqual(DroppedFiles.shellWord("/Users/me/a-b_c.1+2,3@2x.png"), "/Users/me/a-b_c.1+2,3@2x.png")
        XCTAssertEqual(DroppedFiles.shellWord("/tmp/한글 문서.txt"), "/tmp/한글\\ 문서.txt")
        XCTAssertEqual(DroppedFiles.shellWord("/tmp/$(id) & 'x'.txt"), "/tmp/\\$\\(id\\)\\ \\&\\ \\'x\\'.txt")
    }

    func testEveryFileIsFollowedByASpaceAndWebLinksAreLeftOut() {
        let urls = [URL(fileURLWithPath: "/tmp/a b"), URL(string: "https://example.com/x")!, URL(fileURLWithPath: "/tmp/c")]
        XCTAssertEqual(DroppedFiles.text(for: urls), "/tmp/a\\ b /tmp/c ")
        XCTAssertEqual(DroppedFiles.text(for: []), "")
    }

    func testTheShellReadsBackExactlyTheSamePath() throws {
        let ascii = String(String.UnicodeScalarView((1..<0x80).map { UnicodeScalar(UInt8($0)) }))
        let paths = ["/tmp/" + ascii.filter { $0 >= " " && $0 != "\u{7F}" }, "/tmp/" + ascii,
                     "/tmp/a\nrm -rf x\n", "/tmp/한글\u{1B}[201~7", "/tmp/c1\u{9B}x", "/tmp/e\u{301} 👩‍👩‍👧"]
        for shell in ["/bin/zsh", "/bin/bash"] {
            for path in paths {
                let word = DroppedFiles.shellWord(path)
                // What reaches the shell has been through the paste filter.
                let typed = String(decoding: PasteEncoder.encode(word, bracketed: false), as: UTF8.self)
                let process = Process(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: shell)
                process.arguments = (shell.hasSuffix("zsh") ? ["-f"] : ["--norc"]) + ["-c", "printf %s " + typed]
                process.standardOutput = pipe
                try process.run()
                let output = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                XCTAssertEqual(Array(output), Array(path.utf8), "\(shell): \(word)")
            }
        }
    }

    @MainActor
    func testDropTypesThePathAsAPaste() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        _ = NSApplication.shared
        let backend = Backend()
        let view = DamsonSurfaceView(session: DamsonSession(config: DamsonConfig(), backend: backend))
        XCTAssertTrue(view.registeredDraggedTypes.contains(.fileURL))

        let files = try Drag([URL(fileURLWithPath: "/tmp/a b.png") as NSURL, URL(fileURLWithPath: "/tmp/c") as NSURL])
        XCTAssertEqual(view.draggingEntered(files), .copy)
        XCTAssertTrue(view.performDragOperation(files))
        XCTAssertEqual(backend.take(), "/tmp/a\\ b.png /tmp/c ")

        backend.onData?(Data("\u{1B}[?2004h".utf8))
        XCTAssertTrue(view.performDragOperation(files))
        XCTAssertEqual(backend.take(), "\u{1B}[200~/tmp/a\\ b.png /tmp/c \u{1B}[201~")

        // A source that only offers to move keeps its file.
        files.draggingSourceOperationMask = .move
        XCTAssertEqual(view.draggingEntered(files), [])
    }

    @MainActor
    func testDropWithoutFilesIsRefused() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        _ = NSApplication.shared
        let backend = Backend()
        let view = DamsonSurfaceView(session: DamsonSession(config: DamsonConfig(), backend: backend))
        let link = try Drag([try XCTUnwrap(NSURL(string: "https://example.com/"))])
        XCTAssertEqual(view.draggingEntered(link), [])
        XCTAssertFalse(view.performDragOperation(link))
        XCTAssertEqual(backend.take(), "")
    }

    private final class Backend: SessionIOBackend {
        var onData: ((Data) -> Void)?
        var onExit: ((Int32) -> Void)?
        var written = Data()
        func spawn(argv: [String], env: [String: String], cwd: String?, cols: Int, rows: Int) throws {}
        func write(_ data: Data) { written.append(data) }
        func resize(cols: Int, rows: Int) {}
        func terminate() {}
        var childWorkingDirectory: String? { nil }
        var isRunningForegroundJob: Bool { false }
        func take() -> String {
            defer { written.removeAll() }
            return String(decoding: written, as: UTF8.self)
        }
    }

    /// A drag with its own pasteboard, so the person's clipboard is never touched.
    private final class Drag: NSObject, NSDraggingInfo {
        let draggingPasteboard = NSPasteboard.withUniqueName()
        var draggingSourceOperationMask: NSDragOperation = [.copy, .link, .generic, .move]

        init(_ objects: [NSPasteboardWriting]) throws {
            super.init()
            guard draggingPasteboard.writeObjects(objects) else { throw XCTSkip("No pasteboard server") }
        }
        deinit { draggingPasteboard.releaseGlobally() }

        var draggingDestinationWindow: NSWindow? { nil }
        var draggingLocation: NSPoint { .zero }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 1 }
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 0
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(
            options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any],
            using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    }
}
