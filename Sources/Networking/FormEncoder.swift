import Foundation

enum FormEncoder {
    /// Encodes application/x-www-form-urlencoded data without passing secrets
    /// through a URL, command line, environment, or log message.
    static func encode(_ fields: [(String, String)]) -> Data {
        let encoded = fields.map { key, value in
            "\(escape(key))=\(escape(value))"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    private static func escape(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.utf8.count)
        for byte in value.utf8 {
            switch byte {
            case 48...57, 65...90, 97...122, 45, 46, 95, 126: // A-Z a-z 0-9 - . _ ~
                result.append(Character(UnicodeScalar(byte)))
            case 32:
                result.append("+")
            default:
                result.append(String(format: "%%%02X", byte))
            }
        }
        return result
    }
}
