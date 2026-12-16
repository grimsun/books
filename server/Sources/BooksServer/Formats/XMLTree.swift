import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A small in-memory XML tree, with mixed content kept in order (FictionBook paragraphs need it).
final class XMLTreeNode: @unchecked Sendable {
    enum Content {
        case element(XMLTreeNode)
        case text(String)
    }

    /// Local name, without a namespace prefix.
    let name: String
    let attributes: [String: String]
    private(set) var content: [Content] = []
    private(set) weak var parent: XMLTreeNode?

    init(name: String, attributes: [String: String], parent: XMLTreeNode?) {
        self.name = name
        self.attributes = attributes
        self.parent = parent
    }

    var children: [XMLTreeNode] {
        content.compactMap { if case let .element(element) = $0 { return element } else { return nil } }
    }

    /// All text inside this element, whitespace collapsed.
    var text: String {
        var pieces: [String] = []
        collectText(into: &pieces)
        return pieces.joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func collectText(into pieces: inout [String]) {
        for item in content {
            switch item {
            case let .text(text): pieces.append(text)
            case let .element(element):
                element.collectText(into: &pieces)
                pieces.append(" ")
            }
        }
    }

    func child(_ name: String) -> XMLTreeNode? { children.first { $0.name == name } }

    func children(_ name: String) -> [XMLTreeNode] { children.filter { $0.name == name } }

    /// The first element at a path of local names, like `["description", "title-info", "book-title"]`.
    func find(_ path: [String]) -> XMLTreeNode? {
        var current: XMLTreeNode? = self
        for name in path { current = current?.child(name) }
        return current
    }

    func descendants(_ name: String) -> [XMLTreeNode] {
        var found: [XMLTreeNode] = []
        for child in children {
            if child.name == name { found.append(child) }
            found.append(contentsOf: child.descendants(name))
        }
        return found
    }

    /// An attribute by local name, whatever prefix the document gave it (`l:href`, `xlink:href`, `href`).
    func attribute(_ localName: String) -> String? {
        if let value = attributes[localName] { return value }
        return attributes.first { $0.key.hasSuffix(":" + localName) }?.value
    }

    fileprivate func append(_ item: Content) { content.append(item) }
}

enum XMLTree {
    struct ParseError: Error, CustomStringConvertible {
        let description: String
    }

    static func parse(_ data: Data) throws -> XMLTreeNode {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        guard parser.parse(), let root = builder.root else {
            throw ParseError(description: parser.parserError.map { "\($0)" } ?? "Not an XML document")
        }
        return root
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XMLTreeNode?
        private var stack: [XMLTreeNode] = []
        private var pendingText = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            flushText()
            let element = XMLTreeNode(name: elementName, attributes: attributes, parent: stack.last)
            if let parent = stack.last { parent.append(.element(element)) } else { root = element }
            stack.append(element)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            flushText()
            stack.removeLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            pendingText += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            pendingText += String(decoding: CDATABlock, as: UTF8.self)
        }

        private func flushText() {
            guard !pendingText.isEmpty else { return }
            stack.last?.append(.text(pendingText))
            pendingText = ""
        }
    }
}
