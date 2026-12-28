import Foundation

/// 历史消息、流式回复和最终回复共享的块级格式。
enum ReplyBlocks {
    enum Block: Equatable {
        case heading(String, level: Int)
        case paragraph(String)
        case bullet(String, depth: Int)
        case numbered(String, String, depth: Int)
        case quote(String)
        case code(String, language: String)
        case table([[String]])
        case details(String, [Block])
        case requirement(String, id: String)
        case rule
    }

    static func parse(_ text: String, allowDetails: Bool = true) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        var language = ""
        var detailTitle: String?
        var detailLines: [String] = []
        var detailCode = false
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let raw = lines[index]
            index += 1
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if let title = detailTitle {
                if trimmed.hasPrefix("```") { detailCode.toggle() }
                if trimmed == ":::" && !detailCode {
                    blocks.append(.details(title, parse(detailLines.joined(separator: "\n"), allowDetails: false)))
                    detailTitle = nil
                    detailLines = []
                } else { detailLines.append(raw) }
                continue
            }
            if trimmed.hasPrefix("```") {
                if let lines = code { blocks.append(.code(lines.joined(separator: "\n"), language: language)); code = nil }
                else { flush(); code = []; language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
                continue
            }
            if code != nil { code!.append(raw); continue }
            if allowDetails, trimmed.hasPrefix(":::details ") {
                flush()
                detailTitle = String(trimmed.dropFirst(":::details ".count))
                continue
            }
            if index < lines.count, let header = cells(trimmed), let separator = cells(lines[index]),
               header.count == separator.count,
               separator.allSatisfy({ $0.range(of: "^:?-{3,}:?$", options: .regularExpression) != nil }) {
                flush()
                index += 1
                var rows = [header]
                while index < lines.count, let row = cells(lines[index]), row.count == header.count {
                    rows.append(row)
                    index += 1
                }
                blocks.append(.table(rows))
                continue
            }
            let indent = raw.prefix { $0 == " " || $0 == "\t" }.count
            let depth = min(2, indent / 2)
            if trimmed.isEmpty { flush(); continue }
            if trimmed == "---" || trimmed == "***" { flush(); blocks.append(.rule); continue }
            if trimmed.hasPrefix("# ") || trimmed.hasPrefix("##") {
                flush()
                let level = trimmed.prefix { $0 == "#" }.count
                let title = trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                if let ref = requirementReference(title) { blocks.append(ref) }
                else { blocks.append(.heading(title, level: level)) }
                continue
            }
            // 整行加粗的短句当小标题
            if trimmed.hasPrefix("**"), trimmed.hasSuffix("**"), trimmed.count > 4, trimmed.count < 60,
               !trimmed.dropFirst(2).dropLast(2).contains("**") {
                flush(); blocks.append(.heading(String(trimmed.dropFirst(2).dropLast(2)), level: 3)); continue
            }
            if let marker = ["- ", "* ", "• ", "· "].first(where: { trimmed.hasPrefix($0) }) {
                flush(); blocks.append(.bullet(String(trimmed.dropFirst(marker.count)), depth: depth)); continue
            }
            if let match = trimmed.range(of: "^[0-9]{1,2}(?:[.](?![0-9])|[、)）]) ?", options: .regularExpression) {
                flush()
                let marker = trimmed[match].trimmingCharacters(in: .whitespaces)
                let number = marker.filter(\.isNumber)
                blocks.append(.numbered(number + ".", String(trimmed[match.upperBound...]), depth: depth)); continue
            }
            if trimmed.hasPrefix(">") { flush(); blocks.append(.quote(trimmed.dropFirst().trimmingCharacters(in: .whitespaces))); continue }
            paragraph.append(trimmed)
        }
        if let lines = code { blocks.append(.code(lines.joined(separator: "\n"), language: language)) }
        flush()
        // 未闭合的详情（流式输出或截断）直接显示，避免正文丢失。
        if let title = detailTitle {
            blocks.append(.heading(title, level: 3))
            blocks += parse(detailLines.joined(separator: "\n"), allowDetails: false)
        }
        return blocks
    }

    private static func requirementReference(_ text: String) -> Block? {
        guard text.hasPrefix("["), text.hasSuffix(")"),
              let split = text.range(of: "](requirement:", options: .backwards) else { return nil }
        let title = String(text[..<split.lowerBound].dropFirst())
        let id = String(text[split.upperBound...].dropLast())
        guard !title.isEmpty, id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil else { return nil }
        return .requirement(title, id: id)
    }

    private static func cells(_ line: String) -> [String]? {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard text.contains("|") else { return nil }
        var cells: [String] = []
        var cell = ""
        var inCode = false
        for char in text {
            if char == "`" { inCode.toggle() }
            if char == "|" && !inCode && cell.last != "\\" {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else { cell.append(char) }
        }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        if text.hasPrefix("|") { cells.removeFirst() }
        if text.hasSuffix("|"), !cells.isEmpty { cells.removeLast() }
        return cells.count >= 2 ? cells : nil
    }
}
