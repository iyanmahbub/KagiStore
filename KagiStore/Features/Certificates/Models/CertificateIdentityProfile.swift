// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Local presentation metadata for a certificate; secrets remain in the Keychain vault.
struct CertificateIdentityProfile: Codable, Equatable, Sendable {
    var nickname: String
    var colorTag: String
    var groupName: String
    var notes: String

    static let empty = CertificateIdentityProfile(nickname: "", colorTag: "blue", groupName: "", notes: "")

    init(nickname: String, colorTag: String, groupName: String, notes: String) {
        self.nickname = nickname
        self.colorTag = colorTag
        self.groupName = groupName
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey {
        case nickname
        case colorTag
        case groupName
        case notes
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        nickname = try values.decodeIfPresent(String.self, forKey: .nickname) ?? ""
        colorTag = try values.decodeIfPresent(String.self, forKey: .colorTag) ?? "blue"
        groupName = try values.decodeIfPresent(String.self, forKey: .groupName) ?? ""
        notes = try values.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }
}

enum CertificateIdentityProfiles {
    static func decode(_ value: String) -> [UUID: CertificateIdentityProfile] {
        guard let data = Data(base64Encoded: value),
              let decoded = try? JSONDecoder().decode([String: CertificateIdentityProfile].self, from: data) else {
            return [:]
        }
        return decoded.reduce(into: [:]) { result, entry in
            guard let id = UUID(uuidString: entry.key) else { return }
            result[id] = entry.value
        }
    }

    static func encode(_ profiles: [UUID: CertificateIdentityProfile]) -> String {
        let values = profiles.reduce(into: [String: CertificateIdentityProfile]()) { result, entry in
            result[entry.key.uuidString] = entry.value
        }
        guard let data = try? JSONEncoder().encode(values) else { return "" }
        return data.base64EncodedString()
    }
}
