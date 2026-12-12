// Documents: txt, rtf, html, docx, odt, and markdown in. Mostly macOS's own
// textutil. PDFs are laid out with Core Text, on Letter or A4 depending on region.

import AppKit
import CoreText
import Foundation

/// Documents through macOS's own `textutil` (Word, RTF, ODT, HTML, text) plus
/// built-in Markdown and CSV readers and a Core Text PDF typesetter.
enum DocumentEngine {
    static let textutil = URL(fileURLWithPath: "/usr/bin/textutil")

    static func convert(_ input: URL, to format: DocumentFormat, ctx: JobContext) async throws -> String? {
        let ext = input.pathExtension.lowercased()
        let output = ctx.output(for: input, suffix: nil, ext: format.fileExtension)
        var source = input

        // Markdown and CSV become styled HTML first; everything downstream reads HTML.
        if ["md", "markdown", "csv", "tsv"].contains(ext) {
            let text = try readText(input)
            let title = JobContext.baseName(of: input)
            let html = ["csv", "tsv"].contains(ext)
                ? CSV.html(text, separator: ext == "tsv" ? "\t" : ",", title: title)
                : Markdown.html(text, title: title)
            if format == .html {
                try html.write(to: output, atomically: false, encoding: .utf8)
                return nil
            }
            if format == .txt, ["md", "markdown"].contains(ext) {
                try Markdown.plainText(text).write(to: output, atomically: false, encoding: .utf8)
                return nil
            }
            source = ctx.temporaryURL(ext: "html")
            try html.write(to: source, atomically: false, encoding: .utf8)
        }

        // HTML with no charset is read as Latin-1 by textutil. If the bytes are
        // valid UTF-8, say so explicitly in a copy.
        if ["html", "htm"].contains(source.pathExtension.lowercased()),
           let data = try? Data(contentsOf: source), let text = String(data: data, encoding: .utf8),
           !text.lowercased().contains("charset") {
            let copy = ctx.temporaryURL(ext: "html")
            try ("<meta charset=\"utf-8\">\n" + text).write(to: copy, atomically: false, encoding: .utf8)
            source = copy
        }

        if format == .pdf {
            let rtf = try await textutilData(source, to: "rtf")
            let attributed = try NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
            let pages = try typeset(attributed, to: output)
            return "\(pages) page\(pages == 1 ? "" : "s")"
        }

        var args = ["-convert", format.rawValue, "-output", output.path]
        if format == .txt || format == .html { args += ["-encoding", "UTF-8"] }
        if source.pathExtension.lowercased() == "txt" { args += ["-inputencoding", "UTF-8"] }
        let result = try await ProcessRunner.run(textutil, args + [source.path])
        guard result.status == 0, FileManager.default.fileExists(atPath: output.path) else {
            throw ConversionError.failed("Could not convert \(input.lastPathComponent): \(result.stderrString.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return nil
    }

    private static func textutilData(_ source: URL, to format: String) async throws -> Data {
        var args = ["-convert", format, "-stdout"]
        if source.pathExtension.lowercased() == "txt" { args += ["-inputencoding", "UTF-8"] }
        let result = try await ProcessRunner.run(textutil, args + [source.path])
        guard result.status == 0, !result.stdout.isEmpty else {
            throw ConversionError.failed("Could not read \(source.lastPathComponent)")
        }
        return result.stdout
    }

    static func readText(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .windowsCP1252) { return text }
        throw ConversionError.cannotRead(url)
    }

    /// Lays text out on Letter (US) or A4 pages with Core Text. Returns the page count.
    @discardableResult
    static func typeset(_ text: NSAttributedString, to url: URL) throws -> Int {
        let usesLetter = ["US", "CA", "MX", "PH"].contains(Locale.current.region?.identifier ?? "")
        let pageSize = usesLetter ? CGSize(width: 612, height: 792) : CGSize(width: 595, height: 842)
        let margin: CGFloat = 60

        // Core Text reads CGColor under its own key; copy AppKit colors over.
        let prepared = NSMutableAttributedString(attributedString: text)
        prepared.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: prepared.length)) { value, range, _ in
            if let color = value as? NSColor {
                prepared.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String), value: color.cgColor, range: range)
            }
        }

        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw ConversionError.failed("Could not create PDF")
        }
        let framesetter = CTFramesetterCreateWithAttributedString(prepared)
        let path = CGPath(rect: mediaBox.insetBy(dx: margin, dy: margin), transform: nil)
        var location = 0
        var pages = 0
        repeat {
            context.beginPDFPage(nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: location, length: 0), path, nil)
            CTFrameDraw(frame, context)
            context.endPDFPage()
            pages += 1
            let visible = CTFrameGetVisibleStringRange(frame)
            if visible.length == 0 { break }
            location += visible.length
        } while location < prepared.length
        context.closePDF()
        return pages
    }
}
