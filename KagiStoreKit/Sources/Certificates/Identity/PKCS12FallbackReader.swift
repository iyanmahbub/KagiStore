//
//  PKCS12FallbackReader.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// Reads the `.p12` files `SecPKCS12Import` refuses.
///
/// OpenSSL 3 writes PKCS#12 defaults the platform importer rejects with
/// `errSecDecode`: PBES2 bags (PBKDF2 + AES-CBC) under an HMAC-SHA-256
/// MAC. This reader checks the MAC — so a wrong password is reported as
/// such — decrypts the bags, and returns the certificate plus the RSA
/// private key (PKCS#1) that belongs to it.
///
/// Supported: MAC with SHA-1 or SHA-256; PBES2 with PBKDF2
/// (HMAC-SHA-1/SHA-256) and AES-128/192/256-CBC; unencrypted bags. The
/// legacy PKCS#12 PBE ciphers (3DES, RC2) are left to Security.framework,
/// which reads those files itself.
enum PKCS12FallbackReader {
    enum ReaderError: Error, Equatable {
        case malformed(String)
        case wrongPassword
        case unsupported(String)
        case noPrivateKey
        case noCertificate
        case multiplePrivateKeys
        case certificateKeyMismatch
        case ambiguousCertificateKeyMatch
    }

    /// What a successful parse yields: the leaf certificate, any other
    /// certificates the archive carried, and the matching PKCS#1 key.
    struct Parsed: Equatable {
        let leafCertificate: Data
        let otherCertificates: [Data]
        let privateKeyPKCS1: Data
    }

    static func parse(_ data: Data, password: String) throws -> Parsed {
        let bytes = [UInt8](data)

        // PFX ::= SEQ { version, authSafe ContentInfo, macData? }
        var top = Cursor(at: 0, end: bytes.count, bytes: bytes)
        let pfxValue = try top.expect(0x30)
        var pfx = Cursor(at: pfxValue.lowerBound, end: pfxValue.upperBound, bytes: bytes)
        _ = try pfx.expect(0x02)  // version
        let authCI = try pfx.expect(0x30)
        var ci = Cursor(at: authCI.lowerBound, end: authCI.upperBound, bytes: bytes)
        let ciOID = try ci.expect(0x06)
        guard matches(bytes, ciOID, oidData) else {
            throw ReaderError.unsupported("unsupported .p12 layout")
        }
        let ciContent = try ci.expect(0xA0)
        var content = Cursor(at: ciContent.lowerBound, end: ciContent.upperBound, bytes: bytes)
        let inner = try content.next()
        let auth = try octets(inner, bytes: bytes)
        let authBytes = [UInt8](auth)

        let bmpPassword = try bmpString(password)

        // macData: DigestInfo + salt + optional iterations (default 1).
        if !pfx.atEnd {
            let mac = try pfx.expect(0x30)
            var m = Cursor(at: mac.lowerBound, end: mac.upperBound, bytes: bytes)
            let digestInfo = try m.expect(0x30)
            let salt = try m.expect(0x04)
            var iterations: UInt32 = 1
            if !m.atEnd {
                let iter = try m.expect(0x02)
                iterations = smallInt(bytes[iter]) ?? 1
            }
            var di = Cursor(at: digestInfo.lowerBound, end: digestInfo.upperBound, bytes: bytes)
            let alg = try di.expect(0x30)
            let digest = try di.expect(0x04)
            var algCursor = Cursor(at: alg.lowerBound, end: alg.upperBound, bytes: bytes)
            let hashOID = try algCursor.expect(0x06)
            let hash: Hash
            if matches(bytes, hashOID, oidSHA256) {
                hash = .sha256
            } else if matches(bytes, hashOID, oidSHA1) {
                hash = .sha1
            } else {
                throw ReaderError.unsupported("unsupported .p12 MAC")
            }
            guard bytes[digest].count == hash.outputCount else {
                throw ReaderError.malformed("bad .p12 MAC")
            }

            // The MAC key comes from the BMPString password; an empty
            // password is also accepted written as no bytes at all.
            var candidates: [[UInt8]] = [bmpPassword]
            if password.isEmpty { candidates.append([]) }
            var verified = false
            for candidate in candidates {
                let key = pkcs12KDF(
                    hash: hash, id: 3, password: candidate,
                    salt: Array(bytes[salt]),
                    iterations: iterations,
                    outputCount: hash.outputCount)
                if hmac(hash: hash, key: key, message: authBytes)
                    == Array(bytes[digest])
                {
                    verified = true
                    break
                }
            }
            guard verified else { throw ReaderError.wrongPassword }
        }

        // AuthenticatedSafe ::= SEQUENCE OF ContentInfo
        var safeRoot = Cursor(at: 0, end: authBytes.count, bytes: authBytes)
        let safeValue = try safeRoot.expect(0x30)
        var safe = Cursor(
            at: safeValue.lowerBound, end: safeValue.upperBound,
            bytes: authBytes)
        var store = BagStore()
        while !safe.atEnd {
            let item = try safe.expect(0x30)
            var one = Cursor(at: item.lowerBound, end: item.upperBound, bytes: authBytes)
            let oid = try one.expect(0x06)
            let wrapped = try one.expect(0xA0)
            var wrappedCursor = Cursor(
                at: wrapped.lowerBound, end: wrapped.upperBound,
                bytes: authBytes)
            let body = try wrappedCursor.next()

            if matches(authBytes, oid, oidData) {
                let bagBytes = try octets(body, bytes: authBytes)
                try readBags(bagBytes, password: password, into: &store)
            } else if matches(authBytes, oid, oidEncryptedData) {
                var ed = Cursor(at: body.value.lowerBound, end: body.value.upperBound, bytes: authBytes)
                _ = try ed.expect(0x02)  // version
                let einfo = try ed.expect(0x30)
                var eci = Cursor(at: einfo.lowerBound, end: einfo.upperBound, bytes: authBytes)
                _ = try eci.expect(0x06)  // content type (id-data for bags)
                let ealg = try eci.expect(0x30)
                let edata = try eci.next()
                let ciphertext = try octets(edata, bytes: authBytes)
                let plaintext = try pbeDecrypt(
                    algRange: ealg, ciphertext: Array(ciphertext),
                    password: password, bytes: authBytes)
                try readBags(plaintext, password: password, into: &store)
            } else {
                continue  // other content types carry nothing the signer needs
            }
        }

        guard let key = store.key else { throw ReaderError.noPrivateKey }
        guard !store.certificates.isEmpty else { throw ReaderError.noCertificate }

        // localKeyID is a useful hint, not proof that a certificate belongs
        // to this key. Match the public RSA parameters cryptographically and
        // reject archives whose metadata points at a different certificate.
        let pick = try selectLeafCertificate(
            certificates: store.certificates,
            certificateIDs: store.certificateIDs,
            keyID: store.keyID,
            privateKeyPKCS1: key)
        let leaf = store.certificates[pick]
        let others = store.certificates.enumerated()
            .filter { $0.offset != pick }.map(\.element)
        return Parsed(
            leafCertificate: leaf, otherCertificates: others,
            privateKeyPKCS1: key)
    }

    // MARK: - Key and certificate binding

    /// Selects the unique certificate whose RSA SubjectPublicKeyInfo matches
    /// the private key. PKCS#12 localKeyID values only narrow an otherwise
    /// cryptographically verified match; they can never authorize a mismatch.
    static func selectLeafCertificate(
        certificates: [Data],
        certificateIDs: [Data],
        keyID: Data?,
        privateKeyPKCS1: Data
    ) throws -> Int {
        let privatePublic = try rsaPublicComponents(fromPrivateKey: privateKeyPKCS1)
        let matches = try certificates.enumerated().compactMap { pair -> Int? in
            let certificatePublic: (Data, Data)
            do {
                certificatePublic = try rsaPublicComponents(fromCertificate: pair.element)
            } catch ReaderError.unsupported(_) {
                // A chain may include an ECDSA issuer even though the
                // fallback reader only imports RSA private keys.
                return nil
            }
            return certificatePublic.0 == privatePublic.0
                && certificatePublic.1 == privatePublic.1
                ? pair.offset : nil
        }
        guard !matches.isEmpty else { throw ReaderError.certificateKeyMismatch }

        if let keyID, !keyID.isEmpty {
            let hintedIndices = certificateIDs.enumerated().compactMap { index, identifier in
                identifier == keyID ? index : nil
            }
            if !hintedIndices.isEmpty {
                let verifiedHints = hintedIndices.filter(matches.contains)
                guard !verifiedHints.isEmpty else {
                    throw ReaderError.certificateKeyMismatch
                }
                guard verifiedHints.count == 1, let selected = verifiedHints.first else {
                    throw ReaderError.ambiguousCertificateKeyMatch
                }
                return selected
            }
        }

        guard matches.count == 1, let selected = matches.first else {
            throw ReaderError.ambiguousCertificateKeyMatch
        }
        return selected
    }

    /// Returns canonical unsigned RSA modulus and exponent values.
    private static func rsaPublicComponents(fromPrivateKey data: Data) throws -> (Data, Data) {
        var root = DERReader(data: data)
        guard let sequence = try root.next(), sequence.isSequence else {
            throw ReaderError.malformed("invalid RSA private key")
        }
        var reader = root.nested(sequence)
        let fields = try reader.all()
        guard fields.count >= 3, fields[0].isInteger, fields[1].isInteger, fields[2].isInteger else {
            throw ReaderError.malformed("invalid RSA private key")
        }
        return (
            canonicalInteger(fields[1].content(in: data)),
            canonicalInteger(fields[2].content(in: data)))
    }

    /// Extracts RSA modulus and exponent from the certificate SPKI bit string.
    private static func rsaPublicComponents(fromCertificate data: Data) throws -> (Data, Data) {
        var root = DERReader(data: data)
        guard let certificate = try root.next(), certificate.isSequence else {
            throw ReaderError.malformed("invalid certificate")
        }
        var certificateReader = root.nested(certificate)
        guard let tbs = try certificateReader.next(), tbs.isSequence else {
            throw ReaderError.malformed("invalid certificate")
        }
        var tbsReader = certificateReader.nested(tbs)
        var fields = try tbsReader.all()
        if fields.first?.isContextSpecific == true { fields.removeFirst() }
        guard fields.count > 5, fields[5].isSequence else {
            throw ReaderError.malformed("certificate has no public key")
        }
        var spkiReader = tbsReader.nested(fields[5])
        let spki = try spkiReader.all()
        guard spki.count == 2, spki[0].isSequence, spki[1].tag == 0x03 else {
            throw ReaderError.malformed("invalid certificate public key")
        }
        var algorithmReader = spkiReader.nested(spki[0])
        guard let algorithm = try algorithmReader.next(), algorithm.isOID,
            DERReader.oidString(algorithm, in: data) == "1.2.840.113549.1.1.1"
        else {
            throw ReaderError.unsupported("the .p12 certificate key is not RSA")
        }
        let bitString = spki[1].content(in: data)
        guard bitString.first == 0 else {
            throw ReaderError.malformed("invalid certificate public key bit string")
        }
        let publicKeyDER = Data(bitString.dropFirst())
        var keyReader = DERReader(data: publicKeyDER)
        guard let keySequence = try keyReader.next(), keySequence.isSequence else {
            throw ReaderError.malformed("invalid certificate RSA public key")
        }
        var publicReader = keyReader.nested(keySequence)
        let publicFields = try publicReader.all()
        guard publicFields.count == 2,
            publicFields[0].isInteger, publicFields[1].isInteger
        else {
            throw ReaderError.malformed("invalid certificate RSA public key")
        }
        return (
            canonicalInteger(publicFields[0].content(in: publicKeyDER)),
            canonicalInteger(publicFields[1].content(in: publicKeyDER)))
    }

    private static func canonicalInteger(_ integer: Data) -> Data {
        var value = integer
        while value.count > 1 && value.first == 0 { value.removeFirst() }
        return value
    }

    // MARK: - Bags

    private struct BagStore {
        var key: Data?
        var keyID: Data?
        var certificates: [Data] = []
        var certificateIDs: [Data] = []
    }

    private static func readBags(
        _ data: Data, password: String,
        into store: inout BagStore
    ) throws {
        let bytes = [UInt8](data)
        var root = Cursor(at: 0, end: bytes.count, bytes: bytes)
        let seq = try root.expect(0x30)
        var bags = Cursor(at: seq.lowerBound, end: seq.upperBound, bytes: bytes)
        while !bags.atEnd {
            let bagRange = try bags.expect(0x30)
            var bag = Cursor(at: bagRange.lowerBound, end: bagRange.upperBound, bytes: bytes)
            let oid = try bag.expect(0x06)
            let value = try bag.expect(0xA0)
            var valueCursor = Cursor(at: value.lowerBound, end: value.upperBound, bytes: bytes)
            let inner = try valueCursor.next()
            let id = localKeyID(in: bag, bytes: bytes)

            if matches(bytes, oid, oidKeyBag) || matches(bytes, oid, oidShroudedKeyBag) {
                let pkcs8: Data
                if matches(bytes, oid, oidKeyBag) {
                    pkcs8 = try takePKCS8(inner, bytes: bytes)
                } else {
                    var e = Cursor(
                        at: inner.value.lowerBound,
                        end: inner.value.upperBound, bytes: bytes)
                    let alg = try e.expect(0x30)
                    let ct = try e.expect(0x04)
                    let plain = try pbeDecrypt(
                        algRange: alg,
                        ciphertext: Array(bytes[ct]),
                        password: password, bytes: bytes)
                    let plainBytes = Array(plain)
                    var plainReader = Cursor(at: 0, end: plainBytes.count, bytes: plainBytes)
                    let pkcs8Sequence = try plainReader.expect(0x30)
                    pkcs8 = try takePKCS8(Item(tag: 0x30, value: pkcs8Sequence), bytes: plainBytes)
                }
                guard store.key == nil else { throw ReaderError.multiplePrivateKeys }
                store.key = pkcs8
                store.keyID = id
            } else if matches(bytes, oid, oidCertBag), store.certificates.count < 16 {
                var c = Cursor(
                    at: inner.value.lowerBound,
                    end: inner.value.upperBound, bytes: bytes)
                let ctype = try c.expect(0x06)
                guard matches(bytes, ctype, oidX509Certificate) else { continue }
                let cval = try c.expect(0xA0)
                var cv = Cursor(at: cval.lowerBound, end: cval.upperBound, bytes: bytes)
                let cder = try cv.next()
                let cert = try octets(cder, bytes: bytes)
                store.certificates.append(cert)
                store.certificateIDs.append(id ?? Data())
            }
        }
    }

    /// bagAttributes SET → localKeyID value, when present.
    private static func localKeyID(in bag: Cursor, bytes: [UInt8]) -> Data? {
        var cursor = bag
        // Skip bagId and bagValue to reach the optional attributes SET.
        guard (try? cursor.expect(0x06)) != nil,
            (try? cursor.expect(0xA0)) != nil,
            !cursor.atEnd,
            let attrs = try? cursor.expect(0x31)
        else { return nil }
        var set = Cursor(at: attrs.lowerBound, end: attrs.upperBound, bytes: bytes)
        while !set.atEnd {
            guard let attr = try? set.expect(0x30) else { return nil }
            var a = Cursor(at: attr.lowerBound, end: attr.upperBound, bytes: bytes)
            guard let aoid = try? a.expect(0x06), matches(bytes, aoid, oidLocalKeyID),
                let vals = try? a.expect(0x31)
            else { continue }
            var v = Cursor(at: vals.lowerBound, end: vals.upperBound, bytes: bytes)
            guard let first = try? v.next() else { continue }
            return Data(bytes[first.value])
        }
        return nil
    }

    /// PKCS#8 PrivateKeyInfo content → the inner PKCS#1 RSAPrivateKey.
    private static func takePKCS8(_ item: Item, bytes: [UInt8]) throws -> Data {
        var r = Cursor(at: item.value.lowerBound, end: item.value.upperBound, bytes: bytes)
        _ = try r.expect(0x02)  // version
        let alg = try r.expect(0x30)
        let pk = try r.expect(0x04)
        var a = Cursor(at: alg.lowerBound, end: alg.upperBound, bytes: bytes)
        let oid = try a.expect(0x06)
        guard matches(bytes, oid, oidRSA) else {
            throw ReaderError.unsupported("the .p12 key is not an RSA key")
        }
        return Data(bytes[pk])
    }

    // MARK: - PBES2

    private static func pbeDecrypt(
        algRange: Range<Int>, ciphertext: [UInt8],
        password: String, bytes: [UInt8]
    ) throws -> Data {
        var r = Cursor(at: algRange.lowerBound, end: algRange.upperBound, bytes: bytes)
        let oid = try r.expect(0x06)
        guard matches(bytes, oid, oidPBES2) else {
            throw ReaderError.unsupported(
                "this .p12 uses an encryption this app cannot read")
        }
        let params = try r.expect(0x30)
        var p = Cursor(at: params.lowerBound, end: params.upperBound, bytes: bytes)
        let kdfAlg = try p.expect(0x30)
        let encAlg = try p.expect(0x30)

        var kdf = Cursor(at: kdfAlg.lowerBound, end: kdfAlg.upperBound, bytes: bytes)
        let kdfOID = try kdf.expect(0x06)
        guard matches(bytes, kdfOID, oidPBKDF2) else {
            throw ReaderError.unsupported("unsupported key derivation in .p12")
        }
        let kdfParams = try kdf.expect(0x30)
        var kp = Cursor(at: kdfParams.lowerBound, end: kdfParams.upperBound, bytes: bytes)
        let salt = try kp.expect(0x04)
        let iter = try kp.expect(0x02)
        var hash: Hash = .sha1
        var declaredKeyLength: Int?
        while !kp.atEnd {
            let extra = try kp.next()
            if extra.tag == 0x02 {
                declaredKeyLength = smallInt(bytes[extra.value]).map { Int($0) }
            } else if extra.tag == 0x30 {
                var a = Cursor(
                    at: extra.value.lowerBound,
                    end: extra.value.upperBound, bytes: bytes)
                let prf = try a.expect(0x06)
                if matches(bytes, prf, oidHMACSHA256) {
                    hash = .sha256
                } else if matches(bytes, prf, oidHMACSHA1) {
                    hash = .sha1
                } else {
                    throw ReaderError.unsupported("unsupported PBKDF2 PRF in .p12")
                }
            }
        }

        var enc = Cursor(at: encAlg.lowerBound, end: encAlg.upperBound, bytes: bytes)
        let encOID = try enc.expect(0x06)
        let iv = try enc.expect(0x04)
        let cipherKeyLength: Int
        if matches(bytes, encOID, oidAES128CBC) {
            cipherKeyLength = 16
        } else if matches(bytes, encOID, oidAES192CBC) {
            cipherKeyLength = 24
        } else if matches(bytes, encOID, oidAES256CBC) {
            cipherKeyLength = 32
        } else {
            throw ReaderError.unsupported("unsupported cipher in .p12")
        }
        if let declaredKeyLength, declaredKeyLength != cipherKeyLength {
            throw ReaderError.malformed("bad key length in .p12")
        }
        guard bytes[iv].count == 16 else {
            throw ReaderError.malformed("bad cipher parameters")
        }

        // The PBKDF2 password for PBES2 is the UTF-8 password, not the
        // BMPString form the MAC uses.
        let derived = pbkdf2(
            hash: hash, password: Array(password.utf8),
            salt: Array(bytes[salt]),
            iterations: smallInt(bytes[iter]) ?? 1,
            outputCount: cipherKeyLength)
        do {
            return try aesCBCDecrypt(
                key: derived, iv: Array(bytes[iv]),
                ciphertext: ciphertext)
        } catch {
            // The platform reports unparseable padding as a wrong
            // password; keep that contract.
            throw ReaderError.wrongPassword
        }
    }

    // MARK: - Key derivation

    private enum Hash {
        case sha1
        case sha256

        var outputCount: Int { self == .sha1 ? 20 : 32 }
        var blockCount: Int { 64 }

        func hash(_ data: [UInt8]) -> [UInt8] {
            switch self {
            case .sha1: return [UInt8](Insecure.SHA1.hash(data: data))
            case .sha256: return [UInt8](CryptoKit.SHA256.hash(data: data))
            }
        }
    }

    private static func hmac(hash: Hash, key: [UInt8], message: [UInt8]) -> [UInt8] {
        switch hash {
        case .sha1:
            return [UInt8](
                HMAC<Insecure.SHA1>.authenticationCode(
                    for: message, using: SymmetricKey(data: key)))
        case .sha256:
            return [UInt8](
                HMAC<CryptoKit.SHA256>.authenticationCode(
                    for: message, using: SymmetricKey(data: key)))
        }
    }

    /// PBKDF2 (RFC 2898) with the given PRF.
    private static func pbkdf2(
        hash: Hash, password: [UInt8], salt: [UInt8],
        iterations: UInt32, outputCount: Int
    ) -> [UInt8] {
        var derived: [UInt8] = []
        var block: UInt32 = 1
        while derived.count < outputCount {
            var seed = salt
            seed.append(UInt8(truncatingIfNeeded: block >> 24))
            seed.append(UInt8(truncatingIfNeeded: block >> 16))
            seed.append(UInt8(truncatingIfNeeded: block >> 8))
            seed.append(UInt8(truncatingIfNeeded: block))
            var u = hmac(hash: hash, key: password, message: seed)
            var t = u
            if iterations > 1 {
                for _ in 1..<iterations {
                    u = hmac(hash: hash, key: password, message: u)
                    for index in 0..<t.count { t[index] ^= u[index] }
                }
            }
            derived.append(contentsOf: t)
            block += 1
        }
        return Array(derived.prefix(outputCount))
    }

    /// The PKCS#12 key-derivation function (RFC 7292 appendix B.2).
    private static func pkcs12KDF(
        hash: Hash, id: UInt8, password: [UInt8],
        salt: [UInt8], iterations: UInt32,
        outputCount: Int
    ) -> [UInt8] {
        let v = hash.blockCount
        let u = hash.outputCount
        let saltLength = salt.isEmpty ? 0 : ((salt.count + v - 1) / v) * v
        let passwordLength = password.isEmpty ? 0 : ((password.count + v - 1) / v) * v
        var interleave = [UInt8]()
        interleave.reserveCapacity(saltLength + passwordLength)
        if saltLength > 0 {
            for index in 0..<saltLength { interleave.append(salt[index % salt.count]) }
        }
        if passwordLength > 0 {
            for index in 0..<passwordLength {
                interleave.append(password[index % password.count])
            }
        }
        let dBlock = [UInt8](repeating: id, count: v)

        var out: [UInt8] = []
        while out.count < outputCount {
            var a = hash.hash(dBlock + interleave)
            if iterations > 1 {
                for _ in 1..<iterations { a = hash.hash(a) }
            }
            out.append(contentsOf: a)
            if out.count >= outputCount { break }
            // B = A expanded to v bytes; I = I + B (big-endian, carry
            // starting at 1, exactly as the RFC specifies).
            var b: [UInt8] = []
            b.reserveCapacity(v)
            for index in 0..<v { b.append(a[index % a.count]) }
            var carry: UInt32 = 1
            var windowEnd = interleave.count
            while windowEnd > 0 {
                let start = max(windowEnd - v, 0)
                var index = windowEnd - 1
                while index >= start {
                    carry &+=
                        UInt32(interleave[index])
                        &+ UInt32(b[index - start])
                    interleave[index] = UInt8(truncatingIfNeeded: carry)
                    carry >>= 8
                    index -= 1
                }
                windowEnd = start
            }
        }
        return Array(out.prefix(outputCount))
    }

    // MARK: - AES-CBC

    private static let sbox: [UInt8] = [
        0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
        0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
        0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
        0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
        0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
        0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
        0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
        0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
        0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
        0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
        0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
        0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
        0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
        0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
        0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
        0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
    ]

    private static let invSbox: [UInt8] = {
        var inv = [UInt8](repeating: 0, count: 256)
        for index in 0..<256 { inv[Int(sbox[index])] = UInt8(index) }
        return inv
    }()

    private static func xtime(_ x: UInt8) -> UInt8 {
        (x << 1) ^ ((x & 0x80) != 0 ? 0x1b : 0)
    }

    private static func gmul(_ a: UInt8, _ b: UInt8) -> UInt8 {
        var a = a
        var b = b
        var p: UInt8 = 0
        while b != 0 {
            if b & 1 != 0 { p ^= a }
            a = xtime(a)
            b >>= 1
        }
        return p
    }

    /// Expands the key into the round-key schedule.
    private static func expandKey(_ key: [UInt8]) -> (rounds: Int, schedule: [UInt8]) {
        let nk = key.count / 4
        let rounds = nk + 6
        let total = 4 * (rounds + 1)
        var rk = key
        var rcon: UInt8 = 1
        var index = nk
        while index < total {
            var t = Array(rk[(4 * (index - 1))..<(4 * index)])
            if index % nk == 0 {
                let head = t[0]
                t[0] = sbox[Int(t[1])] ^ rcon
                t[1] = sbox[Int(t[2])]
                t[2] = sbox[Int(t[3])]
                t[3] = sbox[Int(head)]
                rcon = xtime(rcon)
            } else if nk > 6 && index % nk == 4 {
                for k in 0..<4 { t[k] = sbox[Int(t[k])] }
            }
            for k in 0..<4 {
                rk.append(rk[4 * (index - nk) + k] ^ t[k])
            }
            index += 1
        }
        return (rounds, rk)
    }

    private static func aesDecryptBlock(
        _ input: [UInt8], rounds: Int,
        schedule: [UInt8]
    ) -> [UInt8] {
        var s = input
        for index in 0..<16 { s[index] ^= schedule[16 * rounds + index] }
        var round = rounds - 1
        while round >= 0 {
            var t = [UInt8](repeating: 0, count: 16)
            for col in 0..<4 {
                for row in 0..<4 {
                    t[((col + row) % 4) * 4 + row] = s[col * 4 + row]
                }
            }
            for index in 0..<16 {
                s[index] = invSbox[Int(t[index])] ^ schedule[16 * round + index]
            }
            if round != 0 {
                for col in 0..<4 {
                    let base = col * 4
                    let a0 = s[base], a1 = s[base + 1], a2 = s[base + 2], a3 = s[base + 3]
                    s[base] = gmul(a0, 14) ^ gmul(a1, 11) ^ gmul(a2, 13) ^ gmul(a3, 9)
                    s[base + 1] = gmul(a0, 9) ^ gmul(a1, 14) ^ gmul(a2, 11) ^ gmul(a3, 13)
                    s[base + 2] = gmul(a0, 13) ^ gmul(a1, 9) ^ gmul(a2, 14) ^ gmul(a3, 11)
                    s[base + 3] = gmul(a0, 11) ^ gmul(a1, 13) ^ gmul(a2, 9) ^ gmul(a3, 14)
                }
            }
            round -= 1
        }
        return s
    }

    /// AES-CBC decryption with PKCS#7 unpadding; a padding failure throws.
    static func aesCBCDecrypt(
        key: [UInt8], iv: [UInt8],
        ciphertext: [UInt8]
    ) throws -> Data {
        guard !ciphertext.isEmpty, ciphertext.count % 16 == 0, iv.count == 16 else {
            throw ReaderError.malformed("bad CBC length")
        }
        let (rounds, schedule) = expandKey(key)
        var previous = iv
        var out = [UInt8]()
        out.reserveCapacity(ciphertext.count)
        var offset = 0
        while offset < ciphertext.count {
            let block = Array(ciphertext[offset..<(offset + 16)])
            var plain = aesDecryptBlock(block, rounds: rounds, schedule: schedule)
            for index in 0..<16 { plain[index] ^= previous[index] }
            previous = block
            out.append(contentsOf: plain)
            offset += 16
        }
        let padding = Int(out[out.count - 1])
        guard padding > 0, padding <= 16, padding <= out.count else {
            throw ReaderError.malformed("bad padding")
        }
        for index in (out.count - padding)..<out.count where out[index] != UInt8(padding) {
            throw ReaderError.malformed("bad padding")
        }
        return Data(out.prefix(out.count - padding))
    }

    // MARK: - DER walking

    private struct Item {
        let tag: UInt8
        let value: Range<Int>
    }

    private struct Cursor {
        let bytes: [UInt8]
        var position: Int
        let end: Int

        init(at start: Int, end: Int, bytes: [UInt8]) {
            self.position = start
            self.end = min(end, bytes.count)
            self.bytes = bytes
        }

        var atEnd: Bool { position >= end }

        mutating func next() throws -> Item {
            guard position < end else {
                throw ReaderError.malformed("truncated .p12")
            }
            let tag = bytes[position]
            position += 1
            guard position < end else {
                throw ReaderError.malformed("truncated .p12")
            }
            let first = bytes[position]
            position += 1
            let length: Int
            if first & 0x80 == 0 {
                length = Int(first)
            } else {
                let count = Int(first & 0x7F)
                guard count > 0, count <= 4, position + count <= end else {
                    throw ReaderError.malformed("bad .p12 length")
                }
                var value = 0
                for _ in 0..<count {
                    value = (value << 8) | Int(bytes[position])
                    position += 1
                }
                length = value
            }
            guard position + length <= end else {
                throw ReaderError.malformed("truncated .p12")
            }
            let value = position..<(position + length)
            position += length
            return Item(tag: tag, value: value)
        }

        mutating func expect(_ tag: UInt8) throws -> Range<Int> {
            let item = try next()
            guard item.tag == tag else {
                throw ReaderError.malformed("unexpected .p12 tag \(item.tag)")
            }
            return item.value
        }
    }

    /// OCTET STRING contents, joining the pieces of a constructed (BER)
    /// one — the authenticated safe and bag values use both forms.
    private static func octets(_ item: Item, bytes: [UInt8]) throws -> Data {
        if item.tag == 0x04 || item.tag == 0x80 {
            return Data(bytes[item.value])
        }
        guard item.tag == 0x24 || item.tag == 0xA0 else {
            throw ReaderError.unsupported("unsupported .p12 layout")
        }
        var cursor = Cursor(
            at: item.value.lowerBound, end: item.value.upperBound,
            bytes: bytes)
        var out = Data()
        while !cursor.atEnd {
            let part = try cursor.next()
            out.append(try octets(part, bytes: bytes))
        }
        return out
    }

    /// The password as a BMPString including its two trailing zero bytes.
    private static func bmpString(_ password: String) throws -> [UInt8] {
        guard password.unicodeScalars.allSatisfy({ $0.value <= 0xFFFF }) else {
            throw ReaderError.malformed(
                "the password has characters a .p12 cannot hold")
        }
        var out: [UInt8] = []
        out.reserveCapacity(password.utf16.count * 2 + 2)
        for unit in password.utf16 {
            out.append(UInt8(truncatingIfNeeded: unit >> 8))
            out.append(UInt8(truncatingIfNeeded: unit))
        }
        out.append(0)
        out.append(0)
        return out
    }

    private static func smallInt<S: Sequence>(_ slice: S) -> UInt32?
    where S.Element == UInt8 {
        var value: UInt32 = 0
        var count = 0
        for byte in slice where count < 4 {
            value = (value << 8) | UInt32(byte)
            count += 1
        }
        return count == 0 ? nil : value
    }

    private static func matches(
        _ bytes: [UInt8], _ range: Range<Int>,
        _ oid: [UInt8]
    ) -> Bool {
        guard range.count == oid.count else { return false }
        for (index, byte) in oid.enumerated()
        where bytes[range.lowerBound + index] != byte {
            return false
        }
        return true
    }

    // MARK: - OIDs

    private static let oidData: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01]
    private static let oidEncryptedData: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x06]
    private static let oidKeyBag: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x01]
    private static let oidShroudedKeyBag: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x02]
    private static let oidCertBag: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x03]
    private static let oidX509Certificate: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x16, 0x01]
    private static let oidLocalKeyID: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x15]
    private static let oidPBES2: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0D]
    private static let oidPBKDF2: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0C]
    private static let oidHMACSHA1: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x02, 0x07]
    private static let oidHMACSHA256: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x02, 0x09]
    private static let oidAES128CBC: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x02]
    private static let oidAES192CBC: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x16]
    private static let oidAES256CBC: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x2A]
    private static let oidSHA1: [UInt8] = [0x2B, 0x0E, 0x03, 0x02, 0x1A]
    private static let oidSHA256: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01]
    private static let oidRSA: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]
}
