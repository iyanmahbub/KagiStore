// Copyright (c) KagiStore. All rights reserved.

import Foundation

enum JSON5FeedDecoder {
    static func object(from data: Data) -> Any? {
        if let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            return value
        }
        guard let text = String(data: data, encoding: .utf8),
              let normalized = normalize(text),
              let normalizedData = normalized.data(using: .utf8) else {
            return nil
        }
        return try? JSONSerialization.jsonObject(with: normalizedData, options: [.fragmentsAllowed])
    }

    private static func normalize(_ text: String) -> String? {
        let bytes = Array(text.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0

        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x2f, index + 1 < bytes.count, bytes[index + 1] == 0x2f {
                index += 2
                while index < bytes.count, bytes[index] != 0x0a, bytes[index] != 0x0d { index += 1 }
                output.append(0x20)
                continue
            }
            if byte == 0x2f, index + 1 < bytes.count, bytes[index + 1] == 0x2a {
                index += 2
                var closed = false
                while index + 1 < bytes.count {
                    if bytes[index] == 0x2a, bytes[index + 1] == 0x2f {
                        index += 2
                        closed = true
                        break
                    }
                    if bytes[index] == 0x0a || bytes[index] == 0x0d { output.append(bytes[index]) }
                    index += 1
                }
                guard closed else { return nil }
                output.append(0x20)
                continue
            }
            if byte == 0x22 {
                guard let end = quotedStringEnd(in: bytes, from: index, quote: 0x22) else { return nil }
                output.append(contentsOf: bytes[index...end])
                index = end + 1
                continue
            }
            if byte == 0x27 {
                guard let (quoted, end) = singleQuotedString(in: bytes, from: index) else { return nil }
                output.append(contentsOf: quoted)
                index = end + 1
                continue
            }
            if byte == 0x2c {
                var lookahead = index + 1
                while lookahead < bytes.count, isWhitespace(bytes[lookahead]) { lookahead += 1 }
                if lookahead < bytes.count,
                   (bytes[lookahead] == 0x7d || bytes[lookahead] == 0x5d) {
                    index += 1
                    continue
                }
            }
            if isIdentifierStart(byte) {
                var end = index + 1
                while end < bytes.count, isIdentifierContinue(bytes[end]) { end += 1 }
                var lookahead = end
                while lookahead < bytes.count, isWhitespace(bytes[lookahead]) { lookahead += 1 }
                if lookahead < bytes.count, bytes[lookahead] == 0x3a {
                    output.append(0x22)
                    output.append(contentsOf: bytes[index..<end])
                    output.append(0x22)
                    index = end
                    continue
                }
                if let replacement = specialNumber(bytes[index..<end]) {
                    output.append(contentsOf: replacement)
                    index = end
                    continue
                }
            }
            if isNumberStart(byte) {
                var end = index + 1
                while end < bytes.count, !isNumberDelimiter(bytes[end]) { end += 1 }
                let tokenBytes = bytes[index..<end]
                if let replacement = specialNumber(tokenBytes) {
                    output.append(contentsOf: replacement)
                    index = end
                    continue
                }
                let token = String(decoding: tokenBytes, as: UTF8.self)
                if let converted = normalizeNumber(token) {
                    output.append(contentsOf: converted.utf8)
                    index = end
                    continue
                }
            }
            output.append(byte)
            index += 1
        }
        return String(bytes: output, encoding: .utf8)
    }

    private static func quotedStringEnd(in bytes: [UInt8], from start: Int, quote: UInt8) -> Int? {
        var index = start + 1
        while index < bytes.count {
            if bytes[index] == 0x5c {
                index += 2
            } else if bytes[index] == quote {
                return index
            } else {
                index += 1
            }
        }
        return nil
    }

    private static func singleQuotedString(in bytes: [UInt8], from start: Int) -> ([UInt8], Int)? {
        var output: [UInt8] = [0x22]
        var index = start + 1
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x27 {
                output.append(0x22)
                return (output, index)
            }
            if byte == 0x22 {
                output.append(0x5c)
                output.append(byte)
                index += 1
                continue
            }
            if byte == 0x0a || byte == 0x0d { return nil }
            if byte != 0x5c {
                output.append(byte)
                index += 1
                continue
            }
            guard index + 1 < bytes.count else { return nil }
            let escaped = bytes[index + 1]
            if escaped == 0x0a || escaped == 0x0d {
                index += 2
                if escaped == 0x0d, index < bytes.count, bytes[index] == 0x0a { index += 1 }
                continue
            }
            if escaped == 0x27 {
                output.append(0x27)
                index += 2
                continue
            }
            if escaped == 0x22 || escaped == 0x5c || escaped == 0x2f {
                output.append(0x5c)
                output.append(escaped)
                index += 2
                continue
            }
            if let replacement = jsonEscape(for: escaped) {
                output.append(contentsOf: replacement)
                index += 2
                continue
            }
            if escaped == 0x78 || escaped == 0x75 {
                let digitCount = escaped == 0x78 ? 2 : 4
                guard index + 2 + digitCount <= bytes.count,
                      let value = UInt32(String(decoding: bytes[(index + 2)..<(index + 2 + digitCount)], as: UTF8.self), radix: 16),
                      let scalar = UnicodeScalar(value) else { return nil }
                output.append(contentsOf: String(scalar).utf8)
                index += 2 + digitCount
                continue
            }
            return nil
        }
        return nil
    }

    private static func jsonEscape(for byte: UInt8) -> [UInt8]? {
        switch byte {
        case 0x62: [0x5c, 0x62]
        case 0x66: [0x5c, 0x66]
        case 0x6e: [0x5c, 0x6e]
        case 0x72: [0x5c, 0x72]
        case 0x74: [0x5c, 0x74]
        default: nil
        }
    }

    private static func normalizeNumber(_ token: String) -> String? {
        if token.lowercased().hasPrefix("0x") || token.lowercased().hasPrefix("+0x") || token.lowercased().hasPrefix("-0x") {
            let negative = token.hasPrefix("-")
            let digits = token.lowercased().replacingOccurrences(of: "0x", with: "")
                .replacingOccurrences(of: "+", with: "").replacingOccurrences(of: "-", with: "")
            guard let value = UInt64(digits, radix: 16) else { return nil }
            return negative ? "-\(value)" : String(value)
        }
        let normalized = token.hasPrefix("+") ? String(token.dropFirst()) : token
        let validNumber = normalized.hasPrefix(".") ? "0\(normalized)"
            : (normalized.hasPrefix("-.") ? normalized.replacingOccurrences(of: "-.", with: "-0.") : normalized)
        guard let value = Double(validNumber), value.isFinite else { return nil }
        return String(value)
    }

    private static func specialNumber(_ token: ArraySlice<UInt8>) -> [UInt8]? {
        let value = String(decoding: token, as: UTF8.self)
        guard ["NaN", "Infinity", "+Infinity", "-Infinity"].contains(value) else { return nil }
        return Array("null".utf8)
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d
    }

    private static func isIdentifierStart(_ byte: UInt8) -> Bool {
        (0x41...0x5a).contains(byte) || (0x61...0x7a).contains(byte) || byte == 0x5f || byte == 0x24
    }

    private static func isIdentifierContinue(_ byte: UInt8) -> Bool {
        isIdentifierStart(byte) || (0x30...0x39).contains(byte)
    }

    private static func isNumberStart(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || byte == 0x2b || byte == 0x2d || byte == 0x2e
    }

    private static func isNumberDelimiter(_ byte: UInt8) -> Bool {
        isWhitespace(byte) || byte == 0x2c || byte == 0x5d || byte == 0x7d || byte == 0x3a
    }
}
