import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// A small picture or excerpt of a file.
public enum FilePreview: Sendable {
    case image(CGImage)
    case video(CGImage)
    case pdf(CGImage)
    case text(String)
    /// Nothing to show but the icon and name.
    case none

    public static let maximumPixels = 720
    static let maximumLines = 6
    static let maximumLineLength = 120

    public static func load(_ url: URL) async -> FilePreview {
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .image) == true, let image = thumbnail(ofImage: url) { return .image(image) }
        if type?.conforms(to: .pdf) == true { return thumbnail(ofPDF: url).map { .pdf($0) } ?? .none }
        // Before video, because macOS takes TypeScript (.ts) for a video format.
        if type?.conforms(to: .rtf) != true, let text = firstLines(of: url) { return .text(text) }
        if type?.conforms(to: .movie) == true, let image = await thumbnail(ofVideo: url) { return .video(image) }
        return .none
    }

    private static func thumbnail(ofImage url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixels,
        ] as CFDictionary)
    }

    private static func thumbnail(ofPDF url: URL) -> CGImage? {
        guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
        let size = CGSize(width: maximumPixels, height: maximumPixels)
        return page.thumbnail(of: size, for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private static func thumbnail(ofVideo url: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maximumPixels, height: maximumPixels)
        // A little way in, because many videos start with a black frame.
        let time = CMTime(seconds: 0.5, preferredTimescale: 600)
        return try? await generator.image(at: time).image
    }

    /// The start of a file if it is human-readable text, whatever its extension. Otherwise nil.
    static func firstLines(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4096), let text = decode(data) else { return nil }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let excerpt = lines.prefix(maximumLines)
            .map { $0.count > maximumLineLength ? $0.prefix(maximumLineLength) + "…" : $0 }
            .joined(separator: "\n")
            .replacingOccurrences(of: "\t", with: "    ")
        return excerpt.allSatisfy(\.isWhitespace) ? nil : excerpt
    }

    private static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data.prefix(data.count & ~1), encoding: .utf16)
        }
        // The cut may be in the middle of a character of up to 4 bytes.
        for cut in 0...3 where data.count > cut {
            guard let text = String(data: data.dropLast(cut), encoding: .utf8) else { continue }
            let isBinary = text.unicodeScalars.contains { $0.value < 32 && !"\t\n\r\u{0C}\u{1B}".unicodeScalars.contains($0) }
            return isBinary ? nil : text.trimmingPrefix("\u{FEFF}").description
        }
        return nil
    }
}
