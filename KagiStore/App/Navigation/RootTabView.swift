//
//  RootTabView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import UIKit
import KagiStoreKit

/// The root tabs of the five-tab information architecture (M2):
/// Today · Games · Apps · Library · Search.
enum RootTab: String, CaseIterable, Hashable {
    case today
    case games
    case apps
    case library
    case search

    var title: String {
        switch self {
        case .today: NSLocalizedString("Today", comment: "Today tab")
        case .games: NSLocalizedString("Games", comment: "Games tab")
        case .apps: NSLocalizedString("Apps", comment: "Apps tab")
        case .library: NSLocalizedString("Library", comment: "Library tab")
        case .search: NSLocalizedString("Search", comment: "Search tab")
        }
    }

    /// The tab bar symbols; each one says what the tab holds rather than
    /// reusing the same stack glyph for three destinations.
    var systemImage: String {
        switch self {
        case .today: "doc.text.image"
        case .games: AppIcons.games
        case .apps: "square.stack.3d.up.fill"
        case .library: "tray.full.fill"
        case .search: "magnifyingglass"
        }
    }

}

/// The five-tab shell every screen hangs off. Certificates, Tools,
/// and Settings retired their root tabs; their routes resolve through
/// the Profile Hub orbit, presented as a sheet from this shell.
struct RootTabView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var appearance: AppearanceStore
    @Environment(\.scenePhase) private var scenePhase

    // Scene-scoped restoration keeps each window on its last tab without
    // writing transient routes or presentation state into global preferences.
    @SceneStorage("root.selectedTab") private var storedSelectedTab = RootTab.today.rawValue
    private var selectedTab: RootTab {
        get { RootTab(rawValue: storedSelectedTab) ?? .today }
        set { storedSelectedTab = newValue.rawValue }
    }
    private var selectedTabBinding: Binding<RootTab> {
        Binding(
            get: { selectedTab },
            set: { storedSelectedTab = $0.rawValue })
    }
    @State private var showQuickPackageImporter = false
    @State private var showQuickCredentialImporter = false
    @State private var showQuickAppleID = false
    @State private var showQuickAddSource = false
    @State private var showQuickInstallFromURL = false
    @State private var quickNotice: String?
    @AppStorage(AppPreferences.hapticsKey) private var hapticsEnabled = true
    /// Set once the wizard has been finished or skipped, so a launch that has
    /// nothing in it yet still only opens the wizard once.
    @AppStorage(AppPreferences.onboardingCompletedKey) private var onboardingCompleted = false

    /// Opt-in launch probe: preserves the root tab shell but replaces
    /// TodayView's catalog body with a plain label. Pass this argument to
    /// distinguish first-tab crashes
    /// from RootTabView/app-environment crashes. Normal launches are unchanged.
    private var isolatesTodayTab: Bool {
        ProcessInfo.processInfo.arguments.contains(
            "-kagistore-diagnostic-minimal-today")
    }

    var body: some View {
        tabHost
            .overlay(alignment: .top) {
                if environment.isSafeMode {
                    safeModeBanner
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            // A floating pill at the top, where iOS puts its own clipboard
            // affordance. It exists only for a person who turned auto-detect on
            // (or pasted on demand), never on a fresh launch.
            .overlay(alignment: .top) {
                if let suggestion = environment.clipboardWatcher.suggestion {
                    ClipboardImportPrompt(
                        suggestion: suggestion,
                        watcher: environment.clipboardWatcher,
                        downloads: downloadStore,
                        sources: sourceStore,
                        openDeepLink: { environment.handleDeepLink($0) }
                    )
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .animation(.spring(response: 0.34, dampingFraction: 0.86), value: suggestion.id)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                quickActionButton()
                    .padding(.trailing, 20)
                    .padding(.bottom, 64)
                    .opacity(isSplit ? 0 : 1)
                    .scaleEffect(isSplit ? 0.6 : 1, anchor: .bottomTrailing)
                    .allowsHitTesting(!isSplit)
            }
            // A safe-area inset rather than an overlay: it pins the capsules
            // above the home indicator and grows every root scroll view's
            // bottom inset at the same time, so the last row of a shelf is
            // never left underneath the bar.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isSplit {
                    splitRail
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .fileImporter(
                isPresented: $showQuickPackageImporter,
                allowedContentTypes: PackageFileTypes.importable,
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                Task { @MainActor in quickNotice = environment.routeUniversalImport(url) }
            }
            .fileImporter(
                isPresented: $showQuickCredentialImporter,
                allowedContentTypes: [
                    PackageFileTypes.certificate,
                    PackageFileTypes.certificateBundle,
                    PackageFileTypes.provisioningProfile,
                ],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                Task { @MainActor in quickNotice = environment.routeUniversalImport(url) }
            }
            .sheet(isPresented: $showQuickAppleID) {
                AppleIDSignInSheet()
                    .kagiEnvironment()
            }
            .sheet(isPresented: $showQuickAddSource) {
                SourceAddSheet()
                    .kagiEnvironment()
            }
            .sheet(isPresented: $showQuickInstallFromURL) {
                GitHubInstallSheet()
                    .kagiEnvironment()
            }
            .alert(
                "Quick actions",
                isPresented: Binding(
                    get: { quickNotice != nil },
                    set: { if !$0 { quickNotice = nil } })
            ) {
                Button("OK", role: .cancel) { quickNotice = nil }
            } message: {
                Text(quickNotice ?? "")
            }
            // A link is a request, not an order: it arrives from a web page, a
            // message or a QR code, so it is described and confirmed here before
            // anything on this device changes.
            .confirmationDialog(
                environment.pendingInboundRequest?.title ?? "Open this link?",
                isPresented: Binding(
                    get: { environment.pendingInboundRequest != nil },
                    set: { if !$0 { environment.pendingInboundRequest = nil } }),
                titleVisibility: .visible,
                presenting: environment.pendingInboundRequest
            ) { request in
                Button(request.confirmTitle) {
                    Task { await environment.confirmPendingInboundRequest() }
                }
                Button("Cancel", role: .cancel) {
                    environment.discardPendingInboundRequest()
                }
            } message: { request in
                Text(request.detail)
            }
            .sheet(item: $environment.profileRequest) { request in
                // The stores are injected again here: a destination that reads
                // one with `@EnvironmentObject` traps if the copy SwiftUI makes
                // for the sheet does not arrive, and a trap is a force close.
                profileDestination(request.target, tool: request.tool)
                    .kagiEnvironment()
            }
            .fullScreenCover(isPresented: guidedSetupPresented) {
                OnboardingWizardView(
                    // The installer pairs and signs before the app is opened, so a
                    // first launch can arrive ready. Reading the workspace costs one
                    // directory listing and changes nothing on disk.
                    handoff: OnboardingHandoff.scan(directory: AppEnvironment.workspaceDirectory),
                    onFinish: { completeOnboarding() },
                    onSkip: { completeOnboarding() }
                )
                .kagiEnvironment()
            }
            .onAppear {
                schedulePendingRoute()
            }
            .task {
                await prepareLaunch()
            }
            .onChange(of: environment.pendingRoute) { _, route in
                guard route != nil else { return }
                schedulePendingRoute()
            }
            .sensoryFeedback(trigger: selectedTab) { _, _ in
                hapticsEnabled ? .selection : nil
            }
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .active else { return }
                environment.clipboardWatcher.start()
                Task { await environment.clipboardWatcher.inspectOnForeground() }
                Task { await refreshSourcesIfDue() }
            }
    }

    /// UIKit owns tab selection and retains one isolated SwiftUI host per
    /// tab. A tab switch no longer rebuilds a shared SwiftUI TabView graph
    /// or swaps placeholder and navigation roots during preference updates.
    private var tabHost: some View {
        RootTabController(
            selection: selectedTabBinding,
            activeDownloadCount: downloadStore.activeCount,
            isolateToday: isolatesTodayTab,
            hidesTabBar: isSplit,
            environment: environment,
            sourceStore: sourceStore,
            libraryStore: environment.libraryStore,
            libraryManagementStore: environment.libraryManagementStore,
            downloadStore: downloadStore,
            signingStore: environment.signingStore,
            firstInstallationStore: environment.firstInstallationStore,
            signerHandoffStore: environment.signerHandoffStore,
            settingsStore: environment.settingsStore,
            pairingStore: environment.pairingStore,
            packageOptionsStore: environment.packageOptionsStore,
            appearance: appearance
        )
        // The tab host runs to the physical bottom edge, the way the App Store's
        // does: a bar that stops at the safe area leaves a band of dead space
        // under it, and that band is the difference the eye reads as "the bar
        // sits too high". The bar keeps the system's own item inset, and the
        // compact rail is a bottom safe-area inset, so neither lands on the
        // home indicator's gesture region.
        .ignoresSafeArea(.container, edges: .bottom)
    }

    @MainActor
    private func refreshSourcesIfDue() async {
        await sourceStore.refreshIfDue(
            policy: environment.settingsStore.refreshPolicy)
    }

    /// The bottom bar steps aside once the user is really scrolling, exactly
    /// the way Apple Music's does: a compact pill for where you are on the left,
    /// a compact pill for search and quick actions on the right.
    private var isSplit: Bool { environment.rootScrollSplit >= 0.6 }

    /// `size` is the diameter of the button's circle. The floating rail used to
    /// render a 54-point button shrunk into a 40-point frame, which clipped the
    /// circle into a square beside the Today pill; it now asks for the size it
    /// wants and the circle stays a circle.
    private func quickActionButton(size: CGFloat = 54) -> some View {
        Menu {
            Button {
                showQuickPackageImporter = true
            } label: {
                Label("Import IPA / TIPA", systemImage: "doc.badge.plus")
            }
            Button {
                showQuickCredentialImporter = true
            } label: {
                Label(
                    "Import Certificate (.p12 / .mobileprovision / .bscert)",
                    systemImage: "lock.shield")
            }
            Button {
                showQuickAppleID = true
            } label: {
                Label("Sign in with Apple ID", systemImage: "person.badge.key")
            }
            Button {
                showQuickAddSource = true
            } label: {
                Label("Add Source Repository", systemImage: "rectangle.stack.badge.plus")
            }
            Button {
                showQuickInstallFromURL = true
            } label: {
                Label("Install from URL / GitHub", systemImage: "arrow.down.circle")
            }
            // The one place the pasteboard is read on demand from the menu.
            // Nothing is read until this row is tapped.
            Button {
                pasteFromClipboard()
            } label: {
                Label("Paste from Clipboard", systemImage: "doc.on.clipboard")
            }
            Divider()
            Button {
                Task { await refreshEverything() }
            } label: {
                Label("Refresh All Apps", systemImage: "arrow.triangle.2.circlepath")
            }
            Button {
                environment.profileRequest = ProfileSheetRequest(target: .tools, tool: .jit)
            } label: {
                Label("Review JIT readiness", systemImage: "bolt.horizontal.circle")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Theme.accent, in: Circle())
                .shadow(color: Theme.flareShadow, radius: size * 0.22, y: size * 0.11)
                .contentShape(Circle())
        }
        .accessibilityLabel("Quick actions")
        .accessibilityIdentifier("root.quickActions")
        .appAnimation(AppMotion.emphasized, value: isSplit)
    }

    /// Safe Mode, said out loud.
    ///
    /// A smaller app that pretends to be normal is worse than a crash, so the
    /// banner names the state, says what is not running, and gives one button
    /// that clears the record and returns to the full pipeline.
    private var safeModeBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text("Safe Mode")
                    .font(.subheadline.weight(.semibold))
                Text(
                    environment.safeModeReason
                        ?? "Startup pipelines are paused until you leave Safe Mode."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Leave") {
                environment.leaveSafeMode()
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
            .frame(minHeight: 44)
            .accessibilityIdentifier("safety.leaveSafeMode")
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.warning.opacity(0.35))
        }
        .accessibilityIdentifier("safety.banner")
    }

    /// Reads the pasteboard because a person asked for it, and only then.
    ///
    /// The text is classified by the same `ClipboardLink` the automatic watcher
    /// uses, so a link pasted here behaves exactly like one that arrived on its
    /// own — one offer, one pill, one action.
    private func pasteFromClipboard() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            quickNotice = "There is nothing on the clipboard to paste."
            return
        }
        guard environment.clipboardWatcher.accept(text) != nil else {
            quickNotice =
                "That clipboard text is not a package link, a source repository, or a KagiStore link."
            return
        }
    }

    /// Two Liquid Glass capsules side by side once the user is really
    /// scrolling, instead of one bar squeezed into a smaller bar.
    ///
    /// The left capsule says where you are and expands the full bar; the right
    /// one holds Search and the quick-action menu in a single pill. They are
    /// laid out in one row with a spacer between them, so neither can overlap
    /// the other (or the system bar, which steps aside while they are shown).
    private var splitRail: some View {
        HStack(spacing: 12) {
            Button {
                environment.rootScrollSplit = 0
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: selectedTab.systemImage)
                    Text(LocalizedStringKey(selectedTab.title))
                        .lineLimit(1)
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 16)
                .frame(height: 52)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(Theme.separator, lineWidth: 0.5)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to \(selectedTab.title)")
            .accessibilityHint("Shows every tab")
            .accessibilityIdentifier("root.split.currentTab")

            Spacer(minLength: 12)

            HStack(spacing: 12) {
                Button {
                    selectedTabBinding.wrappedValue = .search
                    environment.rootScrollSplit = 0
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 36, height: 36)
                        .frame(width: 44, height: 44)
                        .background(Theme.accentSoft, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Search")
                .accessibilityIdentifier("root.split.search")

                quickActionButton(size: 44)
            }
            .padding(.horizontal, 8)
            .frame(height: 52)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.separator, lineWidth: 0.5))
        }
        .padding(.horizontal, 20)
        // Six points above the home indicator. The rail is a bottom safe-area
        // inset, so it is already placed just outside the indicator's region;
        // this is the only clearance it needs. Ignoring the container safe area
        // instead would draw the capsule over the swipe-up gesture, which is
        // lower than any native bar sits.
        .padding(.bottom, 6)
        .accessibilityIdentifier("root.split.rail")
        .appAnimation(AppMotion.emphasized, value: isSplit)
    }

    /// The quick-action menu's Refresh All: the sources' cached catalog first,
    /// then the Library's own update check, which is what the tab shows.
    @MainActor
    private func refreshEverything() async {
        await environment.sourceStore.refreshCatalogFromCache()
        environment.libraryStore.checkForUpdates(catalog: environment.sourceStore.catalog)
    }

    /// Bootstraps the stores, then decides whether this launch has anything to
    /// show. One main-actor method instead of two statements in a task closure:
    /// the gate has to read the stores, and the task does not run on the actor.
    @MainActor
    private func prepareLaunch() async {
        // The guard runs first: if this launch is the third in a row that did
        // not survive five seconds, the shell must know before it starts the
        // pipelines that were crashing.
        _ = environment.recordLaunchForSafety()
        await environment.bootstrap()
        presentGuidedSetupIfNeeded()
        await confirmLaunchHealth()
    }

    /// Survival, recorded. A launch that is still alive after the guard's window
    /// wipes the crash record, so the next one starts clean.
    private func confirmLaunchHealth() async {
        try? await Task.sleep(
            nanoseconds: UInt64(LaunchSafetyGuard.window * 1_000_000_000))
        guard !Task.isCancelled else { return }
        environment.markLaunchHealthy()
    }

    private var guidedSetupPresented: Binding<Bool> {
        Binding(
            get: { environment.guidedSetupRequested },
            set: { environment.guidedSetupRequested = $0 })
    }

    /// A launch with no sources and no apps has nothing to show; the wizard is
    /// the honest first screen. It does not appear over an existing library,
    /// and it does not appear twice.
    private func presentGuidedSetupIfNeeded() {
        guard !onboardingCompleted,
            environment.libraryStore.entries.isEmpty,
            environment.sourceStore.catalog.entries.isEmpty
        else { return }
        environment.guidedSetupRequested = true
    }

    private func completeOnboarding() {
        onboardingCompleted = true
        environment.guidedSetupRequested = false
    }

    /// Deep links land as a pending route; the shell selects the tab
    /// the route resolves to and presents the Profile Hub orbit for
    /// routes whose root tab retired. App-detail and sources flags are
    /// consumed by the Apps tab when it appears.
    private func schedulePendingRoute() {
        guard let route = environment.pendingRoute else { return }
        Task { @MainActor in
            // Route delivery can happen while the shell is reconciling a
            // tab selection or a scene update. Consume it on the next turn
            // so published route changes do not re-enter that graph pass.
            await Task.yield()
            guard environment.pendingRoute == route else { return }
            applyPendingRoute(route)
        }
    }

    private func applyPendingRoute(_ route: AppRoute) {
        environment.pendingRoute = nil
        selectedTabBinding.wrappedValue = route.rootTab
        if route == .sources {
            // The Apps tab presents source management when it appears.
            environment.pendingSourcesOpen = true
        }
        if let target = route.profileTarget {
            environment.profileRequest = ProfileSheetRequest(
                target: target,
                tool: route.initialToolDestination)
        }
    }
}

/// UIKit owns tab selection and retains a separate SwiftUI host per tab.
/// Root screens use explicit in-view headers and sheet actions rather than
/// NavigationStack readers nested beneath the UIKit tab controller.
@MainActor
private struct RootTabController: UIViewControllerRepresentable {
    @Binding var selection: RootTab
    let activeDownloadCount: Int
    let isolateToday: Bool
    /// True while the compact rail is on screen. The system bar is hidden then:
    /// two capsules above a full bar is the collision this layout exists to fix.
    let hidesTabBar: Bool
    let environment: AppEnvironment
    let sourceStore: SourceStore
    let libraryStore: LibraryStore
    let libraryManagementStore: LibraryManagementStore
    let downloadStore: DownloadStore
    let signingStore: SigningStore
    let firstInstallationStore: FirstInstallationStore
    let signerHandoffStore: SignerHandoffStore
    let settingsStore: SettingsStore
    let pairingStore: PairingStore
    let packageOptionsStore: PackageOptionsStore
    let appearance: AppearanceStore

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }

    func makeUIViewController(context: Context) -> UITabBarController {
        let controller = UITabBarController()
        // The container paints the theme background itself. A clear container
        // over the window is the black band that showed at the top and bottom of
        // every tab before the content drew its first frame.
        controller.view.backgroundColor = UIColor(Theme.background)
        controller.delegate = context.coordinator
        // Keep inactive tabs as UIKit placeholders. Creating five SwiftUI
        // roots at launch eagerly builds every catalog and its layout graph,
        // even though only Today is visible. A root is hosted on first select
        // and then retained by the tab controller.
        controller.viewControllers = RootTab.allCases.enumerated().map { index, tab in
            let placeholder = LazyTabPlaceholderController()
            placeholder.tabBarItem = tabBarItem(for: tab, index: index)
            return placeholder
        }
        controller.selectedIndex = selectedIndex
        installHostIfNeeded(in: controller, at: selectedIndex)
        updateTabBar(controller)
        configureTabBarMinimization(controller)
        applyTabBarVisibility(controller, animated: false)
        context.coordinator.selection = $selection
        return controller
    }

    func updateUIViewController(_ controller: UITabBarController, context: Context) {
        context.coordinator.selection = $selection
        if controller.selectedIndex != selectedIndex {
            controller.selectedIndex = selectedIndex
        }
        installHostIfNeeded(in: controller, at: selectedIndex)
        updateTabBar(controller)
        configureTabBarMinimization(controller)
        applyTabBarVisibility(controller, animated: true)
    }

    /// Hides the system bar while the compact rail is on screen. The hosting
    /// controllers keep their views; only the bar's height and safe-area inset
    /// change, which is what lets the rail sit in the space it vacates.
    private func applyTabBarVisibility(_ controller: UITabBarController, animated: Bool) {
        guard controller.tabBar.isHidden != hidesTabBar else { return }
        let apply = { controller.tabBar.isHidden = self.hidesTabBar }
        guard animated else {
            apply()
            return
        }
        UIView.animate(withDuration: 0.22, animations: apply)
    }

    private func tabBarItem(for tab: RootTab, index: Int) -> UITabBarItem {
        // The symbol is the glyph: it tints with the tab bar's tint like every
        // other item, so Games does not sit in the bar as a full-colour sticker
        // beside four dimmed symbols.
        let image = UIImage(systemName: tab.systemImage)
        let item = UITabBarItem(title: tab.title, image: image, tag: index)
        // Stable identifiers let UI tests and assistive tooling address each
        // destination without depending on localized visible tab titles.
        item.accessibilityLabel = tab.title
        item.accessibilityIdentifier = "root.tab.\(tab.rawValue)"
        return item
    }

    private func installHostIfNeeded(in controller: UITabBarController, at index: Int) {
        guard RootTab.allCases.indices.contains(index),
            let existing = controller.viewControllers,
            existing[index] is LazyTabPlaceholderController
        else {
            return
        }
        let tab = RootTab.allCases[index]
        let host = UIHostingController(rootView: hostedRoot(for: tab))
        host.tabBarItem = tabBarItem(for: tab, index: index)
        host.view.backgroundColor = UIColor(Theme.background)
        var controllers = existing
        controllers[index] = host
        controller.setViewControllers(controllers, animated: false)
        controller.selectedIndex = index
    }

    private var selectedIndex: Int {
        RootTab.allCases.firstIndex(of: selection) ?? 0
    }

    private func updateTabBar(_ controller: UITabBarController) {
        let tint = UIColor(Theme.accent)
        controller.tabBar.tintColor = tint
        controller.view.tintColor = tint
        controller.tabBar.unselectedItemTintColor = .secondaryLabel
        if let libraryIndex = RootTab.allCases.firstIndex(of: .library),
            let item = controller.tabBar.items?[libraryIndex]
        {
            item.badgeValue = activeDownloadCount > 0 ? String(activeDownloadCount) : nil
        }
    }

    /// Use UIKit's native scroll-driven tab-bar minimization on current OS
    /// releases. Earlier releases (including the iOS 17 deployment floor)
    /// keep the standard, always-visible system tab bar; the five destinations
    /// and their independently retained hosting controllers are unchanged.
    private func configureTabBarMinimization(_ controller: UITabBarController) {
        #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                controller.tabBarMinimizeBehavior = .onScrollDown
            }
        #endif
    }

    private func hostedRoot(for tab: RootTab) -> AnyView {
        let screen: AnyView
        switch tab {
        case .today:
            if isolateToday {
                screen = AnyView(
                    Text("KagiStore diagnostic: Today tab body isolated")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("launch-diagnostic.minimal-today"))
            } else {
                screen = AnyView(TodayView())
            }
        case .games:
            screen = AnyView(GamesCatalogView())
        case .apps:
            screen = AnyView(AppsCatalogView())
        case .library:
            screen = AnyView(LibraryView())
        case .search:
            screen = AnyView(SearchView())
        }

        return AnyView(
            // Every store a root screen may read is injected here. A hosting
            // controller built by hand does not inherit the SwiftUI environment
            // that surrounds the representable, so a store left out of this
            // list is not "sometimes missing": the first screen that reads it
            // traps, which is a force close rather than a blank row.
            HostedTabRoot(content: screen)
                .environmentObject(environment)
                .environmentObject(sourceStore)
                .environmentObject(libraryStore)
                .environmentObject(libraryManagementStore)
                .environmentObject(downloadStore)
                .environmentObject(signingStore)
                .environmentObject(firstInstallationStore)
                .environmentObject(signerHandoffStore)
                .environmentObject(settingsStore)
                .environmentObject(pairingStore)
                .environmentObject(packageOptionsStore)
                .environmentObject(appearance)
        )
    }

    @MainActor
    final class Coordinator: NSObject, UITabBarControllerDelegate {
        var selection: Binding<RootTab>
        private var pendingSelectionTask: Task<Void, Never>?

        init(selection: Binding<RootTab>) {
            self.selection = selection
        }

        func tabBarController(
            _ tabBarController: UITabBarController,
            didSelect viewController: UIViewController
        ) {
            let index = tabBarController.selectedIndex
            guard RootTab.allCases.indices.contains(index) else { return }
            let tab = RootTab.allCases[index]
            guard selection.wrappedValue != tab else { return }
            pendingSelectionTask?.cancel()
            pendingSelectionTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, !Task.isCancelled else { return }
                self.selection.wrappedValue = tab
                self.pendingSelectionTask = nil
            }
        }
    }
}

/// Lightweight tabs remain in UIKit until selected. They carry no SwiftUI
/// content or observable dependencies, keeping launch layout bounded.
@MainActor
private final class LazyTabPlaceholderController: UIViewController {}

/// Applies live theme settings inside each isolated hosting controller.
@MainActor
private struct HostedTabRoot: View {
    let content: AnyView
    @EnvironmentObject private var appearance: AppearanceStore

    var body: some View {
        content
            // Edge to edge: the background runs under the status bar and the
            // home indicator while the content keeps its safe-area insets, so a
            // scrolling list is never framed by an opaque border.
            .background(Theme.background, ignoresSafeAreaEdges: .all)
            .appBaseTypography()
            .tint(Theme.accent)
            .preferredColorScheme(appearance.effectiveColorScheme)
    }
}

/// Shared navigation destinations used by more than one tab.
enum AppNavigation {
    /// Applies a deep-link action that changes state instead of navigating.
    @MainActor
    static func apply(
        _ action: DeepLinkRouter.Action,
        environment: AppEnvironment
    ) async {
        switch action {
        case .installRemote(let url):
            // A link can name a package or an OTA manifest; the coordinator
            // classifies it, reads a manifest's declaration and refuses what
            // the installer could not act on.
            await RemoteInstallCoordinator.start(link: url, environment: environment)
        case .addSource(let url):
            await environment.sourceStore.addSource(url: url)
        case .refresh:
            await environment.sourceStore.refreshAll()
        case .certificate(let data, let password):
            environment.signingStore.importP12(data: data, password: password)
        case .pairingRecord(let data):
            // Written to a private temporary file first so the record goes
            // through the same importer a picked file does: one validation path,
            // not a second one for links.
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("DeepLinkPairing-\(UUID().uuidString)", isDirectory: true)
            guard
                (try? FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true)) != nil
            else { return }
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("link.mobiledevicepairing")
            guard (try? data.write(to: url, options: [.atomic, .completeFileProtection])) != nil
            else { return }
            environment.pairingStore.importFrom(url)
        case .openApp, .route:
            break
        case .importStaged:
            // Claimed and applied by the environment itself; navigation
            // already points at the library.
            break
        }
    }
}
