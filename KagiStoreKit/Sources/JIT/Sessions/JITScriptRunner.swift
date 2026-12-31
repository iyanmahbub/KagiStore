//
//  JITScriptRunner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(JavaScriptCore)
    import JavaScriptCore
#endif

/// Runs per-app JIT launch scripts.
///
/// Emulators and debuggers each need a slightly different launch ritual —
/// set a flag, wait for a port, poke a file. Instead of hardcoding those
/// rituals, KagiStore stores one small script per app and runs it in an
/// isolated JavaScript context right before the launch request, with a
/// documented API the script can call.
public struct JITScript: Codable, Identifiable, Hashable, Sendable {
    public var id: String { bundleIdentifier }
    /// The app the script runs for; `*` matches any app.
    public let bundleIdentifier: String
    public let name: String
    /// JavaScript source; see `JITScriptRunner.apiDocumentation`.
    public let source: String
    public let updatedAt: Date

    public init(
        bundleIdentifier: String, name: String, source: String,
        updatedAt: Date = Date()
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.source = source
        self.updatedAt = updatedAt
    }
}

/// Executes JIT scripts against a restricted host API.
public enum JITScriptRunner {
    public enum ScriptError: Error, LocalizedError, Equatable {
        case unavailable
        case syntaxError(String)
        case runtimeError(String)
        case scriptTooLarge
        case invalidAppContext
        case invalidLaunchRequest
        case outputLimitExceeded

        public var errorDescription: String? {
            switch self {
            case .unavailable:
                return "JavaScriptCore is unavailable on this device."
            case .syntaxError(let detail):
                return "The script contains a syntax error: \\(detail)"
            case .runtimeError(let detail):
                return "The script failed: \\(detail)"
            case .scriptTooLarge:
                return "The script exceeds the 64 KiB source limit."
            case .invalidAppContext:
                return "The app metadata supplied to the script exceeds the safe limits."
            case .invalidLaunchRequest:
                return "The script produced an invalid or duplicate launch request."
            case .outputLimitExceeded:
                return "The script exceeded the diagnostic output limits."
            }
        }
    }

    /// The result a script produces for the caller.
    public struct ScriptResult: Equatable, Sendable {
        public let launchArguments: [String]
        public let logLines: [String]
        public let environment: [String: String]
    }

    public static let maximumSourceBytes = 64 * 1_024
    public static let maximumLogLines = 200
    public static let maximumLogLineCharacters = 2_048
    public static let maximumLaunchArguments = 64
    public static let maximumArgumentCharacters = 1_024
    public static let maximumEnvironmentEntries = 32
    public static let maximumEnvironmentKeyCharacters = 128
    public static let maximumEnvironmentValueCharacters = 1_024
    public static let maximumAppContextEntries = 32
    public static let maximumAppContextValueCharacters = 1_024

    /// API surface scripts see:
    ///
    /// ```js
    /// kagi.log("starting");
    /// kagi.launch(["--fps", "60"], { GL_ES: "3" });
    /// ```
    public static let apiDocumentation = """
        kagi.log(message)            // append a bounded line to the run log
        kagi.launch(args, env)       // request one bounded launch configuration
        """

    /// Runs a bounded script in a fresh JavaScript context. Scripts can only
    /// produce launch metadata; they cannot attach a debugger or start a process.
    public static func run(
        _ script: JITScript,
        appContext: [String: String] = [:]
    ) throws -> ScriptResult {
        guard script.source.utf8.count <= maximumSourceBytes else {
            throw ScriptError.scriptTooLarge
        }
        guard appContext.count <= maximumAppContextEntries,
            appContext.allSatisfy({
                !$0.key.isEmpty && $0.key.count <= maximumEnvironmentKeyCharacters
                    && $0.value.count <= maximumAppContextValueCharacters
            })
        else {
            throw ScriptError.invalidAppContext
        }

        #if canImport(JavaScriptCore)
            guard let context = JSContext() else {
                throw ScriptError.unavailable
            }
            context.name = "kagistore-jit"
            var logLines: [String] = []
            var launchArguments: [String] = []
            var environment: [String: String] = [:]
            var didRequestLaunch = false
            var outputLimitExceeded = false
            var invalidLaunchRequest = false

            let logBlock: @convention(block) (String) -> Void = { message in
                guard logLines.count < maximumLogLines else {
                    outputLimitExceeded = true
                    return
                }
                let line = String(message.prefix(maximumLogLineCharacters))
                if message.count > maximumLogLineCharacters {
                    outputLimitExceeded = true
                }
                logLines.append(line)
            }
            let launchBlock: @convention(block) (JSValue, JSValue) -> Void = { args, env in
                guard !didRequestLaunch else {
                    invalidLaunchRequest = true
                    return
                }
                didRequestLaunch = true
                guard let rawArguments = args.toArray() as? [Any],
                    rawArguments.count <= maximumLaunchArguments,
                    let rawEnvironment = env.toDictionary() as? [String: Any],
                    rawEnvironment.count <= maximumEnvironmentEntries
                else {
                    invalidLaunchRequest = true
                    return
                }

                let arguments = rawArguments.map { String(describing: $0) }
                guard
                    arguments.allSatisfy({
                        !$0.isEmpty && $0.count <= maximumArgumentCharacters
                            && !$0.unicodeScalars.contains(where: {
                                CharacterSet.controlCharacters.contains($0)
                            })
                    })
                else {
                    invalidLaunchRequest = true
                    return
                }

                var validatedEnvironment: [String: String] = [:]
                for (key, value) in rawEnvironment {
                    guard !key.isEmpty,
                        key.count <= maximumEnvironmentKeyCharacters,
                        key.unicodeScalars.allSatisfy({
                            CharacterSet.alphanumerics.contains($0) || $0 == "_"
                        })
                    else {
                        invalidLaunchRequest = true
                        return
                    }
                    let text = String(describing: value)
                    guard text.count <= maximumEnvironmentValueCharacters,
                        !text.unicodeScalars.contains(where: {
                            CharacterSet.controlCharacters.contains($0)
                        })
                    else {
                        invalidLaunchRequest = true
                        return
                    }
                    validatedEnvironment[key] = text
                }
                launchArguments = arguments
                environment = validatedEnvironment
            }

            context.exceptionHandler = { _, exception in
                _ = exception
            }
            context.setObject(
                ["log": logBlock, "launch": launchBlock] as NSDictionary,
                forKeyedSubscript: "kagi" as NSString)
            context.setObject(
                appContext as NSDictionary,
                forKeyedSubscript: "app" as NSString)

            context.evaluateScript(script.source)
            if let exception = context.exception {
                let message = exception.toString() ?? "script error"
                throw ScriptError.runtimeError(String(message.prefix(512)))
            }
            if invalidLaunchRequest {
                throw ScriptError.invalidLaunchRequest
            }
            if outputLimitExceeded {
                throw ScriptError.outputLimitExceeded
            }

            return ScriptResult(
                launchArguments: launchArguments,
                logLines: logLines,
                environment: environment)
        #else
            throw ScriptError.unavailable
        #endif
    }

    /// The script registered for an app, preferring an exact match over
    /// the wildcard fallback.
    public static func script(
        for bundleIdentifier: String,
        in scripts: [JITScript]
    ) -> JITScript? {
        scripts.first { $0.bundleIdentifier == bundleIdentifier }
            ?? scripts.first { $0.bundleIdentifier == "*" }
    }
}
