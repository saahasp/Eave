import CoreGraphics
import Foundation
import ImageIO
import EaveDomain
import EavePlatform
import PDFKit
import Testing
import UniformTypeIdentifiers

// Eave 2.6 · Notch Platform, shelf stream: the index, retention, naming, size limit, and the file actions on
// synthetic images in a temporary folder.

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "eave-shelf-tests-\(UUID().uuidString)",
                                                               directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// A synthetic gradient image with a transparent margin, written as `type`.
private func writeImage(to url: URL, type: UTType = .png, width: Int = 64, height: Int = 48) throws {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.clear(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
    context.fill(CGRect(x: 8, y: 8, width: width - 16, height: height - 16))
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
}

private func imageType(at url: URL) -> String? {
    CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceGetType($0) as String? }
}

private func pixelSize(at url: URL) -> (Int, Int)? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
    return (width, height)
}

@Suite struct NotchShelfIndexTests {
    let added = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func theIndexRoundTripsOrderPinsAndDates() throws {
        let index = ShelfIndex(items: [
            ShelfEntry(fileName: "Notes.txt", kind: .text, added: added, pinned: true, byteCount: 12),
            ShelfEntry(fileName: "Photo.png", kind: .image, added: added.addingTimeInterval(-60)),
        ])
        let decoded = ShelfIndex.decode(try index.encoded())
        #expect(decoded == index)
        #expect(decoded.items.map(\.fileName) == ["Notes.txt", "Photo.png"])
        #expect(decoded.items[0].pinned)
    }

    @Test func aPreReleaseBareArrayIndexMigrates() throws {
        let json = """
        [{"fileName": "Report.pdf", "added": "2026-12-20T10:00:00Z", "pinned": true},
         {"fileName": "Shot.heic"}, {"fileName": "Site.webloc", "kind": "unknown-kind"}]
        """
        let index = ShelfIndex.decode(Data(json.utf8))
        #expect(index.version == ShelfIndex.currentVersion)
        #expect(index.items.map(\.fileName) == ["Report.pdf", "Shot.heic", "Site.webloc"])
        #expect(index.items[0].pinned)
        #expect(index.items[0].kind == .file)
        #expect(index.items[1].kind == .image)
        #expect(index.items[1].added == .distantPast)
        #expect(index.items[2].kind == .link)
        #expect(Set(index.items.map(\.id)).count == 3)
    }

    @Test func aDamagedIndexLoadsEmpty() {
        #expect(ShelfIndex.decode(Data("{not json".utf8)).items.isEmpty)
        #expect(ShelfIndex.decode(nil).items.isEmpty)
    }

    @Test func reconcilingDropsMissingFilesAndAdoptsUnknownOnesNewestFirst() {
        let index = ShelfIndex(items: [
            ShelfEntry(fileName: "kept.pdf", kind: .file, added: added, pinned: true),
            ShelfEntry(fileName: "gone.pdf", kind: .file, added: added),
            ShelfEntry(fileName: "KEPT.pdf", kind: .file, added: added),
        ])
        let files = [
            ShelfIndex.DiskFile(name: "Kept.pdf", isDirectory: false, created: added, byteCount: 10),
            ShelfIndex.DiskFile(name: "older.png", isDirectory: false, created: added.addingTimeInterval(-10)),
            ShelfIndex.DiskFile(name: "Folder", isDirectory: true, created: added.addingTimeInterval(10)),
            ShelfIndex.DiskFile(name: ".DS_Store", isDirectory: false, created: added),
        ]
        let now = added.addingTimeInterval(30 * 86_400)
        let reconciled = index.reconciled(with: files, now: now)
        #expect(reconciled.items.map(\.fileName) == ["Folder", "older.png", "Kept.pdf"])
        // Recovered files count as added now, so cleanup can't delete them by their source's creation date.
        #expect(reconciled.items[0].added == now)
        #expect(reconciled.items[2].added == added)
        #expect(reconciled.items[0].kind == .folder)
        #expect(reconciled.items[1].kind == .image)
        #expect(reconciled.items[2].pinned)
        #expect(reconciled.items[2].byteCount == 10)
    }

    @Test func theFolderPersistsAndReconcilesItsIndex() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ShelfFiles(root: root)
        try files.prepare()
        let excluded = try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)
        let name = try files.write(Data("hello".utf8), as: "Hello.txt", existing: [])
        try files.save(ShelfIndex(items: [ShelfEntry(fileName: name, kind: .text, added: added, pinned: true)]))
        let stray = try files.write(Data("stray".utf8), as: "Stray.txt", existing: [])
        let loaded = files.loadIndex()
        #expect(Set(loaded.items.map(\.fileName)) == [name, stray])
        #expect(loaded.items.first { $0.fileName == name }?.pinned == true)
        try files.remove(name)
        #expect(files.loadIndex().items.map(\.fileName) == [stray])
    }
}

@Suite struct NotchShelfRetentionTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func entry(_ name: String, age: TimeInterval, pinned: Bool = false) -> ShelfEntry {
        ShelfEntry(fileName: name, kind: .file, added: now.addingTimeInterval(-age), pinned: pinned)
    }

    @Test func theDefaultKeepsItemsThreeDays() {
        #expect(ShelfRetention.standard == .threeDays)
        let entries = [entry("fresh", age: 2 * 86_400), entry("old", age: 3 * 86_400), entry("older", age: 9 * 86_400)]
        #expect(ShelfCleanup.expired(entries, retention: .standard, now: now).map(\.fileName) == ["old", "older"])
    }

    @Test func eachPeriodExpiresAtItsBoundary() {
        let entries = [entry("hour", age: 3_600), entry("day", age: 86_400), entry("week", age: 7 * 86_400)]
        #expect(ShelfCleanup.expired(entries, retention: .oneDay, now: now).map(\.fileName) == ["day", "week"])
        #expect(ShelfCleanup.expired(entries, retention: .oneWeek, now: now).map(\.fileName) == ["week"])
        #expect(ShelfCleanup.expired(entries, retention: .never, now: now).isEmpty)
    }

    @Test func pinnedItemsNeverExpire() {
        let entries = [entry("pinned", age: 30 * 86_400, pinned: true), entry("loose", age: 30 * 86_400)]
        #expect(ShelfCleanup.expired(entries, retention: .oneDay, now: now).map(\.fileName) == ["loose"])
    }

    @Test func draggedOutItemsKeepTheirFilesForAnHourEvenWhenPinnedOrKeptForever() {
        let entries = [
            ShelfEntry(fileName: "recent", kind: .file, added: now, pinned: true, removedAt: now.addingTimeInterval(-600)),
            ShelfEntry(fileName: "due", kind: .file, added: now, pinned: true, removedAt: now.addingTimeInterval(-3_600)),
        ]
        #expect(ShelfCleanup.expired(entries, retention: .never, now: now).map(\.fileName) == ["due"])
        #expect(ShelfCleanup.nextGraceDeadline(entries) == now)
        #expect(ShelfCleanup.nextGraceDeadline([entry("loose", age: 0)]) == nil)
        #expect(!entries[0].isVisible)
    }

    @Test func cleanupRunsDailyAndRetentionHasStableKeys() {
        #expect(ShelfCleanup.interval == 86_400)
        #expect(ShelfRetention.allCases.map(\.rawValue) == ["oneDay", "threeDays", "oneWeek", "never"])
    }
}

@Suite struct NotchShelfNamingTests {
    @Test func collisionsCountUpCaseInsensitively() {
        #expect(ShelfNaming.unique("Report.pdf", existing: []) == "Report.pdf")
        #expect(ShelfNaming.unique("Report.pdf", existing: ["report.PDF"]) == "Report 2.pdf")
        #expect(ShelfNaming.unique("Report.pdf", existing: ["Report.pdf", "Report 2.pdf"]) == "Report 3.pdf")
        #expect(ShelfNaming.unique("Report 2.pdf", existing: ["Report 2.pdf"]) == "Report 3.pdf")
        #expect(ShelfNaming.unique("Folder", existing: ["Folder"]) == "Folder 2")
        #expect(ShelfNaming.unique("archive.tar.gz", existing: ["archive.tar.gz"]) == "archive.tar 2.gz")
    }

    @Test func namesAreSafePathComponents() {
        #expect(ShelfNaming.sanitized("a/b:c.txt") == "a-b-c.txt")
        #expect(ShelfNaming.sanitized("..hidden") == "hidden")
        #expect(ShelfNaming.sanitized("   ") == "Item")
        let long = String(repeating: "é", count: 300) + ".png"
        let short = ShelfNaming.sanitized(long)
        #expect(short.utf8.count <= 255)
        #expect(short.hasSuffix(".png"))
    }

    @Test func textAndLinksGetReadableNames() throws {
        #expect(ShelfNaming.textFileName(for: "Buy milk\nand eggs") == "Buy milk.txt")
        #expect(ShelfNaming.textFileName(for: "\n") == "Text.txt")
        #expect(ShelfNaming.textFileName(for: String(repeating: "word ", count: 20)).count <= 46)
        let url = try #require(URL(string: "https://example.com/path?q=1"))
        #expect(ShelfNaming.linkFileName(for: url) == "example.com.webloc")
        #expect(ShelfNaming.linkFileName(for: url, title: "Example: Docs") == "Example- Docs.webloc")
        let plist = try PropertyListSerialization.propertyList(from: ShelfNaming.weblocData(for: url), format: nil)
        #expect((plist as? [String: String])?["URL"] == url.absoluteString)
        #expect(ShelfEntry(fileName: "Example.webloc", kind: .link, added: .now).displayName == "Example")
    }

    @Test func copiesIntoTheShelfAvoidExistingNames() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ShelfFiles(root: root)
        try files.prepare()
        let source = root.appending(path: "Note.txt")
        try Data("one".utf8).write(to: source)
        let first = try files.copy(source, as: "Note.txt", existing: [])
        let second = try files.copy(source, as: "Note.txt", existing: [])
        let reserved = try files.copy(source, as: "Note.txt", existing: ["Note 3.txt"])
        #expect([first, second, reserved] == ["Note.txt", "Note 2.txt", "Note 4.txt"])
        #expect(try String(contentsOf: files.url(for: second), encoding: .utf8) == "one")
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.work.path(percentEncoded: false)).isEmpty)
    }
}

@Suite struct NotchShelfLimitTests {
    @Test func itemsAboveFourGigabytesAreRefused() {
        #expect(ShelfLimit.maximumBytes == 4_294_967_296)
        #expect(ShelfLimit.check(name: "a.mov", byteCount: ShelfLimit.maximumBytes) == .accept)
        guard case .tooLarge(let message) = ShelfLimit.check(name: "a.mov", byteCount: ShelfLimit.maximumBytes + 1) else {
            Issue.record("Expected a refusal")
            return
        }
        #expect(message.contains("a.mov"))
        #expect(message.contains("4"))
    }

    @Test func folderSizesAddUpAndStopPastTheLimit() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appending(path: "a/b", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(count: 1_000).write(to: root.appending(path: "a/one"))
        try Data(count: 2_000).write(to: nested.appending(path: "two"))
        #expect(ShelfFiles.byteCount(of: root) == 3_000)
        #expect(ShelfFiles.byteCount(of: nested.appending(path: "two")) == 2_000)
        #expect(ShelfFiles.byteCount(of: root, limit: 500) <= 3_000)
    }
}

@Suite struct NotchShelfConversionTests {
    @Test func pngConvertsToJPEGAndBack() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let png = root.appending(path: "Synthetic.png")
        try writeImage(to: png)
        let jpeg = root.appending(path: "Synthetic.jpg")
        try ShelfConversion.convert(png, to: .jpeg, destination: jpeg)
        #expect(imageType(at: jpeg) == UTType.jpeg.identifier)
        #expect(pixelSize(at: jpeg)?.0 == 64)
        let back = root.appending(path: "Back.png")
        try ShelfConversion.convert(jpeg, to: .png, destination: back)
        #expect(imageType(at: back) == UTType.png.identifier)
    }

    @Test func heicConvertsToJPEGWhenTheEncoderExists() throws {
        let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        guard types.contains(UTType.heic.identifier) else { return }
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let heic = root.appending(path: "Synthetic.heic")
        try writeImage(to: heic, type: .heic)
        let jpeg = root.appending(path: "Synthetic.jpg")
        try ShelfConversion.convert(heic, to: .jpeg, destination: jpeg)
        #expect(imageType(at: jpeg) == UTType.jpeg.identifier)
        #expect(pixelSize(at: jpeg).map { [$0.0, $0.1] } == [64, 48])
    }

    @Test func somethingThatIsntAnImageIsRefused() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let text = root.appending(path: "Plain.txt")
        try Data("not an image".utf8).write(to: text)
        #expect(throws: ShelfConversionError.unreadableImage("Plain.txt")) {
            try ShelfConversion.convert(text, to: .png, destination: root.appending(path: "out.png"))
        }
    }

    @Test func imagesCombineIntoOnePDFPageEach() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appending(path: "one.png")
        let second = root.appending(path: "two.jpg")
        try writeImage(to: first)
        try writeImage(to: second, type: .jpeg, width: 30, height: 90)
        let pdf = root.appending(path: "Combined.pdf")
        try ShelfConversion.makePDF(from: [first, second], destination: pdf)
        let document = try #require(PDFDocument(url: pdf))
        #expect(document.pageCount == 2)
        let bounds = try #require(document.page(at: 1)?.bounds(for: .mediaBox))
        #expect(bounds.height > bounds.width)
    }

    @Test func itemsCompressIntoAZIP() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let work = root.appending(path: "Work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let a = root.appending(path: "alpha.txt")
        let b = root.appending(path: "beta.txt")
        try Data("alpha".utf8).write(to: a)
        try Data("beta".utf8).write(to: b)
        let archive = root.appending(path: "Archive.zip")
        try ShelfConversion.zip([a, b], name: "Archive", work: work, destination: archive)
        let data = try Data(contentsOf: archive)
        #expect(data.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))
        #expect(data.range(of: Data("Archive/alpha.txt".utf8)) != nil)
        #expect(data.range(of: Data("Archive/beta.txt".utf8)) != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path(percentEncoded: false)).isEmpty)
    }

    @Test func aSingleFolderZipsAsItself() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "Project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appending(path: "file.txt"))
        let archive = root.appending(path: "Project.zip")
        try ShelfConversion.zip([folder], name: "Project", work: root, destination: archive)
        let data = try Data(contentsOf: archive)
        #expect(data.range(of: Data("Project/file.txt".utf8)) != nil)
    }

    @Test func aCancelledConversionStops() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let png = root.appending(path: "Synthetic.png")
        try writeImage(to: png)
        let destination = root.appending(path: "out.pdf")
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            try ShelfConversion.makePDF(from: [png], destination: destination)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)))
    }
}
