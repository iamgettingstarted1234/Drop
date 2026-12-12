// A small markdown to html converter, and csv to an html table.
// Small on purpose: headings, lists, code, links, emphasis, tables. No plugins.

import Foundation

/// A small CommonMark-flavored Markdown to HTML converter: headings, paragraphs,
/// emphasis, code, fenced code blocks, lists, quotes, links, images, rules and
/// GitHub-style tables. Enough for notes and READMEs, no dependencies.
public enum Markdown {
    public static func html(_ markdown: String, title: String) -> String {
        page(body(markdown), title: title)
    }

    /// Wraps an HTML body in a styled standalone page.
    public static func page(_ bodyHTML: String, title: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(title))</title>
        <style>
        body { font: 16px/1.6 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; max-width: 46rem; margin: 3rem auto; padding: 0 1.25rem; color: #1d1d1f; }
        h1, h2, h3 { line-height: 1.25; margin-top: 2em; }
        code { font: 0.9em ui-monospace, Menlo, monospace; background: #f2f2f4; padding: 0.1em 0.3em; border-radius: 4px; }
        pre { background: #f2f2f4; padding: 1em; border-radius: 8px; overflow-x: auto; }
        pre code { background: none; padding: 0; }
        blockquote { margin: 0; padding-left: 1em; border-left: 3px solid #d2d2d7; color: #555; }
        table { border-collapse: collapse; } th, td { border: 1px solid #d2d2d7; padding: 0.4em 0.7em; text-align: left; }
        img { max-width: 100%; }
        @media (prefers-color-scheme: dark) { body { background: #1d1d1f; color: #f5f5f7; } code, pre { background: #2c2c2e; } }
        </style></head><body>
        \(bodyHTML)
        </body></html>
        """
    }

    public static func body(_ markdown: String) -> String {
        var html: [String] = []
        var paragraph: [String] = []
        var listType: String?
        var quote: [String] = []
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0

        func flushParagraph() {
            if !paragraph.isEmpty { html.append("<p>\(inline(paragraph.joined(separator: " ")))</p>"); paragraph = [] }
        }
        func closeList() {
            if let type = listType { html.append("</\(type)>"); listType = nil }
        }
        func flushQuote() {
            if !quote.isEmpty { html.append("<blockquote>\(body(quote.joined(separator: "\n")))</blockquote>"); quote = [] }
        }
        func flushAll() { flushParagraph(); closeList(); flushQuote() }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushAll()
                let fence = String(trimmed.prefix(3))
                let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[i]); i += 1
                }
                let cls = language.isEmpty ? "" : " class=\"language-\(escape(language))\""
                html.append("<pre><code\(cls)>\(escape(code.joined(separator: "\n")))</code></pre>")
                i += 1
                continue
            }
            if trimmed.hasPrefix(">") {
                flushParagraph(); closeList()
                quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
                i += 1
                continue
            } else {
                flushQuote()
            }
            if trimmed.isEmpty { flushParagraph(); closeList(); i += 1; continue }

            if let level = headingLevel(trimmed) {
                flushAll()
                let text = trimmed.dropFirst(level).trimmingCharacters(in: CharacterSet(charactersIn: " #"))
                html.append("<h\(level)>\(inline(text))</h\(level)>")
                i += 1
                continue
            }
            if isRule(trimmed) { flushAll(); html.append("<hr>"); i += 1; continue }

            if trimmed.hasPrefix("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flushAll()
                let header = cells(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(cells(lines[i].trimmingCharacters(in: .whitespaces))); i += 1
                }
                var table = "<table><thead><tr>" + header.map { "<th>\(inline($0))</th>" }.joined() + "</tr></thead><tbody>"
                for row in rows { table += "<tr>" + row.map { "<td>\(inline($0))</td>" }.joined() + "</tr>" }
                html.append(table + "</tbody></table>")
                continue
            }
            if let item = listItem(trimmed) {
                flushParagraph()
                if listType != item.type { closeList(); html.append("<\(item.type)>"); listType = item.type }
                html.append("<li>\(inline(item.text))</li>")
                i += 1
                continue
            }
            closeList()
            paragraph.append(trimmed)
            i += 1
        }
        flushAll()
        return html.joined(separator: "\n")
    }

    /// Markdown with the markup removed, for `.txt` output.
    public static func plainText(_ markdown: String) -> String {
        let stripped = body(markdown)
            .replacingOccurrences(of: "</(p|h[1-6]|li|pre|blockquote|tr)>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return unescape(stripped).replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    static func inline(_ text: String) -> String {
        // Protect code spans from the other rules.
        var codes: [String] = []
        // \u{1} marks code-span placeholders, so it can't come from the input.
        var s = replace(text.replacingOccurrences(of: "\u{1}", with: ""), #"`([^`]+)`"#) { groups in
            codes.append("<code>\(escape(groups[1]))</code>")
            return "\u{1}\(codes.count - 1)\u{1}"
        }
        s = escape(s)
        // Only local images: a remote one would make the converter fetch it,
        // and Drop never touches the network. Remote images keep their alt text.
        s = replace(s, #"!\[([^\]]*)\]\(([^)\s]+)\)"#) { isLocal($0[2]) ? "<img src=\"\($0[2])\" alt=\"\($0[1])\">" : $0[1] }
        s = replace(s, #"\[([^\]]+)\]\(([^)\s]+)\)"#) { isSafeLink($0[2]) ? "<a href=\"\($0[2])\">\($0[1])</a>" : $0[1] }
        s = replace(s, #"(\*\*|__)(.+?)\1"#) { "<strong>\($0[2])</strong>" }
        s = replace(s, #"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])"#) { "<em>\($0[1])</em>" }
        s = replace(s, #"(?<!\w)_(?!\s)(.+?)(?<!\s)_(?!\w)"#) { "<em>\($0[1])</em>" }
        s = replace(s, #"~~(.+?)~~"#) { "<del>\($0[1])</del>" }
        s = replace(s, "\u{1}(\\d+)\u{1}") { groups in
            guard let index = Int(groups[1]), codes.indices.contains(index) else { return "" }
            return codes[index]
        }
        return s
    }

    /// A path with no URL scheme, such as `images/chart.png`.
    static func isLocal(_ target: String) -> Bool {
        let t = normalized(target)
        return t.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) == nil && !t.hasPrefix("//")
    }

    /// The target as a browser or WebKit reads it: control characters and
    /// spaces dropped (browsers ignore them inside a scheme) and backslashes
    /// read as slashes, so `\u{2}javascript:` and `\\host/x` are seen for what they are.
    static func normalized(_ target: String) -> String {
        String(String.UnicodeScalarView(target.unicodeScalars.filter { $0.value > 0x20 && $0.value != 0x7F }))
            .replacingOccurrences(of: "\\", with: "/")
    }

    /// Web, mail and in-document links; never `javascript:` or `file:`.
    static func isSafeLink(_ target: String) -> Bool {
        let lower = normalized(target).lowercased()
        return isLocal(target) || ["http://", "https://", "mailto:"].contains { lower.hasPrefix($0) }
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func replace(_ text: String, _ pattern: String, _ transform: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var result = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let groups = (0..<match.numberOfRanges).map { index -> String in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
            result += transform(groups)
            last = match.range.location + match.range.length
        }
        return result + ns.substring(from: last)
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        return rest.isEmpty || rest.first == " " ? hashes : nil
    }

    private static func isRule(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func listItem(_ line: String) -> (type: String, text: String)? {
        for marker in ["- ", "* ", "+ "] where line.hasPrefix(marker) {
            return ("ul", String(line.dropFirst(2)))
        }
        let digits = line.prefix { $0.isNumber }
        if !digits.isEmpty, line.dropFirst(digits.count).hasPrefix(". ") {
            return ("ol", String(line.dropFirst(digits.count + 2)))
        }
        return nil
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("|") && t.contains("-") && t.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ line: String) -> [String] {
        var t = line
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

/// RFC 4180 CSV reader (quoted fields, escaped quotes, newlines inside quotes).
public enum CSV {
    public static func parse(_ text: String, separator: Character = ",") -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var iterator = text.makeIterator()
        var pending: Character? = nil
        while let c = pending ?? iterator.next() {
            pending = nil
            if inQuotes {
                if c == "\"" {
                    if let next = iterator.next() {
                        if next == "\"" { field.append("\"") } else { inQuotes = false; pending = next }
                    } else { inQuotes = false }
                } else { field.append(c) }
            } else if c == "\"" {
                inQuotes = true
            } else if c == separator {
                row.append(field); field = ""
            } else if c == "\n" || c == "\r\n" {
                row.append(field); rows.append(row); row = []; field = ""
            } else if c != "\r" {
                field.append(c)
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    public static func html(_ text: String, separator: Character, title: String) -> String {
        let rows = parse(text, separator: separator)
        guard let header = rows.first else { return Markdown.page("", title: title) }
        var table = "<table><thead><tr>" + header.map { "<th>\(Markdown.escape($0))</th>" }.joined() + "</tr></thead><tbody>"
        for row in rows.dropFirst() {
            table += "<tr>" + row.map { "<td>\(Markdown.escape($0))</td>" }.joined() + "</tr>"
        }
        return Markdown.page(table + "</tbody></table>", title: title)
    }
}
