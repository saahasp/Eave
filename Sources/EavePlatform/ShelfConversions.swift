import AppKit
import CoreImage
import Foundation
import ImageIO
import EaveDomain
import PDFKit
import UniformTypeIdentifiers
import Vision

// Eave 2.6 · Notch Platform, shelf stream. Shelf actions that make a new file from items: image format conversion
// (ImageIO), image to PDF (PDFKit), ZIP (NSFileCoordinator) and background removal (Vision). Synchronous and
// nonisolated: the app runs them in detached tasks and cancels those tasks, and each checks for cancellation between
// steps. Each writes only to `destination`.

public enum ShelfConversionError: LocalizedError, Equatable {
    case unreadableImage(String)
    case cannotWrite(String)
    case noSubject(String)
    case compressionFailed

    public var errorDescription: String? {
        switch self {
        case .unreadableImage(let name): "“\(name)” couldn’t be read as an image."
        case .cannotWrite(let name): "“\(name)” couldn’t be written."
        case .noSubject(let name): "No subject was found in “\(name)”."
        case .compressionFailed: "The items couldn’t be compressed."
        }
    }
}

public enum ShelfImageFormat: String, Sendable, CaseIterable {
    case jpeg
    case png

    public var fileExtension: String { self == .jpeg ? "jpg" : "png" }
    public var type: UTType { self == .jpeg ? .jpeg : .png }
    public var title: String { self == .jpeg ? "JPEG" : "PNG" }
}

public enum ShelfConversion {
    /// Rewrites an image, including HEIC, as JPEG or PNG. Keeps orientation and metadata. Transparent areas become
    /// white in a JPEG, which has no alpha.
    public static func convert(_ source: URL, to format: ShelfImageFormat, destination: URL) throws {
        let name = source.lastPathComponent
        guard let image = CGImageSourceCreateWithURL(source as CFURL, nil), CGImageSourceGetCount(image) > 0,
              CGImageSourceGetStatusAtIndex(image, 0) == .statusComplete else {
            throw ShelfConversionError.unreadableImage(name)
        }
        try Task.checkCancellation()
        guard let output = CGImageDestinationCreateWithURL(destination as CFURL, format.type.identifier as CFString, 1, nil)
        else { throw ShelfConversionError.cannotWrite(destination.lastPathComponent) }
        var options: [CFString: Any] = [kCGImageDestinationBackgroundColor: CGColor(gray: 1, alpha: 1)]
        if format == .jpeg { options[kCGImageDestinationLossyCompressionQuality] = 0.9 }
        CGImageDestinationAddImageFromSource(output, image, 0, options as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw ShelfConversionError.cannotWrite(destination.lastPathComponent) }
    }

    /// One PDF with a page per image, each page the image's own size, in the given order.
    public static func makePDF(from images: [URL], destination: URL) throws {
        let document = PDFDocument()
        for source in images {
            try Task.checkCancellation()
            guard let image = NSImage(contentsOf: source), image.isValid, let page = PDFPage(image: image) else {
                throw ShelfConversionError.unreadableImage(source.lastPathComponent)
            }
            document.insert(page, at: document.pageCount)
        }
        try Task.checkCancellation()
        guard document.pageCount > 0, document.write(to: destination) else {
            throw ShelfConversionError.cannotWrite(destination.lastPathComponent)
        }
    }

    /// A ZIP of `items`, made by the system's own archiver through `NSFileCoordinator`'s `.forUploading` read of a
    /// folder, so no process is launched. A single folder is archived as itself. Anything else is first cloned into a
    /// folder named `name` in `work`, which is cheap on APFS.
    public static func zip(_ items: [URL], name: String, work: URL, destination: URL) throws {
        let manager = FileManager.default
        var folder: URL
        var staging: URL?
        if items.count == 1, (try? items[0].resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            folder = items[0]
        } else {
            let container = work.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            folder = container.appending(path: name, directoryHint: .isDirectory)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            staging = container
            var used = Set<String>()
            for item in items {
                try Task.checkCancellation()
                let itemName = ShelfNaming.unique(item.lastPathComponent, existing: used)
                used.insert(itemName)
                try manager.copyItem(at: item, to: folder.appending(path: itemName))
            }
        }
        defer { if let staging { try? manager.removeItem(at: staging) } }
        try Task.checkCancellation()

        var coordinationError: NSError?
        var moveError: (any Error)?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) { archive in
            // The archive is deleted when this block returns, so move it out now.
            do { try manager.moveItem(at: archive, to: destination) }
            catch {
                do { try manager.copyItem(at: archive, to: destination) } catch { moveError = error }
            }
        }
        if coordinationError != nil || moveError != nil { throw ShelfConversionError.compressionFailed }
        try Task.checkCancellation()
    }

    /// The image's subjects on a transparent background, as a PNG, using Vision's foreground instance mask.
    public static func removeBackground(_ source: URL, destination: URL) throws {
        let name = source.lastPathComponent
        guard let image = uprightImage(at: source) else { throw ShelfConversionError.unreadableImage(name) }
        try Task.checkCancellation()
        let handler = VNImageRequestHandler(cgImage: image)
        let request = VNGenerateForegroundInstanceMaskRequest()
        do { try handler.perform([request]) } catch { throw ShelfConversionError.noSubject(name) }
        try Task.checkCancellation()
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
            throw ShelfConversionError.noSubject(name)
        }
        let buffer = try observation.generateMaskedImage(ofInstances: observation.allInstances, from: handler,
                                                         croppedToInstancesExtent: false)
        let masked = CIImage(cvPixelBuffer: buffer)
        guard let result = CIContext().createCGImage(masked, from: masked.extent) else {
            throw ShelfConversionError.cannotWrite(destination.lastPathComponent)
        }
        try Task.checkCancellation()
        try writePNG(result, to: destination)
    }

    /// The full-size image with its EXIF orientation applied, so Vision and the output agree on which way is up.
    static func uprightImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        guard width > 0, height > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    public static func writePNG(_ image: CGImage, to destination: URL) throws {
        guard let output = CGImageDestinationCreateWithURL(destination as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw ShelfConversionError.cannotWrite(destination.lastPathComponent) }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw ShelfConversionError.cannotWrite(destination.lastPathComponent) }
    }
}
