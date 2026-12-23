//
//  main.swift
//  DurableExtractionCrashHarness
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

private enum HarnessError: Error {
    case usage
    case invalidRecoveryState
    case unexpectedOutput
}

@main
private struct DurableExtractionCrashHarness {
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count == 4 else { throw HarnessError.usage }
        let mode = arguments[0]
        let root = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let store = try DurableArchiveExtractionStore(rootDirectory: root)

        switch mode {
        case "start":
            let source = URL(fileURLWithPath: arguments[2])
            let marker = URL(fileURLWithPath: arguments[3])
            let session = try store.prepare(from: source)
            let idFile = marker.appendingPathExtension("session-id")
            try Data(session.id.uuidString.utf8).write(to: idFile, options: .atomic)
            let control = ArchiveExtractionControl()
            _ = try store.run(session.id, control: control, onProgress: { update in
                guard update.completedMembers == 1,
                    !FileManager.default.fileExists(atPath: marker.path)
                else { return }
                try? Data("one durable member checkpointed".utf8)
                    .write(to: marker, options: .atomic)
                // The parent integration script kills this process while the
                // worker is blocked here. The durable state remains .extracting.
                DispatchSemaphore(value: 0).wait()
            })
            throw HarnessError.unexpectedOutput

        case "recover":
            let sessionID = UUID(uuidString: arguments[2])
            let expectedRoot = URL(fileURLWithPath: arguments[3], isDirectory: true)
            guard let sessionID,
                let session = try store.sessions().first(where: { $0.id == sessionID }),
                session.state == .interrupted,
                session.completedMembers == 1
            else { throw HarnessError.invalidRecoveryState }

            let result = try store.run(sessionID)
            guard result.session.state == .completed,
                result.session.completedMembers == 2
            else { throw HarnessError.invalidRecoveryState }

            let output = result.outputDirectory
            let expectedFiles: Set<String> = [
                "Payload/Demo.app/a",
                "Payload/Demo.app/b",
            ]
            let foundFiles = try regularFilePaths(under: output)
            guard foundFiles == expectedFiles,
                try Data(contentsOf: output.appendingPathComponent("Payload/Demo.app/a"))
                    == Data("member-a".utf8),
                try Data(contentsOf: output.appendingPathComponent("Payload/Demo.app/b"))
                    == Data("member-b".utf8),
                !foundFiles.contains(where: { $0.hasSuffix(".partial") })
            else { throw HarnessError.unexpectedOutput }

            // The caller provides a separate expected-root directory; copy
            // validated bytes there so the shell harness can inspect them.
            try FileManager.default.createDirectory(
                at: expectedRoot, withIntermediateDirectories: true)
            for path in expectedFiles {
                let destination = expectedRoot.appendingPathComponent(path)
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try FileManager.default.copyItem(
                    at: output.appendingPathComponent(path), to: destination)
            }
            print("REAL_PROCESS_RECOVERY_OK session=\(sessionID.uuidString) files=2")

        default:
            throw HarnessError.usage
        }
    }

    private static func regularFilePaths(under root: URL) throws -> Set<String> {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [])
        else { throw HarnessError.unexpectedOutput }
        var result: Set<String> = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw HarnessError.unexpectedOutput }
            guard values.isRegularFile == true else { continue }
            let path = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
            result.insert(path)
        }
        return result
    }
}
