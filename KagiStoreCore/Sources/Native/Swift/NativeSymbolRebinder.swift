// Copyright (c) KagiStore. All rights reserved.

import CNativeSigner
import Darwin
import Foundation

/// Rebinds imported Mach-O symbols in the current process and images loaded later by dyld.
///
/// This changes only import-pointer slots. It does not patch executable instructions, bypass
/// platform signing, or make a hook available to another process.
public enum NativeSymbolRebinder {
    public struct Binding {
        public let symbolName: String
        public let replacement: UnsafeMutableRawPointer
        public let original: UnsafeMutablePointer<UnsafeMutableRawPointer?>?

        public init(
            symbolName: String,
            replacement: UnsafeMutableRawPointer,
            original: UnsafeMutablePointer<UnsafeMutableRawPointer?>? = nil
        ) {
            self.symbolName = symbolName
            self.replacement = replacement
            self.original = original
        }
    }

    public enum RebindingError: Error, Equatable, Sendable, LocalizedError {
        case noBindings
        case emptySymbolName
        case allocationFailure
        case registrationFailure

        public var errorDescription: String? {
            switch self {
            case .noBindings:
                "At least one symbol binding is required."
            case .emptySymbolName:
                "A symbol binding cannot have an empty name."
            case .allocationFailure:
                "The symbol rebinder could not allocate its registration state."
            case .registrationFailure:
                "The symbol rebinder could not register the requested bindings."
            }
        }
    }

    /// Registers one or more C ABI function replacements. Names omit the leading Mach-O underscore.
    public static func rebind(_ bindings: [Binding]) throws {
        guard !bindings.isEmpty else { throw RebindingError.noBindings }
        guard bindings.allSatisfy({ !$0.symbolName.isEmpty }) else {
            throw RebindingError.emptySymbolName
        }

        var names: [UnsafeMutablePointer<CChar>] = []
        names.reserveCapacity(bindings.count)
        defer { names.forEach { free($0) } }

        for binding in bindings {
            guard let name = strdup(binding.symbolName) else {
                throw RebindingError.allocationFailure
            }
            names.append(name)
        }

        var nativeBindings = bindings.indices.map { index in
            var nativeBinding = kagi_native_rebinding_t()
            nativeBinding.symbol_name = UnsafePointer<CChar>(names[index])
            nativeBinding.replacement = bindings[index].replacement
            nativeBinding.original = bindings[index].original
            return nativeBinding
        }
        let result = nativeBindings.withUnsafeMutableBufferPointer { buffer in
            kagi_native_rebind_symbols(buffer.baseAddress, buffer.count)
        }
        guard result == 0 else { throw RebindingError.registrationFailure }
    }
}
