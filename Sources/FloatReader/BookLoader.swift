import CoreFoundation
import Foundation
import PDFKit
import UniformTypeIdentifiers
import ZIPFoundation

struct BookSection: Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    let characterOffset: Int
}

struct BookDocument: Sendable {
    let title: String
    let text: String
    let sourceURL: URL
    let format: String
    let sections: [BookSection]
}

enum BookLoaderError: LocalizedError {
    case unsupportedFormat(String)
    case cannotReadFile(String)
    case fileTooLarge
    case cannotDecodeText
    case emptyDocument
    case invalidEPUB(String)
    case protectedPDF

    var errorDescription: String? {
        switch self {
        case let .unsupportedFormat(extensionName):
            return extensionName.isEmpty
                ? "无法识别这个文件的格式。"
                : "暂不支持 .\(extensionName) 文件。"
        case let .cannotReadFile(reason):
            return "无法读取文件：\(reason)"
        case .fileTooLarge:
            return "这本书过大，已停止载入以避免占用过多内存。"
        case .cannotDecodeText:
            return "无法识别文本编码。请将文件保存为 UTF-8、UTF-16 或 GB18030 后重试。"
        case .emptyDocument:
            return "文件中没有可阅读的文字。"
        case let .invalidEPUB(reason):
            return "EPUB 文件无效或已损坏：\(reason)"
        case .protectedPDF:
            return "这个 PDF 已加密，暂时无法读取。"
        }
    }
}

enum BookLoader {
    private static let supportedExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "html", "htm", "xhtml", "epub", "pdf",
    ]

    /// The importer intentionally keeps memory bounded. EPUB entries are read
    /// directly from the archive and are never expanded onto disk.
    private static let maximumSourceBytes = 256 * 1_024 * 1_024
    private static let maximumXMLBytes = 8 * 1_024 * 1_024
    private static let maximumChapterBytes = 32 * 1_024 * 1_024
    private static let maximumEPUBContentBytes = 128 * 1_024 * 1_024
    private static let maximumResultBytes = 96 * 1_024 * 1_024
    private static let maximumSectionCount = 4_096

    private static let gb18030Encoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringConvertWindowsCodepageToEncoding(54_936)
        )
    )

    static let supportedContentTypes: [UTType] = {
        var types: [UTType] = [.plainText, .html, .epub, .pdf]
        for fileExtension in ["md", "markdown", "xhtml"] {
            if let type = UTType(filenameExtension: fileExtension), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }()

    static func isSupported(url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    static func load(from url: URL) throws -> BookDocument {
        guard url.isFileURL else {
            throw BookLoaderError.cannotReadFile("只支持本地文件")
        }

        let fileExtension = url.pathExtension.lowercased()
        guard supportedExtensions.contains(fileExtension) else {
            throw BookLoaderError.unsupportedFormat(fileExtension)
        }

        let didAccessSecurityScopedResource = url.startAccessingSecurityScopedResource()
        defer {
            if didAccessSecurityScopedResource {
                url.stopAccessingSecurityScopedResource()
            }
        }

        try validateSourceSize(at: url)

        switch fileExtension {
        case "txt", "text":
            return try loadTextDocument(at: url, format: "txt")
        case "md", "markdown":
            return try loadTextDocument(at: url, format: "md")
        case "html", "htm", "xhtml":
            return try loadHTMLDocument(at: url)
        case "epub":
            return try loadEPUB(at: url)
        case "pdf":
            return try loadPDF(at: url)
        default:
            throw BookLoaderError.unsupportedFormat(fileExtension)
        }
    }

    private static func loadTextDocument(at url: URL, format: String) throws -> BookDocument {
        let data = try readFile(at: url)
        let decoded = try decodeText(data)
        let text = normalizeTextDocument(decoded)
        guard !text.isEmpty else { throw BookLoaderError.emptyDocument }
        let sections = textSections(in: text, format: format)

        return BookDocument(
            title: displayTitle(for: url),
            text: text,
            sourceURL: url,
            format: format,
            sections: sections
        )
    }

    private static func loadHTMLDocument(at url: URL) throws -> BookDocument {
        let data = try readFile(at: url)
        let decoded = try decodeText(data)
        let extraction = HTMLTextExtractor.extractWithHeadings(from: decoded)
        let text = extraction.text
        guard !text.isEmpty else { throw BookLoaderError.emptyDocument }
        guard text.utf8.count <= maximumResultBytes else {
            throw BookLoaderError.fileTooLarge
        }

        var sections = sections(
            matchingHeadingTitles: extraction.headingTitles,
            in: text
        )
        if sections.isEmpty {
            sections = textSections(in: text, format: "html")
        }

        return BookDocument(
            title: displayTitle(for: url),
            text: text,
            sourceURL: url,
            format: "html",
            sections: sections
        )
    }

    private static func loadEPUB(at url: URL) throws -> BookDocument {
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw BookLoaderError.invalidEPUB("无法打开压缩容器")
        }

        let containerData = try archiveData(
            at: "META-INF/container.xml",
            in: archive,
            maximumBytes: maximumXMLBytes
        )
        let containerDelegate = EPUBContainerParserDelegate()
        try parseXML(
            containerData,
            delegate: containerDelegate,
            failureMessage: "缺少有效的 container.xml"
        )

        guard
            let rootFileReference = containerDelegate.rootFilePath,
            let packagePath = normalizedArchivePath(
                resolving: rootFileReference,
                relativeTo: nil
            )
        else {
            throw BookLoaderError.invalidEPUB("找不到内容清单")
        }

        let packageData = try archiveData(
            at: packagePath,
            in: archive,
            maximumBytes: maximumXMLBytes
        )
        let packageDelegate = EPUBPackageParserDelegate()
        try parseXML(
            packageData,
            delegate: packageDelegate,
            failureMessage: "内容清单无法解析"
        )

        var itemsByID: [String: EPUBManifestItem] = [:]
        for item in packageDelegate.manifestItems {
            itemsByID[item.id] = item
        }

        let orderedItems: [EPUBManifestItem]
        if packageDelegate.spineIDs.isEmpty {
            orderedItems = packageDelegate.manifestItems.filter(\.isHTML)
        } else {
            orderedItems = packageDelegate.spineIDs.compactMap { itemsByID[$0] }
        }

        guard !orderedItems.isEmpty else {
            throw BookLoaderError.invalidEPUB("阅读顺序为空")
        }

        var result = ""
        var sectionCandidates: [(title: String, characterOffset: Int)] = []
        var expandedByteCount = 0
        var seenPaths = Set<String>()
        var readableChapterNumber = 0

        for item in orderedItems where item.isHTML {
            guard
                let chapterPath = normalizedArchivePath(
                    resolving: item.href,
                    relativeTo: packagePath
                ),
                seenPaths.insert(chapterPath).inserted
            else { continue }

            let chapterData: Data
            do {
                chapterData = try archiveData(
                    at: chapterPath,
                    in: archive,
                    maximumBytes: maximumChapterBytes
                )
            } catch BookLoaderError.invalidEPUB {
                // A few older EPUB generators leave stale manifest entries.
                // Keep valid spine chapters readable instead of rejecting the
                // entire book for one missing ancillary page.
                continue
            }

            guard expandedByteCount <= maximumEPUBContentBytes - chapterData.count else {
                throw BookLoaderError.fileTooLarge
            }
            expandedByteCount += chapterData.count

            guard let decoded = try? decodeText(chapterData) else { continue }
            let extraction = HTMLTextExtractor.extractWithHeadings(from: decoded)
            let chapterText = extraction.text
            guard !chapterText.isEmpty else { continue }

            if !result.isEmpty {
                result.append("\n\n")
            }
            let chapterOffset = (result as NSString).length
            readableChapterNumber += 1
            result.append(chapterText)
            sectionCandidates.append(
                (
                    title: epubChapterTitle(
                        headingTitles: extraction.headingTitles,
                        chapterText: chapterText,
                        chapterNumber: readableChapterNumber
                    ),
                    characterOffset: chapterOffset
                )
            )

            guard result.utf8.count <= maximumResultBytes else {
                throw BookLoaderError.fileTooLarge
            }
        }

        result = normalizeProse(result)
        guard !result.isEmpty else {
            throw BookLoaderError.invalidEPUB("章节中没有可阅读的文字")
        }

        return BookDocument(
            title: displayTitle(for: url, preferred: packageDelegate.title),
            text: result,
            sourceURL: url,
            format: "epub",
            sections: makeSections(from: sectionCandidates, in: result)
        )
    }

    private static func loadPDF(at url: URL) throws -> BookDocument {
        guard let document = PDFDocument(url: url) else {
            throw BookLoaderError.cannotReadFile("PDF 无法打开")
        }
        guard !document.isLocked else { throw BookLoaderError.protectedPDF }

        var text = ""
        var sectionCandidates: [(title: String, characterOffset: Int)] = []
        for pageIndex in 0..<document.pageCount {
            guard let pageText = document.page(at: pageIndex)?.string, !pageText.isEmpty else {
                continue
            }
            let normalizedPageText = normalizeTextDocument(pageText)
            guard !normalizedPageText.isEmpty else { continue }

            if !text.isEmpty {
                text.append("\n\n")
            }
            let pageOffset = (text as NSString).length
            text.append(normalizedPageText)
            sectionCandidates.append(
                (
                    title: "第 \(pageIndex + 1) 页",
                    characterOffset: pageOffset
                )
            )

            guard text.utf8.count <= maximumResultBytes else {
                throw BookLoaderError.fileTooLarge
            }
        }

        text = normalizeTextDocument(text)
        guard !text.isEmpty else {
            throw BookLoaderError.cannotReadFile("未发现文字层；扫描版 PDF 需要先进行 OCR")
        }

        let metadataTitle = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        return BookDocument(
            title: displayTitle(for: url, preferred: metadataTitle),
            text: text,
            sourceURL: url,
            format: "pdf",
            sections: makeSections(from: sectionCandidates, in: text)
        )
    }

    private static func textSections(in text: String, format: String) -> [BookSection] {
        let nsText = text as NSString
        var candidates: [(title: String, characterOffset: Int)] = []
        var cursor = 0
        var previousLineWasBlank = true

        while cursor < nsText.length, candidates.count < maximumSectionCount {
            var lineStart = 0
            var lineEnd = 0
            var contentsEnd = 0
            nsText.getLineStart(
                &lineStart,
                end: &lineEnd,
                contentsEnd: &contentsEnd,
                for: NSRange(location: cursor, length: 0)
            )

            let rawLine = nsText.substring(
                with: NSRange(location: lineStart, length: contentsEnd - lineStart)
            )
            let trimmedLine = rawLine.trimmingCharacters(in: .whitespaces)
            let currentLineIsBlank = trimmedLine.isEmpty
            let nextLineIsBlank = lineEnd >= nsText.length
                || isBlankLine(in: nsText, startingAt: lineEnd)

            let title: String?
            if format == "md" {
                title = markdownHeadingTitle(from: trimmedLine)
            } else if isExplicitBookHeading(trimmedLine)
                || (
                    previousLineWasBlank
                        && nextLineIsBlank
                        && isPlausibleStandaloneTitle(trimmedLine)
                )
            {
                title = trimmedLine
            } else {
                title = nil
            }

            if let title {
                candidates.append((title: title, characterOffset: lineStart))
            }

            previousLineWasBlank = currentLineIsBlank
            cursor = max(lineEnd, cursor + 1)
        }

        return makeSections(from: candidates, in: text)
    }

    private static func markdownHeadingTitle(from line: String) -> String? {
        guard line.first == "#" else { return nil }

        var level = 0
        var index = line.startIndex
        while index < line.endIndex, line[index] == "#", level < 7 {
            level += 1
            index = line.index(after: index)
        }
        guard (1...6).contains(level) else { return nil }
        if index < line.endIndex, !line[index].isWhitespace {
            return nil
        }

        var title = line[index...].trimmingCharacters(in: .whitespaces)
        while title.last == "#" {
            title.removeLast()
            title = title.trimmingCharacters(in: .whitespaces)
        }
        return title.isEmpty ? nil : title
    }

    private static func isExplicitBookHeading(_ line: String) -> Bool {
        guard !line.isEmpty, (line as NSString).length <= 96 else { return false }

        if ["序", "序章", "序言", "前言", "楔子", "引子", "后记", "尾声", "终章"]
            .contains(line)
        {
            return true
        }

        let chinesePattern =
            #"^第\s*[0-9０-９零〇一二三四五六七八九十百千万两]+\s*[章节卷部篇回集节](?:\s*[-—:：.]?\s*[^。！？!?]{0,60})?$"#
        if line.range(
            of: chinesePattern,
            options: [.regularExpression, .caseInsensitive]
        ) != nil {
            return true
        }

        let englishPattern =
            #"^(chapter|part|book|volume)\s+(?:[0-9]+|[ivxlcdm]+|one|two|three|four|five|six|seven|eight|nine|ten)(?:\s*[-—:：.]?\s*.{0,60})?$"#
        return line.range(
            of: englishPattern,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    private static func isPlausibleStandaloneTitle(_ line: String) -> Bool {
        let length = (line as NSString).length
        guard (1...32).contains(length) else { return false }
        guard !line.hasPrefix("#"), !line.hasPrefix("•"), !line.hasPrefix("- ") else {
            return false
        }

        let sentencePunctuation = CharacterSet(charactersIn: "。！？!?；;，,")
        guard line.rangeOfCharacter(from: sentencePunctuation) == nil else {
            return false
        }
        guard line.unicodeScalars.contains(where: {
            CharacterSet.letters.union(.decimalDigits).contains($0)
        }) else {
            return false
        }

        let words = line.split(whereSeparator: \.isWhitespace)
        return words.count <= 10
    }

    private static func isBlankLine(in text: NSString, startingAt location: Int) -> Bool {
        guard location < text.length else { return true }

        var lineStart = 0
        var lineEnd = 0
        var contentsEnd = 0
        text.getLineStart(
            &lineStart,
            end: &lineEnd,
            contentsEnd: &contentsEnd,
            for: NSRange(location: location, length: 0)
        )
        let line = text.substring(
            with: NSRange(location: lineStart, length: contentsEnd - lineStart)
        )
        return line.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func epubChapterTitle(
        headingTitles: [String],
        chapterText: String,
        chapterNumber: Int
    ) -> String {
        for heading in headingTitles {
            let title = normalizedSectionTitle(heading)
            if !title.isEmpty {
                return title
            }
        }

        let nsText = chapterText as NSString
        var cursor = 0
        while cursor < nsText.length {
            var lineStart = 0
            var lineEnd = 0
            var contentsEnd = 0
            nsText.getLineStart(
                &lineStart,
                end: &lineEnd,
                contentsEnd: &contentsEnd,
                for: NSRange(location: cursor, length: 0)
            )
            let line = nsText.substring(
                with: NSRange(location: lineStart, length: contentsEnd - lineStart)
            )
            let title = normalizedSectionTitle(line)
            if !title.isEmpty, (title as NSString).length <= 96 {
                return title
            }
            cursor = max(lineEnd, cursor + 1)
        }

        return "第 \(chapterNumber) 章"
    }

    private static func sections(
        matchingHeadingTitles headingTitles: [String],
        in text: String
    ) -> [BookSection] {
        let nsText = text as NSString
        var searchStart = 0
        var candidates: [(title: String, characterOffset: Int)] = []

        for rawTitle in headingTitles.prefix(maximumSectionCount) {
            let title = normalizedSectionTitle(rawTitle)
            guard !title.isEmpty, searchStart < nsText.length else { continue }

            guard let match = lineRange(
                matching: title,
                in: nsText,
                startingAt: searchStart
            ) else { continue }

            candidates.append((title: title, characterOffset: match.location))
            searchStart = match.location + max(match.length, 1)
        }

        if candidates.isEmpty {
            return []
        }
        return makeSections(from: candidates, in: text)
    }

    private static func lineRange(
        matching title: String,
        in text: NSString,
        startingAt start: Int
    ) -> NSRange? {
        var cursor = min(max(start, 0), text.length)
        while cursor < text.length {
            var lineStart = 0
            var lineEnd = 0
            var contentsEnd = 0
            text.getLineStart(
                &lineStart,
                end: &lineEnd,
                contentsEnd: &contentsEnd,
                for: NSRange(location: cursor, length: 0)
            )

            let lineRange = NSRange(
                location: lineStart,
                length: contentsEnd - lineStart
            )
            let line = text.substring(with: lineRange)
                .trimmingCharacters(in: .whitespaces)
            if line == title {
                let leadingWhitespace = (text.substring(with: lineRange) as NSString)
                    .rangeOfCharacter(from: CharacterSet.whitespaces.inverted)
                    .location
                return NSRange(
                    location: lineStart + (leadingWhitespace == NSNotFound ? 0 : leadingWhitespace),
                    length: (title as NSString).length
                )
            }

            cursor = max(lineEnd, cursor + 1)
        }
        return nil
    }

    private static func makeSections(
        from candidates: [(title: String, characterOffset: Int)],
        in text: String
    ) -> [BookSection] {
        let textLength = (text as NSString).length
        var seenOffsets = Set<Int>()
        var result: [BookSection] = []
        result.reserveCapacity(min(candidates.count, maximumSectionCount))

        for candidate in candidates.prefix(maximumSectionCount) {
            guard
                candidate.characterOffset >= 0,
                candidate.characterOffset < textLength,
                seenOffsets.insert(candidate.characterOffset).inserted
            else { continue }

            let title = normalizedSectionTitle(candidate.title)
            guard !title.isEmpty else { continue }
            result.append(
                BookSection(
                    id: "section-\(result.count)-\(candidate.characterOffset)",
                    title: title,
                    characterOffset: candidate.characterOffset
                )
            )
        }

        if result.isEmpty {
            return [
                BookSection(
                    id: "section-0-0",
                    title: "开始阅读",
                    characterOffset: 0
                ),
            ]
        }
        return result
    }

    private static func normalizedSectionTitle(_ rawTitle: String) -> String {
        let title = collapseWhitespace(
            rawTitle
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
        )
        return String(title.prefix(80))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func validateSourceSize(at url: URL) throws {
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values.isRegularFile == false {
                throw BookLoaderError.cannotReadFile("请选择普通文件")
            }
            if let size = values.fileSize, size > maximumSourceBytes {
                throw BookLoaderError.fileTooLarge
            }
        } catch let error as BookLoaderError {
            throw error
        } catch {
            throw BookLoaderError.cannotReadFile(error.localizedDescription)
        }
    }

    private static func readFile(at url: URL) throws -> Data {
        do {
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            guard data.count <= maximumSourceBytes else {
                throw BookLoaderError.fileTooLarge
            }
            return data
        } catch let error as BookLoaderError {
            throw error
        } catch {
            throw BookLoaderError.cannotReadFile(error.localizedDescription)
        }
    }

    private static func archiveData(
        at requestedPath: String,
        in archive: Archive,
        maximumBytes: Int
    ) throws -> Data {
        let path = requestedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard
            let entry = archive[path] ?? archive.first(where: {
                $0.path.caseInsensitiveCompare(path) == .orderedSame
            })
        else {
            throw BookLoaderError.invalidEPUB("缺少 \(path)")
        }

        guard UInt64(entry.uncompressedSize) <= UInt64(maximumBytes) else {
            throw BookLoaderError.fileTooLarge
        }

        var result = Data()
        result.reserveCapacity(Int(entry.uncompressedSize))

        do {
            _ = try archive.extract(entry) { chunk in
                guard result.count <= maximumBytes - chunk.count else {
                    throw BookLoaderError.fileTooLarge
                }
                result.append(chunk)
            }
        } catch let error as BookLoaderError {
            throw error
        } catch {
            throw BookLoaderError.invalidEPUB("无法解压 \(path)：\(error.localizedDescription)")
        }

        return result
    }

    private static func parseXML(
        _ data: Data,
        delegate: XMLParserDelegate,
        failureMessage: String
    ) throws {
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false

        guard parser.parse() else {
            let detail = parser.parserError?.localizedDescription ?? failureMessage
            throw BookLoaderError.invalidEPUB(detail)
        }
    }

    private static func decodeText(_ data: Data) throws -> String {
        guard !data.isEmpty else { return "" }

        let decoded: String?
        if data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            decoded = String(data: data, encoding: .utf32BigEndian)
        } else if data.starts(with: [0xFF, 0xFE, 0x00, 0x00]) {
            decoded = String(data: data, encoding: .utf32LittleEndian)
        } else if data.starts(with: [0xFE, 0xFF]) {
            decoded = String(data: data, encoding: .utf16BigEndian)
        } else if data.starts(with: [0xFF, 0xFE]) {
            decoded = String(data: data, encoding: .utf16LittleEndian)
        } else if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            decoded = String(data: data.dropFirst(3), encoding: .utf8)
        } else if let utf8 = String(data: data, encoding: .utf8) {
            decoded = utf8
        } else if let likelyUTF16 = decodeLikelyUTF16(data) {
            decoded = likelyUTF16
        } else {
            decoded = String(data: data, encoding: gb18030Encoding)
        }

        guard var text = decoded else { throw BookLoaderError.cannotDecodeText }
        if text.unicodeScalars.first?.value == 0xFEFF {
            text.removeFirst()
        }
        return text
    }

    private static func decodeLikelyUTF16(_ data: Data) -> String? {
        guard data.count >= 4, data.count.isMultiple(of: 2) else { return nil }

        let sampleCount = min(data.count, 1_024)
        var zerosAtEvenOffsets = 0
        var zerosAtOddOffsets = 0
        for offset in 0..<sampleCount where data[offset] == 0 {
            if offset.isMultiple(of: 2) {
                zerosAtEvenOffsets += 1
            } else {
                zerosAtOddOffsets += 1
            }
        }

        let threshold = max(2, sampleCount / 8)
        if zerosAtOddOffsets >= threshold, zerosAtOddOffsets > zerosAtEvenOffsets * 2 {
            return String(data: data, encoding: .utf16LittleEndian)
        }
        if zerosAtEvenOffsets >= threshold, zerosAtEvenOffsets > zerosAtOddOffsets * 2 {
            return String(data: data, encoding: .utf16BigEndian)
        }
        return nil
    }

    private static func displayTitle(for url: URL, preferred: String? = nil) -> String {
        if let preferred {
            let cleaned = normalizeProse(preferred)
            if !cleaned.isEmpty {
                return cleaned.replacingOccurrences(of: "\n", with: " ")
            }
        }

        let fileTitle = url.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return fileTitle.isEmpty ? "未命名书籍" : fileTitle
    }

    private static func normalizedArchivePath(
        resolving reference: String,
        relativeTo baseFilePath: String?
    ) -> String? {
        var rawReference = reference
        if let fragmentStart = rawReference.firstIndex(of: "#") {
            rawReference = String(rawReference[..<fragmentStart])
        }
        if let queryStart = rawReference.firstIndex(of: "?") {
            rawReference = String(rawReference[..<queryStart])
        }
        rawReference = (rawReference.removingPercentEncoding ?? rawReference)
            .replacingOccurrences(of: "\\", with: "/")

        guard !rawReference.isEmpty, !rawReference.contains("\0") else { return nil }
        if let scheme = URLComponents(string: rawReference)?.scheme, !scheme.isEmpty {
            return nil
        }

        var components: [String] = []
        if !rawReference.hasPrefix("/"), let baseFilePath {
            var baseComponents = baseFilePath.split(separator: "/").map(String.init)
            if !baseComponents.isEmpty {
                baseComponents.removeLast()
            }
            components = baseComponents
        }

        for component in rawReference.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".":
                continue
            case "..":
                guard !components.isEmpty else { return nil }
                components.removeLast()
            default:
                components.append(String(component))
            }
        }

        guard !components.isEmpty else { return nil }
        return components.joined(separator: "/")
    }

    fileprivate static func normalizeProse(_ rawText: String) -> String {
        let canonical = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")

        var lines: [String] = []
        var previousLineWasEmpty = true

        for rawLine in canonical.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = collapseWhitespace(String(rawLine))
            if line.isEmpty {
                if !previousLineWasEmpty {
                    lines.append("")
                }
                previousLineWasEmpty = true
            } else {
                lines.append(line)
                previousLineWasEmpty = false
            }
        }

        while lines.last?.isEmpty == true {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    private static func normalizeTextDocument(_ rawText: String) -> String {
        let canonical = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")

        var lines: [String] = []
        var consecutiveBlankLines = 0
        for rawLine in canonical.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = trimmingTrailingWhitespace(String(rawLine))
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                consecutiveBlankLines += 1
                if consecutiveBlankLines <= 1, !lines.isEmpty {
                    lines.append("")
                }
            } else {
                consecutiveBlankLines = 0
                lines.append(line)
            }
        }
        while lines.last?.isEmpty == true {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    private static func collapseWhitespace(_ line: String) -> String {
        var result = ""
        var needsSpace = false

        for scalar in line.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                needsSpace = !result.isEmpty
            } else {
                if needsSpace {
                    result.append(" ")
                    needsSpace = false
                }
                result.unicodeScalars.append(scalar)
            }
        }

        return result
    }

    private static func trimmingTrailingWhitespace(_ line: String) -> String {
        guard let finalIndex = line.indices.reversed().first(where: { !line[$0].isWhitespace }) else {
            return ""
        }
        return String(line[...finalIndex])
    }
}

private struct EPUBManifestItem {
    let id: String
    let href: String
    let mediaType: String

    var isHTML: Bool {
        let normalizedType = mediaType.lowercased()
        if normalizedType == "application/xhtml+xml" || normalizedType == "text/html" {
            return true
        }
        let pathExtension = (href as NSString).pathExtension.lowercased()
        return ["html", "htm", "xhtml"].contains(pathExtension)
    }
}

private final class EPUBContainerParserDelegate: NSObject, XMLParserDelegate {
    private(set) var rootFilePath: String?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = (qName ?? elementName).split(separator: ":").last?.lowercased() ?? ""
        guard name == "rootfile", rootFilePath == nil else { return }
        rootFilePath = attributeDict["full-path"]
    }
}

private final class EPUBPackageParserDelegate: NSObject, XMLParserDelegate {
    private(set) var manifestItems: [EPUBManifestItem] = []
    private(set) var spineIDs: [String] = []
    private(set) var title: String?

    private var isInsideManifest = false
    private var isInsideSpine = false
    private var isCapturingTitle = false
    private var titleBuffer = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = (qName ?? elementName).split(separator: ":").last?.lowercased() ?? ""

        switch name {
        case "manifest":
            isInsideManifest = true
        case "spine":
            isInsideSpine = true
        case "item" where isInsideManifest:
            guard
                let id = attributeDict["id"], !id.isEmpty,
                let href = attributeDict["href"], !href.isEmpty
            else { return }
            manifestItems.append(
                EPUBManifestItem(
                    id: id,
                    href: href,
                    mediaType: attributeDict["media-type"] ?? ""
                )
            )
        case "itemref" where isInsideSpine:
            guard attributeDict["linear"]?.lowercased() != "no" else { return }
            if let idref = attributeDict["idref"], !idref.isEmpty {
                spineIDs.append(idref)
            }
        case "title" where title == nil:
            isCapturingTitle = true
            titleBuffer = ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if isCapturingTitle, titleBuffer.count < 4_096 {
            titleBuffer.append(contentsOf: string.prefix(4_096 - titleBuffer.count))
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = (qName ?? elementName).split(separator: ":").last?.lowercased() ?? ""

        switch name {
        case "manifest":
            isInsideManifest = false
        case "spine":
            isInsideSpine = false
        case "title" where isCapturingTitle:
            let cleaned = titleBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                title = cleaned
            }
            isCapturingTitle = false
        default:
            break
        }
    }
}

private enum HTMLTextExtractor {
    private static let ignoredElements: Set<String> = [
        "head", "script", "style", "noscript", "svg", "math", "template",
    ]

    private static let headingElements: Set<String> = [
        "h1", "h2", "h3", "h4", "h5", "h6",
    ]

    private static let blockElements: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "dd", "div", "dl", "dt",
        "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4",
        "h5", "h6", "header", "hgroup", "main", "nav", "ol", "p", "pre", "section",
        "table", "tbody", "tfoot", "thead", "tr", "ul",
    ]

    private static let namedEntities: [String: String] = [
        "amp": "&", "apos": "'", "gt": ">", "lt": "<", "quot": "\"",
        "nbsp": " ", "ensp": " ", "emsp": " ", "thinsp": " ",
        "ndash": "–", "mdash": "—", "hellip": "…", "middot": "·",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "laquo": "«", "raquo": "»", "copy": "©", "reg": "®", "trade": "™",
    ]

    static func extract(from html: String) -> String {
        extractWithHeadings(from: html).text
    }

    static func extractWithHeadings(from html: String) -> (
        text: String,
        headingTitles: [String]
    ) {
        let bytes = Array(html.utf8)
        var result = ""
        result.reserveCapacity(min(bytes.count, 1_048_576))

        var index = 0
        var ignoredElement: String?
        var ignoredDepth = 0
        var activeHeadingName: String?
        var headingBuffer = ""
        var headingTitles: [String] = []

        while index < bytes.count {
            guard bytes[index] == 0x3C else { // "<"
                let textStart = index
                while index < bytes.count, bytes[index] != 0x3C {
                    index += 1
                }
                if ignoredElement == nil {
                    let chunk = String(decoding: bytes[textStart..<index], as: UTF8.self)
                    let decodedChunk = decodeEntities(in: chunk)
                    result.append(decodedChunk)
                    if activeHeadingName != nil, headingBuffer.count < 1_024 {
                        headingBuffer.append(
                            contentsOf: decodedChunk.prefix(1_024 - headingBuffer.count)
                        )
                    }
                }
                continue
            }

            if bytes[index...].starts(with: [0x3C, 0x21, 0x2D, 0x2D]) { // "<!--"
                index = indexAfterComment(in: bytes, startingAt: index + 4)
                continue
            }

            let tagStart = index + 1
            var tagEnd = tagStart
            var quote: UInt8?
            while tagEnd < bytes.count {
                let byte = bytes[tagEnd]
                if let activeQuote = quote {
                    if byte == activeQuote { quote = nil }
                } else if byte == 0x22 || byte == 0x27 { // quote / apostrophe
                    quote = byte
                } else if byte == 0x3E { // ">"
                    break
                }
                tagEnd += 1
            }

            guard tagEnd < bytes.count else {
                if ignoredElement == nil {
                    result.append("<")
                    result.append(String(decoding: bytes[tagStart...], as: UTF8.self))
                }
                break
            }

            let rawTag = String(decoding: bytes[tagStart..<tagEnd], as: UTF8.self)
            let tag = parseTag(rawTag)
            index = tagEnd + 1

            guard let tag else { continue }

            if let activeIgnoredElement = ignoredElement {
                if tag.name == activeIgnoredElement {
                    if tag.isClosing {
                        ignoredDepth -= 1
                        if ignoredDepth <= 0 {
                            ignoredElement = nil
                            ignoredDepth = 0
                        }
                    } else if !tag.isSelfClosing {
                        ignoredDepth += 1
                    }
                }
                continue
            }

            if headingElements.contains(tag.name) {
                if tag.isClosing, activeHeadingName == tag.name {
                    let title = BookLoader.normalizeProse(headingBuffer)
                    if !title.isEmpty, headingTitles.count < 4_096 {
                        headingTitles.append(title)
                    }
                    activeHeadingName = nil
                    headingBuffer = ""
                } else if !tag.isClosing, !tag.isSelfClosing, activeHeadingName == nil {
                    activeHeadingName = tag.name
                    headingBuffer = ""
                }
            }

            if ignoredElements.contains(tag.name), !tag.isClosing, !tag.isSelfClosing {
                ignoredElement = tag.name
                ignoredDepth = 1
                continue
            }

            if tag.name == "br" || tag.name == "hr" {
                result.append("\n")
                if activeHeadingName != nil, !headingBuffer.hasSuffix(" ") {
                    headingBuffer.append(" ")
                }
            } else if tag.name == "li", !tag.isClosing {
                result.append("\n• ")
            } else if tag.name == "td" || tag.name == "th" {
                result.append(tag.isClosing ? "\t" : " ")
            } else if blockElements.contains(tag.name) {
                result.append("\n\n")
            }
        }

        if activeHeadingName != nil {
            let title = BookLoader.normalizeProse(headingBuffer)
            if !title.isEmpty, headingTitles.count < 4_096 {
                headingTitles.append(title)
            }
        }

        return (BookLoader.normalizeProse(result), headingTitles)
    }

    private static func indexAfterComment(in bytes: [UInt8], startingAt start: Int) -> Int {
        var index = start
        while index + 2 < bytes.count {
            if bytes[index] == 0x2D, bytes[index + 1] == 0x2D, bytes[index + 2] == 0x3E {
                return index + 3
            }
            index += 1
        }
        return bytes.count
    }

    private static func parseTag(_ rawTag: String) -> (name: String, isClosing: Bool, isSelfClosing: Bool)? {
        let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("!"), !trimmed.hasPrefix("?") else {
            return nil
        }

        let isClosing = trimmed.hasPrefix("/")
        let body = isClosing ? trimmed.dropFirst() : Substring(trimmed)
        guard let nameEnd = body.firstIndex(where: { $0.isWhitespace || $0 == "/" }) else {
            let name = String(body).lowercased()
            return name.isEmpty ? nil : (name, isClosing, trimmed.hasSuffix("/"))
        }

        let name = String(body[..<nameEnd]).lowercased()
        return name.isEmpty ? nil : (name, isClosing, trimmed.hasSuffix("/"))
    }

    private static func decodeEntities(in text: String) -> String {
        guard text.contains("&") else { return text }

        var result = ""
        var cursor = text.startIndex

        while let ampersand = text[cursor...].firstIndex(of: "&") {
            result.append(contentsOf: text[cursor..<ampersand])

            let entityStart = text.index(after: ampersand)
            let searchEnd = text.index(entityStart, offsetBy: 32, limitedBy: text.endIndex)
                ?? text.endIndex
            guard let semicolon = text[entityStart..<searchEnd].firstIndex(of: ";") else {
                result.append("&")
                cursor = entityStart
                continue
            }

            let entity = String(text[entityStart..<semicolon])
            if let replacement = decodedEntity(entity) {
                result.append(replacement)
            } else {
                result.append(contentsOf: text[ampersand...semicolon])
            }
            cursor = text.index(after: semicolon)
        }

        result.append(contentsOf: text[cursor...])
        return result
    }

    private static func decodedEntity(_ entity: String) -> String? {
        if let named = namedEntities[entity.lowercased()] {
            return named
        }

        let scalarValue: UInt32?
        if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
            scalarValue = UInt32(entity.dropFirst(2), radix: 16)
        } else if entity.hasPrefix("#") {
            scalarValue = UInt32(entity.dropFirst(), radix: 10)
        } else {
            scalarValue = nil
        }

        guard
            let scalarValue,
            scalarValue != 0,
            let scalar = Unicode.Scalar(scalarValue)
        else { return nil }
        return String(scalar)
    }
}
