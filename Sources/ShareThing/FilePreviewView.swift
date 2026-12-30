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

    @State private var preview: FilePreview = .none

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
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.black, in: Circle())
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
                Text(name).font(.lexend(12)).lineLimit(1).truncationMode(.middle)
            }
            .padding(8)
        }
        .frame(width: maximumSize.width, alignment: .leading)
        .background(.white)
        .border(.black, width: Style.line)
        .contentShape(Rectangle())
        .task(id: url) {
            guard let url else { return }
            preview = await FilePreview.load(url)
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
