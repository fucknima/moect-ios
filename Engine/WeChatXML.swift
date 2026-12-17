//
//  WeChatXML.swift
//  Moect
//
//  WeChat messages embed small XML documents (voicemsg, appmsg, sysmsg ...).
//  Some have bare ampersands that strict parsers reject, so the input is
//  sanitized first and parsed into a tiny node tree.
//

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

final class XMLNode {
    let name: String
    var attributes: [String: String]
    var children: [XMLNode] = []
    var text: String = ""

    init(name: String, attributes: [String: String] = [:]) {
        self.name = name
        self.attributes = attributes
    }

    func child(_ name: String) -> XMLNode? {
        children.first { $0.name == name }
    }

    func find(_ name: String) -> XMLNode? {
        if self.name == name { return self }
        for child in children {
            if let found = child.find(name) { return found }
        }
        return nil
    }

    func findAll(_ name: String) -> [XMLNode] {
        var out: [XMLNode] = []
        if self.name == name { out.append(self) }
        for child in children {
            out.append(contentsOf: child.findAll(name))
        }
        return out
    }

    func attr(_ key: String) -> String? {
        attributes[key]
    }

    func value(_ name: String) -> String? {
        guard let node = find(name) else { return nil }
        let text = node.trimmedText
        return text.isEmpty ? nil : text
    }

    var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// All text inside this node, depth-first, with whitespace collapsed.
    var allText: String {
        var pieces: [String] = []
        func walk(_ node: XMLNode) {
            let own = node.trimmedText
            if !own.isEmpty { pieces.append(own) }
            for child in node.children { walk(child) }
        }
        walk(self)
        return pieces.joined(separator: " ")
    }
}

enum WeChatXML {
    static func parse(_ raw: String) -> XMLNode? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let bracket = text.firstIndex(of: "<"), bracket != text.startIndex {
            text = String(text[bracket...])
        }
        guard text.contains("<") else { return nil }
        let cleaned = sanitizeAmpersands(text)
        guard let data = cleaned.data(using: .utf8) else { return nil }
        let delegate = TreeDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        let ok = parser.parse()
        if !ok && delegate.root == nil {
            return nil
        }
        return delegate.root
    }

    static func sanitizeAmpersands(_ input: String) -> String {
        guard input.contains("&") else { return input }
        let pattern = "&(?!(?:amp|lt|gt|quot|apos|#\\d+|#x[0-9a-fA-F]+);)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "&amp;")
    }

    static func stripTags(_ raw: String) -> String {
        var text = raw
        if let root = parse(raw) {
            text = root.allText
        } else {
            let regex = try? NSRegularExpression(pattern: "<[^>]+>", options: [])
            let range = NSRange(text.startIndex..., in: text)
            regex?.enumerateMatches(in: text, options: [], range: range) { match, _, _ in
                if let match, let swiftRange = Range(match.range, in: text) {
                    text.replaceSubrange(swiftRange, with: "")
                }
            }
        }
        text = text.replacingOccurrences(of: "&nbsp;", with: " ")
        text = text.replacingOccurrences(of: "&lt;", with: "<")
        text = text.replacingOccurrences(of: "&gt;", with: ">")
        text = text.replacingOccurrences(of: "&quot;", with: "\"")
        text = text.replacingOccurrences(of: "&apos;", with: "'")
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private final class TreeDelegate: NSObject, XMLParserDelegate {
    var root: XMLNode?
    private var stack: [XMLNode] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let node = XMLNode(name: elementName, attributes: attributeDict)
        if let parent = stack.last {
            parent.children.append(node)
        } else {
            root = node
        }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let text = String(data: CDATABlock, encoding: .utf8) {
            stack.last?.text += text
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        if !stack.isEmpty {
            stack.removeLast()
        }
    }
}
