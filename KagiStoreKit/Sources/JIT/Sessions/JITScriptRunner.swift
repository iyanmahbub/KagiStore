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
    public enum ScriptError: Error, Equatable {
        case unavailable
        case syntaxError(String)
        case runtimeError(String)
    }

    /// The result a script produces for the caller.
    public struct ScriptResult: Equatable, Sendable {
        /// Arguments the script passed to `kagi.launch`, ready for the
        /// launch step to forward to the device link.
        public let launchArguments: [String]
        /// Log lines the script produced via `kagi.log`.
        public let logLines: [String]
        public let environment: [String: String]
    }

    /// API surface scripts see:
    ///
    /// ```js
    /// kagi.log("starting");
    /// kagi.launch(["--fps", "60"], { GL_ES: "3" });
    /// ```
    public static let apiDocumentation = """
        kagi.log(message)            // append a line to the run log
        kagi.launch(args, env)       // request launch with arguments/env
        """

    /// Runs `script` and returns what it asked for.
    public static func run(
        _ script: JITScript,
        appContext: [String: String] = [:]
    ) throws -> ScriptResult {
        #if canImport(JavaScriptCore)
            guard let context = JSContext() else {
                throw ScriptError.unavailable
            }
            context.name = "kagistore-jit"
            var logLines: [String] = []
            var launchArguments: [String] = []
            var environment: [String: String] = [:]

            let logBlock: @convention(block) (String) -> Void = { message in
                logLines.append(message)
            }
            let launchBlock: @convention(block) (JSValue, JSValue) -> Void = { args, env in
                if let array = args.toArray() as? [Any] {
                    launchArguments = array.map { "\($0)" }
                }
                if let dictionary = env.toDictionary() as? [String: Any] {
                    environment = dictionary.mapValues { "\($0)" }
                }
            }

            context.setObject(
                ["log": logBlock, "launch": launchBlock] as NSDictionary,
                forKeyedSubscript: "kagi" as NSString)
            // App metadata is read-only input for scripts that branch on it.
            context.setObject(
                appContext as NSDictionary,
                forKeyedSubscript: "app" as NSString)

            context.evaluateScript(script.source)
            if let exception = context.exception {
                let message = exception.toString() ?? "script error"
                throw ScriptError.runtimeError(message)
            }

            return ScriptResult(
                launchArguments: launchArguments,
                logLines: logLines, environment: environment)
        #else
            _ = appContext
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
