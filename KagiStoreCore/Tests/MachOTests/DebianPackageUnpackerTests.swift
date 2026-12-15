// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import XCTest

final class DebianPackageUnpackerTests: XCTestCase {
    func testExtractsDataTarUsingGzipXZLZMAAndZstandard() throws {
        let fixtures: [(String, String)] = [
            ("gz", "H4sIAAAAAAACA+3RSwqDQBCE4T6KF1B7yCT3GXR8kEVgHuDxHQUJZC2C5P821dSmFp1jaOPkgm/fbpzrYV5SDr5JS5LTaPGyds/iN1XN83tvvXmosVKpXCDH5EKZl//UfXrfHW8XAAAAAAAAAAAAAAAAAMBdrM6fopYAKAAA"),
            ("xz", "/Td6WFoAAATm1rRGAgAhAQwAAACPmEGc4Cf/AHddADqcyosJxdxJssUvVDZ72GJjxq8iPIjZSgx9TSD0LejYGg/wwkx6OE+1IllG2lDZJMyhahVMU8wXgAx5dGsinFht0SoN8qf7vaHHIwy0uVvGGAX4TQH2bWGfsVxHgK8sakx8NFIe4SngqMO1cRreZk36liIBTrkAAADgCVh8sEmERwABkwGAUAAACwEi5LHEZ/sCAAAAAARZWg=="),
            ("lzma", "XQAABAD//////////wA6nMqLCcXcSbLFL1Q2e9hiY8avIjyI2UoMfU0g9C3o2BoP8MJMejhPtSJZRtpQ2STMoWoVTFPMF4AMeXRrIpxYbdEqDfKn+72hxyMMtLlbxhgF+E0B9m1hn7FcR4CvLGpMfDRSHuEp4KjDtXEa3mZN+pYiBOaGaKL/CeSgAA=="),
            ("zst", "KLUv/WQAJwUDADLEDhaQOR0AaIeF5Bs68f9nIB52GG3/gygDahmLupiyuQ4UnYdzL3HuvQgV/82XwkKXjx0BQ5JiFqakGWwuDAAFBfBQMAFkZBToL0IhQAXxhtQAkDyABDwMMAbD2VAwBvLvQsA=")
        ]

        for (codec, encoded) in fixtures {
            let compressed = try XCTUnwrap(Data(base64Encoded: encoded))
            let archive = makeArArchive(memberName: "data.tar.\(codec)/", payload: compressed)
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiDeb-\(codec)-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: destination) }

            let result: DebianPackageUnpacker.UnpackedDeb
            do {
                result = try DebianPackageUnpacker.unpack(debData: archive, to: destination)
            } catch {
                throw KagiError.invalidInput("The \(codec) Debian fixture failed: \(error)")
            }
            let extracted = try Data(contentsOf: result.rootDirectory
                .appendingPathComponent("usr/share/kagi-fixture.txt"))
            XCTAssertEqual(extracted, Data("codec-fixture".utf8), "Failed codec: \(codec)")
        }
    }

    func testRejectsTraversalAndAbsoluteTarPaths() throws {
        for unsafePath in ["../escape.txt", "/absolute.txt"] {
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiTar-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: destination) }
            XCTAssertThrowsError(try DebianPackageUnpacker.extractTar(
                data: tarArchive(path: unsafePath, contents: Data("blocked".utf8)),
                to: destination
            ), "Unsafe path was accepted: \(unsafePath)")
        }
    }

    private func makeArArchive(memberName: String, payload: Data) -> Data {
        var result = Data("!<arch>\n".utf8)
        let fields = [
            memberName.padding(toLength: 16, withPad: " ", startingAt: 0),
            "0".padding(toLength: 12, withPad: " ", startingAt: 0),
            "0".padding(toLength: 6, withPad: " ", startingAt: 0),
            "0".padding(toLength: 6, withPad: " ", startingAt: 0),
            "100644".padding(toLength: 8, withPad: " ", startingAt: 0),
            String(payload.count).padding(toLength: 10, withPad: " ", startingAt: 0),
            "`\n"
        ]
        result.append(contentsOf: fields.joined().utf8)
        result.append(payload)
        if payload.count.isMultiple(of: 2) == false { result.append(0x0A) }
        return result
    }

    private func tarArchive(path: String, contents: Data) -> Data {
        var header = [UInt8](repeating: 0, count: 512)
        write(path, into: &header, range: 0..<100)
        write("0000644\0", into: &header, range: 100..<108)
        write("0000000\0", into: &header, range: 108..<116)
        write("0000000\0", into: &header, range: 116..<124)
        write(String(format: "%011o\0", contents.count), into: &header, range: 124..<136)
        write("00000000000\0", into: &header, range: 136..<148)
        for index in 148..<156 { header[index] = 0x20 }
        header[156] = 0x30
        write("ustar\0", into: &header, range: 257..<263)
        write("00", into: &header, range: 263..<265)
        let checksum = header.reduce(0) { $0 + Int($1) }
        write(String(format: "%06o\0 ", checksum), into: &header, range: 148..<156)

        var archive = Data(header)
        archive.append(contents)
        let padding = (512 - (contents.count % 512)) % 512
        if padding > 0 { archive.append(contentsOf: repeatElement(0, count: padding)) }
        archive.append(Data(repeating: 0, count: 1_024))
        return archive
    }

    private func write(_ value: String, into bytes: inout [UInt8], range: Range<Int>) {
        let encoded = Array(value.utf8.prefix(range.count))
        bytes.replaceSubrange(range.lowerBound..<(range.lowerBound + encoded.count), with: encoded)
    }
}
