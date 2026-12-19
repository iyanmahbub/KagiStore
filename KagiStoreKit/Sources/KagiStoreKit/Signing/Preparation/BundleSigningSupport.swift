import Foundation

/// Bundle walking and per-image signing shared by the Standard and
/// Native signers.
///
/// The Core signer keeps its own preserved implementation; these two
/// signers share this support code so their independent pipelines do
/// not fork the fixed-point signature layout logic. Everything here is
/// internal to the Signing subsystem — nothing outside it calls in.
enum BundleSigningSupport {
    /// What one Mach-O image needs in its signature.
    struct ImageContext {
        let identifier: String
        /// Entitlements plist, attached only to app and extension
        /// executables.
        let entitlements: Data?
        /// Info.plist whose hash goes into special slot 1.
        let infoPlist: Data?
        let isMainBinary: Bool
    }

    /// Every Mach-O image under `root`, ordered by path for a stable
    /// signing sequence.
    static func collectMachOImages(in root: URL) throws -> [URL] {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(at: root,
                                                  includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }
        var results: [URL] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            if values?.isDirectory == true { continue }
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            let head = (try? handle.read(upToCount: 4)) ?? Data()
            if MachOImage.looksLikeMachO(head) {
                results.append(url)
            }
        }
        return results.sorted { $0.path < $1.path }
    }

    /// Resolves the signing context for one image: identifiers,
    /// entitlements, and the Info.plist hash slot.
    static func context(for url: URL, workspace: URL,
                        appInfo: AppBundleInfo,
                        signedIdentifier: String,
                        mainExecutable: URL?,
                        mainInfoPlist: URL,
                        profile: ProvisioningProfile,
                        request: SigningRequest) throws -> ImageContext {
        let path = url.path

        if let mainExecutable,
           url.resolvingSymlinksInPath().path == mainExecutable.resolvingSymlinksInPath().path {
            let entitlements = try EntitlementsPolicy.resolve(
                profile: profile, bundleIdentifier: signedIdentifier,
                requested: request.entitlementOverrides,
                increaseMemoryLimit: request.increaseMemoryLimit,
                appGroups: request.appGroups)
            let plist = try? Data(contentsOf: mainInfoPlist)
            return ImageContext(identifier: request.identifierOverride ?? signedIdentifier,
                                entitlements: try EntitlementsPolicy.encode(entitlements),
                                infoPlist: plist,
                                isMainBinary: true)
        }

        // Extension executables: everything under PlugIns/<X>.appex that
        // is the bundle's own executable.
        if let appexRange = path.range(of: ".appex/") {
            let appexDirectory = String(path[..<appexRange.upperBound])
            let infoPlistURL = URL(fileURLWithPath: appexDirectory)
                .appendingPathComponent("Info.plist")
            if let data = try? Data(contentsOf: infoPlistURL),
               let plist = try? PropertyListSerialization.propertyList(from: data,
                                                                      options: [],
                                                                      format: nil) as? [String: Any],
               let identifier = plist["CFBundleIdentifier"] as? String {
                let executableName = plist["CFBundleExecutable"] as? String
                let isExecutable = executableName.map {
                    url.lastPathComponent == $0
                } ?? false
                if isExecutable {
                    let entitlements = try EntitlementsPolicy.resolve(
                        profile: profile, bundleIdentifier: identifier,
                        requested: request.entitlementOverrides,
                        increaseMemoryLimit: request.increaseMemoryLimit,
                        appGroups: request.appGroups)
                    return ImageContext(identifier: identifier,
                                        entitlements: try EntitlementsPolicy.encode(entitlements),
                                        infoPlist: data,
                                        isMainBinary: false)
                }
            }
        }

        // Frameworks, libraries, and helpers: identify without
        // entitlements.
        let identifier = bundleIdentifierForSupportBinary(at: url)
        return ImageContext(identifier: identifier, entitlements: nil,
                            infoPlist: nil, isMainBinary: false)
    }

    private static func bundleIdentifierForSupportBinary(at url: URL) -> String {
        let parent = url.deletingLastPathComponent()
        let infoPlist = parent.appendingPathComponent("Info.plist")
        if let data = try? Data(contentsOf: infoPlist),
           let plist = try? PropertyListSerialization.propertyList(from: data,
                                                                  options: [],
                                                                  format: nil) as? [String: Any],
           let identifier = plist["CFBundleIdentifier"] as? String {
            return identifier
        }
        return url.lastPathComponent
    }

    #if canImport(Security)
    /// Writes the code directory, requirements, entitlements, and CMS
    /// signature into one image, resolving the size fixed point by
    /// re-signing until the recorded and actual CMS sizes agree.
    static func signImage(at url: URL, context: ImageContext,
                          request: SigningRequest) throws {
        let originalData = try Data(contentsOf: url)
        guard let image = try? MachOImage(data: originalData) else {
            return
        }

        let contentEnd = try image.signatureContentEnd()
        let codeSlots = CodeSignatureBuilder.codeSlotCount(for: contentEnd)
        let requirements = CodeSignatureBuilder.requirementsBlob(
            identifier: context.identifier)
        var entitlementsBlob: Data?
        if let entitlements = context.entitlements {
            entitlementsBlob = CodeSignatureBuilder.entitlementsBlob(entitlements)
        }

        var specialHashes: [Int: Data] = [
            CodeSignatureBuilder.specialSlotRequirements: SHA256.hash(requirements),
        ]
        if let infoPlist = context.infoPlist {
            specialHashes[CodeSignatureBuilder.specialSlotInfoPlist] = SHA256.hash(infoPlist)
        }
        if let entitlementsBlob {
            specialHashes[CodeSignatureBuilder.specialSlotEntitlements] = SHA256.hash(entitlementsBlob)
        }
        let specialSlots = entitlementsBlob == nil ? 2 : 5
        let team = request.identity.teamIdentifier
        let cdSize = CodeSignatureBuilder.codeDirectorySize(
            identifier: context.identifier, teamIdentifier: team,
            specialSlots: specialSlots, codeSlots: codeSlots)

        var previousCMSCount: Int? = nil
        var signedBlob: Data?

        for _ in 0..<8 {
            let cmsEstimate = previousCMSCount ?? 1024
            let blobSize = CodeSignatureBuilder.embeddedSize(
                codeDirectory: cdSize, requirements: requirements.count,
                entitlements: entitlementsBlob?.count, cms: cmsEstimate)

            var attempt = try MachOImage(data: originalData)
            let contentRange = try attempt.prepareSignatureSlot(
                contentEnd: contentEnd, blobSize: blobSize)
            let content = Array(attempt.signedContent[contentRange])

            let pages = CodeSignatureBuilder.pageHashes(
                content: content, codeLimit: contentEnd)
            let codeDirectory = CodeSignatureBuilder.codeDirectory(
                .init(identifier: context.identifier,
                      teamIdentifier: team,
                      flags: 0,
                      codeLimit: contentEnd,
                      pageHashes: pages,
                      specialHashes: specialHashes,
                      execSegmentRange: attempt.textSegmentRange,
                      isMainBinary: context.isMainBinary))

            let cms = try CMSSigner.sign(content: codeDirectory,
                                         identity: request.identity)
            let actualSize = CodeSignatureBuilder.embeddedSize(
                codeDirectory: codeDirectory.count, requirements: requirements.count,
                entitlements: entitlementsBlob?.count, cms: cms.count)

            if actualSize == blobSize {
                let superblob = CodeSignatureBuilder.embed(
                    codeDirectory: codeDirectory, requirements: requirements,
                    entitlements: entitlementsBlob, cms: cms)
                attempt.attachSignature(superblob, at: contentEnd)
                signedBlob = attempt.data
                break
            }
            previousCMSCount = cms.count
        }

        guard let signedBlob else {
            throw StoreError.signingFailed(
                "signature size did not converge for \(context.identifier)")
        }
        try signedBlob.write(to: url, options: .atomic)
    }
    #endif
}
