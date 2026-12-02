import Foundation

/// The complete set of UPnP actions Plozz may send to a Sonos speaker.
///
/// This is a closed allowlist on purpose: there is no case for playback,
/// transport, grouping, queue or absolute-volume actions, so no code path can
/// start audio or jump the volume to an arbitrary level.
public enum SonosAction: String, Sendable, CaseIterable {
    case getVolume = "GetVolume"
    case getMute = "GetMute"
    case setRelativeVolume = "SetRelativeVolume"
    case setMute = "SetMute"
    case getZoneInfo = "GetZoneInfo"
    case getEQ = "GetEQ"
    case setEQ = "SetEQ"
    case getBass = "GetBass"
    case setBass = "SetBass"
    case getTreble = "GetTreble"
    case setTreble = "SetTreble"
    case getLoudness = "GetLoudness"
    case setLoudness = "SetLoudness"

    var service: SonosService {
        self == .getZoneInfo ? .deviceProperties : .renderingControl
    }
}

enum SonosService: Sendable {
    case renderingControl
    case deviceProperties

    var urn: String {
        switch self {
        case .renderingControl: "urn:schemas-upnp-org:service:RenderingControl:1"
        case .deviceProperties: "urn:schemas-upnp-org:service:DeviceProperties:1"
        }
    }

    var controlPath: String {
        switch self {
        case .renderingControl: "/MediaRenderer/RenderingControl/Control"
        case .deviceProperties: "/DeviceProperties/Control"
        }
    }
}

public enum SonosError: Error, Equatable, Sendable {
    case invalidAddress
    case httpStatus(Int)
    case responseTooLarge
    case unsafeXML
    case malformedResponse
    case missingField(String)
    case valueOutOfRange(String)
    case transport(String)
}

enum SonosSOAP {
    /// Sonos answers in a few hundred bytes; anything far larger is not a
    /// legitimate control response.
    static let maximumResponseBytes = 64 * 1024

    static func envelope(_ action: SonosAction, arguments: [(String, String)]) -> Data {
        let args = arguments.map { "<\($0.0)>\(escape($0.1))</\($0.0)>" }.joined()
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>\
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" \
        s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">\
        <s:Body><u:\(action.rawValue) xmlns:u="\(action.service.urn)">\(args)</u:\(action.rawValue)></s:Body>\
        </s:Envelope>
        """
        return Data(xml.utf8)
    }

    static func soapActionHeader(_ action: SonosAction) -> String {
        "\"\(action.service.urn)#\(action.rawValue)\""
    }

    /// Returns the direct children of `<{action}Response>` as name → text.
    static func parseResponse(_ data: Data, action: SonosAction) throws -> [String: String] {
        guard data.count <= maximumResponseBytes else { throw SonosError.responseTooLarge }
        // Reject DTDs outright: no entity expansion, no external references.
        if data.range(of: Data("<!DOCTYPE".utf8)) != nil
            || data.range(of: Data("<!doctype".utf8)) != nil
            || data.range(of: Data("<!ENTITY".utf8)) != nil {
            throw SonosError.unsafeXML
        }
        let delegate = ResponseCollector(responseElement: action.rawValue + "Response")
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.foundResponse else { throw SonosError.malformedResponse }
        return delegate.fields
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

private final class ResponseCollector: NSObject, XMLParserDelegate {
    let responseElement: String
    private(set) var fields: [String: String] = [:]
    private(set) var foundResponse = false
    private var depthInResponse = 0
    private var currentField: String?
    private var text = ""

    init(responseElement: String) { self.responseElement = responseElement }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        if depthInResponse > 0 {
            depthInResponse += 1
            if depthInResponse == 2 { currentField = elementName; text = "" }
        } else if elementName == responseElement {
            foundResponse = true
            depthInResponse = 1
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentField != nil { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName: String?) {
        guard depthInResponse > 0 else { return }
        if depthInResponse == 2, let field = currentField {
            fields[field] = text
            currentField = nil
        }
        depthInResponse -= 1
    }
}
