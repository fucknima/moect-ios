//
//  ContactParser.swift
//  Moect
//
//  Decodes the protobuf blobs stored in WCDB_Contact.sqlite's Friend table:
//    dbContactRemark    field 1 nickname, field 2 alias, field 3 remark
//    dbContactChatRoom  field 6 room XML with Member/DisplayName elements
//    dbContactHeadImage field 2 avatar, field 3 HD avatar
//

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum ContactParser {
    static func parse(usrName: String,
                      remarkBlob: Data?,
                      chatroomBlob: Data?,
                      headBlob: Data?,
                      type: Int? = nil) -> Contact {
        var contact = Contact(usrName: usrName)

        if let remarkBlob, !remarkBlob.isEmpty {
            let blob = ProtobufBlob(remarkBlob)
            contact.nickName = blob.string(1) ?? ""
            contact.alias = blob.string(2) ?? ""
            contact.remark = blob.string(3) ?? ""
        }

        if let chatroomBlob, !chatroomBlob.isEmpty {
            let blob = ProtobufBlob(chatroomBlob)
            if let xml = blob.string(6), !xml.isEmpty {
                contact.members = parseMembersXML(xml)
            }
        }

        if let headBlob, !headBlob.isEmpty {
            let blob = ProtobufBlob(headBlob)
            let small = blob.string(2)
            let hd = blob.string(3)
            contact.avatarURL = validURL(hd) ?? validURL(small)
        }

        return contact
    }

    private static func validURL(_ value: String?) -> String? {
        guard let value, value.hasPrefix("http://") || value.hasPrefix("https://") else { return nil }
        return value
    }

    static func parseMembersXML(_ xml: String) -> [String: String] {
        guard let data = xml.data(using: .utf8), !data.isEmpty else { return [:] }
        let delegate = RoomMemberDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.members
    }

    /// Chat-room members can also arrive as "wxid1;wxid2" (cell data field 1.3).
    static func memberIds(from semicolonList: String) -> [String] {
        semicolonList.split(separator: ";").map { String($0) }.filter { !$0.isEmpty }
    }
}

private final class RoomMemberDelegate: NSObject, XMLParserDelegate {
    var members: [String: String] = [:]
    private var currentName: String?
    private var currentDisplay: String?
    private var inDisplayName = false
    private var buffer = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        if elementName == "Member" {
            currentName = attributeDict["UserName"]
            currentDisplay = nil
        } else if elementName == "DisplayName" {
            inDisplayName = true
            buffer = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inDisplayName {
            buffer += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "DisplayName" {
            inDisplayName = false
            let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            currentDisplay = value
            buffer = ""
        } else if elementName == "Member" {
            if let name = currentName, !name.isEmpty {
                let display = (currentDisplay?.isEmpty == false) ? currentDisplay! : name
                members[name] = display
            }
            currentName = nil
            currentDisplay = nil
        }
    }
}
