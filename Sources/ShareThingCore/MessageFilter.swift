import Foundation
import UniformTypeIdentifiers

/// A general type of content that a conversation can be filtered by.
public enum ContentKind: String, CaseIterable, Hashable, Sendable {
    case noAttachment, image, gif, movie, audio, pdf, document, code, markdown, plaintext, link, archive, binary

    /// What a file's name says about its content. A GIF is also an image. Nil if the name says nothing.
    static func kinds(ofFileNamed name: String) -> Set<ContentKind>? {
        let lowercased = name.lowercased()
        let fileExtension = (lowercased as NSString).pathExtension
        if fileExtension.isEmpty { return codeFileNames.contains(lowercased) ? [.code] : nil }
        if fileExtension == "gif" { return [.image, .gif] }
        // Before the system's types, because macOS takes TypeScript (.ts) for a video format,
        // and only knows some formats when an app that opens them is installed.
        if let kind = kindsByExtension[fileExtension] { return [kind] }
        guard let type = UTType(filenameExtension: fileExtension) else { return nil }
        return systemTypes.first { type.conforms(to: $0.0) }.map { [$0.1] }
    }

    private static let systemTypes: [(UTType, ContentKind)] = [
        (.image, .image), (.pdf, .pdf), (.audio, .audio), (.audiovisualContent, .movie), (.sourceCode, .code),
        (.archive, .archive), (.diskImage, .archive), (.presentation, .document), (.spreadsheet, .document),
        (.rtf, .document), (.plainText, .plaintext),
    ]

    private static let codeFileNames: Set<String> = [
        "makefile", "dockerfile", "gemfile", "rakefile", "podfile", "procfile", "brewfile", "jenkinsfile",
    ]

    private static let kindsByExtension: [String: ContentKind] = {
        let extensions: [ContentKind: String] = [
            .markdown: "md markdown mdown mkd mdx",
            .plaintext: "txt text log",
            .code: """
                swift m mm h hpp hh c cc cpp cxx cs java kt kts scala go rs zig js mjs cjs jsx ts mts cts tsx vue svelte \
                py pyi ipynb rb php pl pm lua r jl dart ex exs erl hs ml clj lisp el sh bash zsh fish ps1 bat cmd sql \
                html htm css scss sass less json jsonl json5 xml yaml yml toml ini cfg conf plist gradle cmake mk \
                tf proto graphql glsl metal wgsl asm s diff patch
                """,
            .movie: "mkv webm avi wmv flv mov mp4 m4v mpg mpeg",
            .audio: "mp3 m4a wav aif aiff flac ogg oga opus mid midi",
            .document: "doc docx dot dotx xls xlsx csv tsv ppt pptx pages numbers key odt ods odp rtf rtfd epub",
            .archive: "zip gz tgz tar bz2 tbz xz zst 7z rar dmg pkg iso jar",
        ]
        return extensions.reduce(into: [:]) { result, entry in
            for name in entry.value.split(separator: " ") { result[String(name)] = entry.key }
        }
    }()
}

/// Which messages of a conversation to show: those that contain the text and are of any of the kinds.
public struct MessageFilter: Hashable, Sendable {
    /// Shorter text matches too much to be useful, and is ignored.
    public static let minimumTextLength = 3

    public var text = ""
    public var kinds: Set<ContentKind> = []

    public init(text: String = "", kinds: Set<ContentKind> = []) {
        self.text = text
        self.kinds = kinds
    }

    private var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The text to look for, without spaces around it. Empty if it is too short.
    public var query: String { trimmedText.count < Self.minimumTextLength ? "" : trimmedText }
    /// Whether some text was entered, but not enough to look for.
    public var isTextTooShort: Bool { !trimmedText.isEmpty && query.isEmpty }
    public var isEmpty: Bool { query.isEmpty && kinds.isEmpty }
    /// The same filter without text that has no effect.
    public var applied: MessageFilter { MessageFilter(text: query, kinds: kinds) }

    /// Every place where `query` occurs in `text`, whatever the case.
    public static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        guard !query.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var start = text.startIndex
        while let range = text.range(of: query, options: .caseInsensitive, range: start..<text.endIndex),
              !range.isEmpty {
            ranges.append(range)
            start = range.upperBound
        }
        return ranges
    }

    /// The positions of the messages that match. Runs in the background, and stops when its task is cancelled.
    /// - Parameter fileURL: Where a message's file is, to tell text from binary if its name doesn't.
    nonisolated func matches(
        in messages: [ChatMessage], fileURL: @Sendable (ChatMessage) -> URL?
    ) async throws -> [Int] {
        let query = query
        var kindsByName: [String: Set<ContentKind>?] = [:]

        func kinds(of message: ChatMessage) -> Set<ContentKind> {
            switch message.body {
            case .text(let text):
                guard self.kinds.contains(.link), Links.hasWebLink(in: text) else { return [.noAttachment] }
                return [.noAttachment, .link]
            case .file(let info):
                let fileExtension = (info.name as NSString).pathExtension
                let key = fileExtension.isEmpty ? info.name : ".\(fileExtension)"
                let named: Set<ContentKind>?
                if let known = kindsByName[key] {
                    named = known
                } else {
                    named = ContentKind.kinds(ofFileNamed: info.name)
                    kindsByName[key] = .some(named)
                }
                if let named { return named }
                return fileURL(message).flatMap(FilePreview.firstLines) == nil ? [.binary] : [.plaintext]
            }
        }

        var result: [Int] = []
        for (index, message) in messages.enumerated() {
            if index % 256 == 0 { try Task.checkCancellation() }
            if !query.isEmpty {
                let text = switch message.body {
                case .text(let text): text
                case .file(let info): info.name
                }
                guard text.range(of: query, options: .caseInsensitive) != nil else { continue }
            }
            if !self.kinds.isEmpty, self.kinds.isDisjoint(with: kinds(of: message)) { continue }
            result.append(index)
        }
        return result
    }
}

/// Finds web and email addresses in text.
public enum Links {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    public static func find(in text: String) -> [(range: Range<String.Index>, url: URL)] {
        guard mayContainLink(text) else { return [] }
        let matches = detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        return matches.compactMap { match in
            guard let url = match.url, ["http", "https", "mailto"].contains(url.scheme?.lowercased()),
                  let range = Range(match.range, in: text) else { return nil }
            return (range, url)
        }
    }

    static func hasWebLink(in text: String) -> Bool {
        find(in: text).contains { $0.url.scheme?.lowercased() != "mailto" }
    }

    /// The detector is slow, and every address has a dot or colon with something right after it.
    private static func mayContainLink(_ text: String) -> Bool {
        var afterMark = false
        for byte in text.utf8 {
            if afterMark, byte > 32 { return true }
            afterMark = byte == UInt8(ascii: ".") || byte == UInt8(ascii: ":")
        }
        return false
    }
}
