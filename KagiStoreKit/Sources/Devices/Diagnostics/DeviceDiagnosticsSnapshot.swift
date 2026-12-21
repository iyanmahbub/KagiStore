//
//  DeviceDiagnosticsSnapshot.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Darwin
import Foundation

/// Non-identifying hardware and runtime facts obtained from public system APIs.
/// This deliberately does not call private MobileGestalt symbols or expose
/// serial numbers, UDIDs, device names, or account identifiers.
public struct DeviceDiagnosticsSnapshot: Equatable, Sendable {
    public let hardwareIdentifier: String
    public let processArchitecture: String
    public let operatingSystem: String
    public let processorCount: Int
    public let physicalMemoryBytes: UInt64

    public init(
        hardwareIdentifier: String, processArchitecture: String,
        operatingSystem: String, processorCount: Int,
        physicalMemoryBytes: UInt64
    ) {
        self.hardwareIdentifier = hardwareIdentifier
        self.processArchitecture = processArchitecture
        self.operatingSystem = operatingSystem
        self.processorCount = processorCount
        self.physicalMemoryBytes = physicalMemoryBytes
    }

    public static func current() -> DeviceDiagnosticsSnapshot {
        var systemInfo = utsname()
        let machine: String
        if uname(&systemInfo) == 0 {
            let machineCapacity = MemoryLayout.size(ofValue: systemInfo.machine)
            machine = withUnsafePointer(to: &systemInfo.machine) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: machineCapacity) {
                    String(cString: $0)
                }
            }
        } else {
            machine = "Unavailable"
        }
        return DeviceDiagnosticsSnapshot(
            hardwareIdentifier: machine,
            processArchitecture: architectureName,
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            processorCount: ProcessInfo.processInfo.processorCount,
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory)
    }

    private static var architectureName: String {
        #if arch(arm64)
            "arm64"
        #elseif arch(x86_64)
            "x86_64"
        #elseif arch(arm)
            "arm"
        #elseif arch(i386)
            "i386"
        #else
            "unknown"
        #endif
    }
}
