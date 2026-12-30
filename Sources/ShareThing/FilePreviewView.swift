import AppKit
import ShareThingCore
import SwiftUI
import UniformTypeIdentifiers

/// A file's name with a picture, its first lines, or its icon.
struct FilePreviewView: View {
    let name: String
    /// Nil while the file is on its way.
    let url: URL?
    let maximumSize: CGSize
    /// Whether to remember the preview. Only for files that don't change.
    let isCached: Bool
    /// Text to highlight in the name.
    let query: String
    /// Whether clicking it does something.
    let isClickable: Bool

    @State private var preview: FilePreview

    init(name: String, url: URL?, maximumSize: CGSize, isCached: Bool = false, query: String = "", isClickable: Bool = false) {
        self.name = name
        self.url = url
        self.maximumSize = maximumSize
        self.isCached = isCached
        self.query = query
        self.isClickable = isClickable
        // Start with the right size when scrolling back to a message.
        _preview = State(initialValue: isCached ? url.flatMap { PreviewCache[$0] } ?? .none : .none)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch preview {
            case .image(let image), .pdf(let image):
                picture(image)
                Line()
            case .video(let image):
                picture(image).overlay {
                    Image(systemName: "play.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.paper)
                        .frame(width: 36, height: 36)
                        .background(.ink, in: Circle())
                }
                Line()
            case .text(let text):
                Text(text)
                    .font(.lexend(11))
                    .lineLimit(6)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(width: maximumSize.width, alignment: .leading)
                Line()
            case .none:
                EmptyView()
            }
            HStack(spacing: 8) {
                if case .none = preview {
                    Image(nsImage: icon).resizable().frame(width: 32, height: 32)
                }
                Text(name.highlighting(query))
                    .font(.lexend(12))
                    // Don't cut off a match.
                    .lineLimit(query.isEmpty ? 1 : 4)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
            }
            .padding(8)
        }
        .frame(width: maximumSize.width, alignment: .leading)
        .background(.paper)
        .clickableOutline(isActive: isClickable)
        .contentShape(Rectangle())
        .task(id: url) {
            guard let url else { return }
            if isCached, let known = PreviewCache[url] {
                preview = known
                return
            }
            let loaded = await FilePreview.load(url)
            if isCached { PreviewCache[url] = loaded }
            preview = loaded
        }
    }

    private func picture(_ image: CGImage) -> some View {
        let (width, height) = (CGFloat(image.width), CGFloat(image.height))
        let scale = min(maximumSize.width / width, maximumSize.height / height)
        return Image(decorative: image, scale: 1)
            .resizable()
            .frame(width: width * scale, height: height * scale)
            .frame(width: maximumSize.width)
    }

    private var icon: NSImage {
        if let url, url.hasDirectoryPath { return NSWorkspace.shared.icon(for: .folder) }
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: (name as NSString).pathExtension) ?? .data)
    }
}

/// Recently shown previews, up to about 128 MB.
@MainActor private enum PreviewCache {
    private final class Entry {
        let preview: FilePreview
        init(_ preview: FilePreview) { self.preview = preview }
    }

    private static let entries: NSCache<NSURL, Entry> = {
        let cache = NSCache<NSURL, Entry>()
        cache.totalCostLimit = 128 << 20
        return cache
    }()

    static subscript(url: URL) -> FilePreview? {
        get { entries.object(forKey: url as NSURL)?.preview }
        set {
            guard let newValue else { return entries.removeObject(forKey: url as NSURL) }
            let cost = switch newValue {
            case .image(let image), .video(let image), .pdf(let image): image.bytesPerRow * image.height
            case .text, .none: 1024
            }
            entries.setObject(Entry(newValue), forKey: url as NSURL, cost: cost)
        }
    }
}
