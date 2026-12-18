//
//  WeChatEmoji.swift
//  Moect
//
//  Text messages store WeChat's built-in emoji as literal short codes such as
//  [破涕为笑] or [发呆]. The client draws its own artwork for them; we map the
//  codes to the matching Unicode emoji so they render in bubbles and HTML.
//

import Foundation

enum WeChatEmoji {
    private static let aliases: [String: String] = {
        guard let url = Bundle.main.url(forResource: "wechat-emoji", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: String] else {
            return [:]
        }
        return dict
    }()

    private static let regex: NSRegularExpression? = {
        guard !aliases.isEmpty else { return nil }
        let keys = aliases.keys.sorted { $0.count > $1.count }
        let pattern = keys.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        return try? NSRegularExpression(pattern: pattern, options: [])
    }()

    static func render(_ input: String) -> String {
        guard !input.isEmpty, let regex else { return input }
        let ns = input as NSString
        let matches = regex.matches(in: input, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        var out = ""
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            let token = ns.substring(with: match.range)
            out += aliases[token] ?? token
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            out += ns.substring(from: cursor)
        }
        return out
    }
}
