import Foundation

struct GuestNetworkPayload: Decodable {
    let result: [GuestNetworkInterface]?
}

struct GuestNetworkInterface: Decodable {
    let name: String?
    let ipAddresses: [GuestNetworkAddress]?

    enum CodingKeys: String, CodingKey {
        case name
        case ipAddresses = "ip-addresses"
    }
}

struct GuestNetworkAddress: Decodable {
    let address: String
    let addressType: String?

    enum CodingKeys: String, CodingKey {
        case address = "ip-address"
        case addressType = "ip-address-type"
    }
}
