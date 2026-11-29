import Foundation

/// One block's inline Markdown (emphasis, strong emphasis, inline code, strikethrough and
/// links), parsed into its displayed text and the styled runs over it. macOS styles inline
/// Markdown with Foundation's `AttributedString(markdown:)`, which Linux's Foundation lacks;
/// this parser gives the same displayed text, so ranges in it (comments, selections) agree.
package struct MarkdownInline: Equatable {
    package struct Style: OptionSet, Hashable, Sendable {
        package let rawValue: Int
        package init(rawValue: Int) { self.rawValue = rawValue }
        package static let emphasized = Style(rawValue: 1)
        package static let strong = Style(rawValue: 2)
        package static let code = Style(rawValue: 4)
        package static let strikethrough = Style(rawValue: 8)
    }

    package struct Run: Equatable {
        /// UTF-16 range in `text`.
        package let range: NSRange
        package let style: Style
        package let link: URL?
    }

    package let text: String
    package let runs: [Run]

    package init(_ markdown: String) {
        var parser = Parser(Array(markdown))
        parser.parse(until: nil, style: [], link: nil)
        text = parser.output
        runs = parser.runs
    }

    private struct Parser {
        let characters: [Character]
        var index = 0
        var output = ""
        var utf16Length = 0
        var runs: [Run] = []

        init(_ characters: [Character]) { self.characters = characters }

        mutating func emit(_ text: String, style: Style, link: URL?) {
            guard !text.isEmpty else { return }
            let length = text.utf16.count
            if !style.isEmpty || link != nil {
                runs.append(Run(range: NSRange(location: utf16Length, length: length), style: style, link: link))
            }
            output += text
            utf16Length += length
        }

        func peek(_ offset: Int = 0) -> Character? {
            index + offset < characters.count ? characters[index + offset] : nil
        }

        func starts(with marker: String, at position: Int) -> Bool {
            let marker = Array(marker)
            guard position + marker.count <= characters.count else { return false }
            return Array(characters[position..<position + marker.count]) == marker
        }

        /// Where `marker` next closes, on this line or a later one, or nil.
        func closing(_ marker: String, from start: Int) -> Int? {
            var position = start
            while position < characters.count {
                if characters[position] == "\\" { position += 2; continue }
                if starts(with: marker, at: position) {
                    // A closing delimiter is not preceded by whitespace.
                    if position > start, !characters[position - 1].isWhitespace { return position }
                }
                position += 1
            }
            return nil
        }

        mutating func parse(until end: Int?, style: Style, link: URL?) {
            var pending = ""
            let limit = end ?? characters.count
            while index < limit {
                let character = characters[index]
                if character == "\\", index + 1 < limit, characters[index + 1].isPunctuation || characters[index + 1].isSymbol {
                    pending.append(characters[index + 1])
                    index += 2
                    continue
                }
                if character == "`" {
                    var ticks = 0
                    while index + ticks < limit, characters[index + ticks] == "`" { ticks += 1 }
                    let fence = String(repeating: "`", count: ticks)
                    if let close = closingCode(fence, from: index + ticks, limit: limit) {
                        emit(pending, style: style, link: link)
                        pending = ""
                        var code = String(characters[(index + ticks)..<close])
                        if code.count > 1, code.hasPrefix(" "), code.hasSuffix(" "), code.contains(where: { $0 != " " }) {
                            code = String(code.dropFirst().dropLast())
                        }
                        emit(code, style: style.union(.code), link: link)
                        index = close + ticks
                        continue
                    }
                    pending += fence
                    index += ticks
                    continue
                }
                if character == "[", link == nil, let (labelEnd, url, after) = linkTarget(from: index, limit: limit) {
                    emit(pending, style: style, link: link)
                    pending = ""
                    index += 1
                    parse(until: labelEnd, style: style, link: url)
                    index = after
                    continue
                }
                if let (marker, added) = delimiter(at: index), let close = closing(marker, from: index + marker.count),
                   close < limit, close > index + marker.count, !(peek(marker.count)?.isWhitespace ?? true),
                   !style.contains(added) || added == .emphasized {
                    emit(pending, style: style, link: link)
                    pending = ""
                    index += marker.count
                    parse(until: close, style: style.union(added), link: link)
                    index = close + marker.count
                    continue
                }
                pending.append(character)
                index += 1
            }
            emit(pending, style: style, link: link)
        }

        func closingCode(_ fence: String, from start: Int, limit: Int) -> Int? {
            var position = start
            while position < limit {
                if starts(with: fence, at: position) {
                    let after = position + fence.count
                    if after >= limit || characters[after] != "`" { return position }
                    var skip = after
                    while skip < limit, characters[skip] == "`" { skip += 1 }
                    position = skip
                    continue
                }
                position += 1
            }
            return nil
        }

        func delimiter(at position: Int) -> (String, Style)? {
            if starts(with: "~~", at: position) { return ("~~", .strikethrough) }
            if starts(with: "**", at: position) { return ("**", .strong) }
            if starts(with: "__", at: position), !isWordCharacter(before: position) { return ("__", .strong) }
            if characters[position] == "*" { return ("*", .emphasized) }
            if characters[position] == "_", !isWordCharacter(before: position) { return ("_", .emphasized) }
            return nil
        }

        func isWordCharacter(before position: Int) -> Bool {
            position > 0 && (characters[position - 1].isLetter || characters[position - 1].isNumber)
        }

        /// `[label](url)`: where the label ends, the URL, and the index after the closing parenthesis.
        func linkTarget(from start: Int, limit: Int) -> (Int, URL, Int)? {
            var depth = 0
            var position = start
            var labelEnd: Int?
            while position < limit {
                let character = characters[position]
                if character == "\\" { position += 2; continue }
                if character == "[" { depth += 1 }
                if character == "]" {
                    depth -= 1
                    if depth == 0 { labelEnd = position; break }
                }
                position += 1
            }
            guard let labelEnd, labelEnd + 1 < limit, characters[labelEnd + 1] == "(" else { return nil }
            var close = labelEnd + 2
            var parentheses = 0
            while close < limit {
                if characters[close] == "(" { parentheses += 1 }
                if characters[close] == ")" {
                    if parentheses == 0 { break }
                    parentheses -= 1
                }
                close += 1
            }
            guard close < limit else { return nil }
            var destination = String(characters[(labelEnd + 2)..<close]).trimmingCharacters(in: .whitespaces)
            if let space = destination.firstIndex(of: " ") { destination = String(destination[..<space]) }
            if destination.hasPrefix("<"), destination.hasSuffix(">") { destination = String(destination.dropFirst().dropLast()) }
            guard let url = URL(string: destination) else { return nil }
            return (labelEnd, url, close + 1)
        }
    }
}
