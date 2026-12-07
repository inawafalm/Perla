import SwiftUI

/// Color is an annotation on the original source. The clipboard always uses the plain string.
enum SessionCode {
    private enum Token: String, CaseIterable {
        case comment, string, key, keyword, number, addition, deletion, hunk

        var color: Color {
            switch self {
            case .comment: Palette.comment
            case .keyword: Palette.keyword
            case .key, .hunk: Palette.key
            case .string, .addition: Palette.string
            case .number: Palette.number
            case .deletion: Palette.deletion
            }
        }
    }

    private enum Palette {
        static let comment = adaptive(UIColor(white: 0.37, alpha: 1), UIColor(white: 0.70, alpha: 1))
        static let keyword = adaptive(UIColor(red: 0.46, green: 0.20, blue: 0.55, alpha: 1),
                                      UIColor(red: 0.86, green: 0.68, blue: 0.94, alpha: 1))
        static let key = adaptive(UIColor(red: 0.12, green: 0.33, blue: 0.63, alpha: 1),
                                  UIColor(red: 0.57, green: 0.76, blue: 1, alpha: 1))
        static let string = adaptive(UIColor(red: 0.10, green: 0.41, blue: 0.22, alpha: 1),
                                     UIColor(red: 0.55, green: 0.85, blue: 0.60, alpha: 1))
        static let number = adaptive(UIColor(red: 0.55, green: 0.29, blue: 0.09, alpha: 1),
                                     UIColor(red: 0.96, green: 0.72, blue: 0.46, alpha: 1))
        static let deletion = adaptive(UIColor(red: 0.68, green: 0.15, blue: 0.17, alpha: 1),
                                       UIColor(red: 1, green: 0.63, blue: 0.63, alpha: 1))

        private static func adaptive(_ light: UIColor, _ dark: UIColor) -> Color {
            Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
        }
    }

    private struct Grammar {
        let expression: NSRegularExpression?
        let tokens: [Token]

        init(_ rules: [(Token, String)], options: NSRegularExpression.Options = []) {
            tokens = rules.map(\.0)
            let alternatives = rules.map { "(?<" + $0.0.rawValue + ">" + $0.1 + ")" }
            expression = try? NSRegularExpression(pattern: alternatives.joined(separator: "|"), options: options)
        }
    }

    private static let number = #"\b(?:0[xX][\da-fA-F_]+|\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#
    private static let quoted = #""(?:\\.|[^"\\\r\n])*"|'(?:\\.|[^'\\\r\n])*'"#
    private static let cComment = #"//[^\n]*|/\*[\s\S]*?(?:\*/|\z)"#

    private static func words(_ value: String) -> String {
        #"\b(?:"# + value.split(separator: " ").joined(separator: "|") + #")\b"#
    }

    private static let commonKeywords = "if else for while do return break continue switch case default try catch throw class enum import static public private const new true false"
    private static let swift = Grammar([(.comment, cComment), (.string, quoted), (.number, number),
        (.keyword, words(commonKeywords + " let var func guard struct extension protocol actor init in as is async await throws self nil some any override mutating deinit fileprivate internal final where associatedtype typealias"))])
    private static let js = Grammar([(.comment, cComment), (.string, quoted + #"|`(?:\\.|[^`\\])*`"#), (.number, number),
        (.keyword, words(commonKeywords + " let var function export from of in await async interface type readonly undefined null this extends implements yield"))])
    private static let cFamily = Grammar([(.comment, cComment), (.string, quoted), (.number, number),
        (.keyword, words(commonKeywords + " void int char double float struct typedef namespace using include auto fn let mut impl mod func package range go defer val fun interface object null nil"))])
    private static let python = Grammar([(.comment, #"#[^\n]*"#), (.string, quoted), (.number, number),
        (.keyword, words("def class return if elif else for while from import as in is and or not try except finally raise with yield async await lambda pass break continue None True False"))])
    private static let shell = Grammar([(.comment, #"(?<!\S)#[^\n]*"#), (.string, quoted), (.number, number),
        (.keyword, words("if then elif else fi case esac for in do done while function export local readonly return"))])
    private static let json = Grammar([(.key, #""(?:\\.|[^"\\\r\n])*"(?=\s*:)"#), (.string, #""(?:\\.|[^"\\\r\n])*""#),
        (.number, number), (.keyword, words("true false null"))])
    private static let sql = Grammar([(.comment, #"--[^\n]*|/\*[\s\S]*?(?:\*/|\z)"#), (.string, quoted), (.number, number),
        (.keyword, words("select insert update delete create alter table into values where join inner left right on and or not from group by order limit as null case when then end distinct having union"))], options: [.caseInsensitive])
    private static let diff = Grammar([(.hunk, #"^@@[^\n]*"#), (.addition, #"^\+[^\n]*"#), (.deletion, #"^-[^\n]*"#)], options: [.anchorsMatchLines])

    static func highlighted(_ source: String, language: String) -> AttributedString {
        guard source.utf8.count <= 64_000 else { return AttributedString(source) }
        let grammar: Grammar
        switch language.lowercased().split(whereSeparator: \.isWhitespace).first {
        case "swift": grammar = swift
        case "javascript", "js", "jsx", "typescript", "ts", "tsx": grammar = js
        case "c", "cpp", "c++", "objc", "java", "kotlin", "kt", "rust", "rs", "go", "csharp", "cs": grammar = cFamily
        case "python", "py": grammar = python
        case "sh", "bash", "shell", "zsh": grammar = shell
        case "json": grammar = json
        case "sql": grammar = sql
        case "diff", "patch": grammar = diff
        default: return AttributedString(source)
        }
        guard let expression = grammar.expression else { return AttributedString(source) }
        let input = source as NSString
        var result = AttributedString()
        var offset = 0
        expression.enumerateMatches(in: source, range: NSRange(location: 0, length: input.length)) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match else { return }
            let range = match.range
            if range.location > offset {
                result += AttributedString(input.substring(with: NSRange(location: offset, length: range.location - offset)))
            }
            var token = AttributedString(input.substring(with: range))
            if let type = grammar.tokens.first(where: { match.range(withName: $0.rawValue).location != NSNotFound }) {
                token.foregroundColor = type.color
            }
            result += token
            offset = NSMaxRange(range)
        }
        if offset < input.length { result += AttributedString(input.substring(from: offset)) }
        return result
    }
}
