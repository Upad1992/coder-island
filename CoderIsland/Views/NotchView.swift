import SwiftUI

struct IslandView: View {
    @ObservedObject var agentManager: AgentManager
    @ObservedObject var viewModel: NotchWindowViewModel

    @State private var isHovered = false
    @State private var hoverTimer: Timer?
    /// Staggered content visibility — content fades in AFTER the shape
    /// finishes expanding, and fades out BEFORE the shape starts collapsing.
    @State private var expandedContentVisible = false
    @State private var compactContentVisible = true
    @State private var showControlMenu = false
    @State private var isGearHovered = false
    @State private var isSettingsHovered = false
    @State private var isSoundHovered = false
    @State private var isQuitHovered = false
    @State private var hoveredUsageButton: AgentType?
    @State private var usagePopoverShowTimer: Timer?
    @State private var usagePopoverDismissTimer: Timer?
    @ObservedObject private var usageManager: UsageManager = .shared
    @AppStorage("soundEnabled") private var soundEnabled: Bool = true
    #if DEBUG
    /// Live-bound to the same UserDefault the Settings toggle writes.
    /// When > 0, the overlay draws a fake camera cutout at this width.
    @AppStorage("debug.simulatedNotchWidth") private var simulatedNotchWidth: Double = 0
    /// Matches the height NotchWindow.resolveNotchGeometry uses (32pt
    /// ≈ MacBook Pro 14"/16" notch height).
    private let simulatedNotchHeight: CGFloat = 32
    #endif

    private let barColor = Color.black
    private let usagePopoverShowDelay: TimeInterval = 0.15
    private let usageButtonSize = CGSize(width: 26, height: 22)
    private let usageButtonSpacing: CGFloat = 12
    private let usageOverlayTopInset: CGFloat = 6
    private let usageOverlayLeadingInset: CGFloat = 12
    private let usagePopoverTopGap: CGFloat = 8
    // Extra padding around the shape so corners + shadow are visible
    static let inset: CGFloat = 24

    /// Compact bar content (icon, name, badge) is invisible to humans
    /// in fullscreen-hidden mode. Note we use 0.001 instead of 0 —
    /// SwiftUI disables hit testing on views with `.opacity(0)`, which
    /// would silently break hover-to-expand. 0.001 is below the human
    /// visibility threshold but keeps SwiftUI delivering events.
    private var compactBarOpacity: Double {
        if viewModel.isExpanded { return 0.001 }
        if viewModel.fullscreenHidden { return 0.001 }
        return 1
    }

    /// The bar background shape disappears completely in
    /// fullscreen-hidden mode (the .background isn't part of the hit
    /// path, so 0 here is fine).
    private var barShapeOpacity: Double {
        if viewModel.fullscreenHidden && !viewModel.isExpanded { return 0 }
        return 1
    }

    var body: some View {
        let targetWidth = viewModel.isExpanded ? viewModel.panelWidth : viewModel.compactBarWidth
        let targetHeight: CGFloat = viewModel.isExpanded
            ? min(viewModel.expandedContentHeight, viewModel.maxExpandedHeight)
            : viewModel.compactBarHeight

        ZStack(alignment: .top) {
            compactContent
                .allowsHitTesting(!viewModel.isExpanded)
                .onHover { hovering in
                    handleHoverChange(hovering)
                }
                .opacity(compactContentVisible ? compactBarOpacity : 0.001)

            if viewModel.isExpanded {
                expandedContent
                    .onHover { hovering in
                        handleHoverChange(hovering)
                    }
                    .opacity(expandedContentVisible ? 1 : 0)
            }
        }
        .frame(width: targetWidth, height: targetHeight,
               alignment: viewModel.isExpanded ? .top : .center)
        .clipped()
        .padding(.horizontal, Self.inset)
        .padding(.bottom, Self.inset)
        .frame(width: targetWidth + Self.inset * 2, height: targetHeight + Self.inset, alignment: .top)
        .background(
            NotchShape(
                    topCornerRadius: viewModel.isExpanded ? 16 : 8,
                    bottomCornerRadius: viewModel.isExpanded ? 20 : 14
                )
                .fill(barColor)
                .padding(.horizontal, Self.inset)
                .padding(.bottom, Self.inset)
                .shadow(
                    color: (isHovered || viewModel.isExpanded) ? .black.opacity(0.5) : .clear,
                    radius: (isHovered || viewModel.isExpanded) ? 8 : 0, y: 3
                )
                .opacity(barShapeOpacity)
        )
        // Don't pad top — stays flush with screen edge
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        #if DEBUG
        // Simulated hardware notch — visible only when the debug
        // "Simulate notch" setting is on. Renders a solid black
        // rectangle at the top-center at the configured width and
        // height so developers on non-notch Macs can see how the
        // compact bar wraps around a camera cutout. Placed as an
        // overlay so it sits above the bar and animation layers.
        .overlay(alignment: .top) {
            if simulatedNotchWidth > 0 {
                Rectangle()
                    .fill(Color.black)
                    .frame(width: simulatedNotchWidth, height: simulatedNotchHeight)
                    .allowsHitTesting(false)
            }
        }
        #endif
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: viewModel.isExpanded)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: viewModel.expandedContentHeight)
        .onChange(of: viewModel.isExpanded) { expanded in
            if expanded {
                // Compact fades out immediately
                withAnimation(.easeOut(duration: 0.1)) {
                    compactContentVisible = false
                }
                // Expanded content fades in after shape starts growing
                withAnimation(.easeOut(duration: 0.25).delay(0.12)) {
                    expandedContentVisible = true
                }
            } else {
                // Expanded content fades out quickly
                withAnimation(.easeOut(duration: 0.1)) {
                    expandedContentVisible = false
                }
                // Compact fades in after shape finishes shrinking
                withAnimation(.easeOut(duration: 0.25).delay(0.15)) {
                    compactContentVisible = true
                }
            }
        }
    }

    private func handleHoverChange(_ hovering: Bool) {
        withAnimation(.easeInOut(duration: 0.2)) {
            isHovered = hovering
        }
        hoverTimer?.invalidate()

        if hovering {
            hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { _ in
                if !viewModel.isExpanded {
                    viewModel.toggle()
                }
            }
        } else {
            hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { _ in
                // Don't collapse if there's a pending ask question
                let hasAsk = agentManager.sessions.contains { $0.askQuestion != nil }
                // Don't collapse if the cursor is still over the visible
                // panel. `.onHover(false)` can fire spuriously on the
                // compact view when `.allowsHitTesting` flips off during
                // expand, and the expanded view's `.onHover(true)` doesn't
                // fire when the mouse is already inside it at appear-time
                // — checking the OS cursor position is the reliable signal.
                // Without this, hovering the empty-state compact bar would
                // oscillate: expand → spurious hover(false) → collapse →
                // re-expand (via the onStateChange recovery) → repeat.
                if viewModel.isCursorOverVisibleRect?() == true { return }
                if viewModel.isExpanded && !hasAsk {
                    viewModel.collapse()
                }
            }
        }
    }

    // MARK: - Compact Bar

    private var compactContent: some View {
        HStack(spacing: 6) {
            if agentManager.sessions.isEmpty && viewModel.pendingPermissions.isEmpty {
                // Flank with Spacers so the icon + text stay centered when
                // the HStack fills the full bar width (see frame below).
                Spacer(minLength: 0)
                Image(systemName: "sparkles")
                    .font(.system(size: 10))
                    .foregroundColor(.gray)
                Text("No agents")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(.gray)
                Spacer(minLength: 0)
            } else if let first = agentManager.sessions.first {
                // Priority for what to surface in the compact bar:
                // 1) session with a pending permission (hook-based)
                // 2) session with a pending question card (hook-based, e.g.
                //    CodeArts, which has no transcript — the card is the only
                //    proof anything is waiting on the user)
                // 3) session that's waiting (ask/permission via jsonl fallback)
                // 4) first session
                let permSession = agentManager.sessions.first { s in
                    viewModel.pendingPermissions.contains { $0.sessionId == s.id }
                }
                let hookAskSession = agentManager.sessions.first { s in
                    viewModel.pendingAsks.contains { $0.sessionId == s.id }
                }
                let askSession = agentManager.sessions.first(where: { $0.status == .waiting })
                let displaySession = permSession ?? hookAskSession ?? askSession ?? first
                let displayHasPermission = permSession != nil && displaySession.id == permSession?.id
                let displayHasAsk = hookAskSession != nil && displaySession.id == hookAskSession?.id

                // Sprite + status indicator — extracted so the subview can
                // @ObservedObject the AgentSession directly. Without that,
                // NotchView only observes `agentManager` and
                // agentManager.sessions[i].status mutations don't trigger
                // a re-render here (class AgentSession is held by
                // reference, array identity is unchanged). Result was
                // compact bar stuck on the old indicator (e.g. CometTrail
                // from a prior .running) after the session transitioned
                // to .justFinished.
                CompactSpriteAndIndicator(
                    session: displaySession,
                    hasPendingPermission: displayHasPermission,
                    hasPendingAsk: displayHasAsk
                )

                // Task name: only show on non-notch Macs. On notch Macs
                // the name would render behind the camera cutout and be
                // invisible anyway; suppressing it lets the HStack's
                // Spacer pull the right-side badge all the way to the
                // right shoulder instead of crowding near the cutout.
                if !viewModel.hasNotch {
                    Text(displaySession.taskName)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundColor(displaySession.status.isRecentlyFinished ? .gray : .white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 160, alignment: .leading)
                        .layoutPriority(1)
                }

                // Subtitle: hidden on notch Macs (it would render behind the
                // camera cutout anyway). On non-notch Macs it expands to fill
                // all remaining width, text right-aligned so short subtitles
                // sit near the indicator and long ones get the full gap.
                let subtitleInfo: (text: String, color: Color)? = {
                    if displayHasPermission {
                        return ("Permission needed", .orange.opacity(0.85))
                    }
                    if displaySession.status == .waiting {
                        return ("Waiting for answer...", .orange.opacity(0.8))
                    }
                    if displaySession.status.isRecentlyFinished {
                        return ("Just finished", Color(nsColor: .systemGreen).opacity(0.85))
                    }
                    if let subtitle = displaySession.subtitle, !subtitle.isEmpty {
                        return (subtitle, .white.opacity(0.6))
                    }
                    return nil
                }()

                if !viewModel.hasNotch, let sub = subtitleInfo {
                    Text(sub.text)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(sub.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.leading, 8)
                } else {
                    Spacer(minLength: 0)
                }

                // Right indicator: ! for pending permission, ? for ask/waiting, count otherwise
                let hasWaiting = agentManager.sessions.contains { $0.status == .waiting }
                let hasAnyPermission = !viewModel.pendingPermissions.isEmpty
                if hasAnyPermission {
                    PixelStatusIcon(
                        pixels: [(1,0),(1,1),(1,2),(1,3),(1,5)],
                        color: .orange
                    )
                    .scaleEffect(0.9)
                } else if hasWaiting {
                    PixelStatusIcon(
                        pixels: [(1,0),(2,0),(3,1),(2,2),(1,3),(1,5)],
                        color: .orange
                    )
                    .scaleEffect(0.9)
                } else if agentManager.sessions.count > 1 {
                    Text("\(agentManager.sessions.count)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.7))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(
                            // Match TagBadge: explicit RGB so the fill
                            // survives older macOS compositors.
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color(red: 0.19, green: 0.19, blue: 0.21))
                        )
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        // Keep only a small extra inset on notch Macs to avoid over-compressing text.
        .padding(.horizontal, viewModel.hasNotch ? 0 : 0)
        // Pin to the compact-bar dimensions so the hover area covers the
        // entire visible strip (incl. the wings around the camera cutout).
        // IMPORTANT: fixed dims (not maxWidth/maxHeight .infinity) —
        // otherwise compactContent would briefly fill the enclosing
        // ZStack's animated frame during the expanded→collapsed spring
        // shrink, land its hit region over the former expanded panel
        // area, and re-fire `.onHover(true)` on click-to-collapse, causing
        // the panel to snap right back open.
        .frame(width: viewModel.compactBarWidth, height: viewModel.compactBarHeight)
        .contentShape(Rectangle())
    }

    // MARK: - Expanded Panel

    /// Extra clearance under the camera cutout.
    ///
    /// `topReservedSpace` already resolves to `topInset - 8`. On this machine
    /// `topInset` is 38 (menu bar) against a 32pt cutout, leaving 10pt; but on a
    /// machine where the menu bar is exactly as tall as the notch the same
    /// expression leaves 4pt, which reads as content pressed against the cutout.
    /// 8pt buys >=12pt on every configuration.
    static let extraTopClearance: CGFloat = 8

    /// Pending requests as queue tabs, in arrival order.
    private var pendingTabs: [PendingTabItem] {
        pendingTabItems(
            permissions: viewModel.pendingPermissions,
            asks: viewModel.pendingAsks,
            sessions: agentManager.sessions
        )
    }

    private func sessionList(excludingSessionIds ids: Set<String>) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(spacing: 4) {
                ForEach(agentManager.sessions.filter { !ids.contains($0.id) }) { session in
                    SessionCard(session: session, viewModel: viewModel, agentManager: agentManager)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var orphanPermissions: [PermissionRequest] {
        let activeSessionIds = Set(agentManager.sessions.map(\.id))
        return viewModel.pendingPermissions.filter { !activeSessionIds.contains($0.sessionId) }
    }

    @ViewBuilder
    private func orphanPermissionBanner(_ req: PermissionRequest) -> some View {
        PermissionBannerView(
            request: req,
            onAllow: { viewModel.allowPermission(req.id) },
            onAllowAlways: { viewModel.allowPermissionAlways(req.id) },
            onDeny: { viewModel.denyPermission(req.id) },
            onCancel: { viewModel.cancelPermission(req.id) }
        )
    }

    private var expandedContent: some View {
        expandedContentBody
            .contentShape(Rectangle())
            .contextMenu {
                Button("Settings...") {
                    viewModel.collapse()
                    NotificationCenter.default.post(name: .coderIslandOpenSettings, object: nil)
                }
                Button(soundEnabled ? "Mute Sound Effects" : "Unmute Sound Effects") {
                    soundEnabled.toggle()
                }
                Divider()
                Button("Quit Coder Island") {
                    NotificationCenter.default.post(name: .coderIslandQuitApp, object: nil)
                }
            }
    }

    private var expandedContentBody: some View {
        let tabs = pendingTabs
        let selectedId = viewModel.selectedPendingRequestId ?? tabs.first?.id ?? ""
        return VStack(spacing: 4) {
            Spacer().frame(height: topReservedSpace + Self.extraTopClearance)

            if tabs.count >= 2 {
                // Queue mode: one request at a time, the rest reachable as tabs.
                // The selected request keeps its full SessionCard because its row
                // button is the only jump-back affordance — a bare banner has no
                // way back to the terminal.
                PendingTabStrip(
                    items: tabs,
                    selectedId: selectedId,
                    onSelect: { newId in
                        withAnimation(NotchWindowViewModel.expandAnimation) {
                            viewModel.selectedPendingRequestId = newId
                        }
                    }
                )
                .padding(.bottom, 2)

                if let tab = tabs.first(where: { $0.id == selectedId }) {
                    PendingTabCard(
                        tab: tab,
                        sessions: agentManager.sessions,
                        viewModel: viewModel,
                        agentManager: agentManager,
                        interactive: true
                    )
                }

                // Sessions already represented by a tab are not repeated below.
                sessionList(excludingSessionIds: Set(tabs.map(\.sessionId)))
            } else {
                // Orphan permission banners: requests whose sessionId doesn't match any
                // active session are rendered at the top so they're not lost. Kept
                // OUTSIDE the ScrollView so they stay pinned and can't be scrolled
                // away — they're a critical fallback interaction.
                ForEach(orphanPermissions) { req in
                    orphanPermissionBanner(req)
                }

                if agentManager.sessions.isEmpty && viewModel.pendingPermissions.isEmpty && viewModel.pendingAsks.isEmpty {
                    emptyState
                } else {
                    sessionList(excludingSessionIds: [])
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .top)
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                usageButtonsOverlay

                if let hoveredUsageButton {
                    usagePopover(for: hoveredUsageButton, usage: aggregatedUsage(for: hoveredUsageButton))
                        .fixedSize()
                        .onHover { hovering in
                            handleUsageHover(type: hoveredUsageButton, hovering: hovering, source: .popover)
                        }
                        .padding(.leading, usagePopoverLeadingOffset(for: hoveredUsageButton))
                        .padding(.top, usageButtonSize.height + usagePopoverTopGap)
                }
            }
            // Icons sit on the left edge, beside the camera cutout —
            // they don't need to be pushed below it. Use the same
            // small offset for notch and non-notch Macs.
            .padding(.top, usageOverlayTopInset)
            .padding(.leading, usageOverlayLeadingInset)
        }
        .overlay(alignment: .topTrailing) {
            ZStack(alignment: .topTrailing) {
                if showControlMenu {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            showControlMenu = false
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea()
                }

                VStack(alignment: .trailing, spacing: 4) {
                    Button {
                        showControlMenu.toggle()
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7)
                                .fill(isGearHovered ? Color.white.opacity(0.20) : Color.clear)
                            Image(systemName: "gearshape.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.white.opacity(0.95))
                        }
                        .frame(width: 24, height: 20)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .contentShape(RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        isGearHovered = hovering
                    }

                    if showControlMenu {
                        VStack(spacing: 0) {
                            Button {
                                showControlMenu = false
                                viewModel.collapse()
                                NotificationCenter.default.post(name: .coderIslandOpenSettings, object: nil)
                            } label: {
                                HStack(spacing: 0) {
                                    Text("Settings...")
                                    Spacer(minLength: 0)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isSettingsHovered ? Color.white.opacity(0.16) : Color.clear)
                                )
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                isSettingsHovered = hovering
                            }

                            Button {
                                showControlMenu = false
                                soundEnabled.toggle()
                            } label: {
                                HStack(spacing: 0) {
                                    Text(soundEnabled ? "Mute Sound Effects" : "Unmute Sound Effects")
                                        .lineLimit(1)
                                        .fixedSize()
                                    Spacer(minLength: 0)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isSoundHovered ? Color.white.opacity(0.16) : Color.clear)
                                )
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                isSoundHovered = hovering
                            }

                            Button {
                                showControlMenu = false
                                NotificationCenter.default.post(name: .coderIslandQuitApp, object: nil)
                            } label: {
                                HStack(spacing: 0) {
                                    Text("Quit Coder Island")
                                    Spacer(minLength: 0)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isQuitHovered ? Color.red.opacity(0.20) : Color.clear)
                                )
                            }
                            .buttonStyle(.plain)
                            .foregroundColor(.red.opacity(0.9))
                            .onHover { hovering in
                                isQuitHovered = hovering
                            }
                        }
                        .padding(6)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white)
                        .frame(minWidth: 170, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: true)
                        .background(
                            // Opaque on purpose: a 0.92 alpha let the row text
                            // underneath show through and read as an overlap
                            // (measured 2026-10-22). Explicit RGB, not
                            // translucent white over black.
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color(red: 0.08, green: 0.08, blue: 0.09))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12)
                                        .stroke(Color.white.opacity(0.16), lineWidth: 1)
                                )
                        )
                        .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
                    }
                }
            }
            .padding(.top, 6)
            .padding(.trailing, 12)
        }
    }

    // MARK: - Usage Buttons (top-left of expanded panel)

    @AppStorage("showUsageLimits") private var showUsageLimits = true
    @AppStorage("showUsageInline") private var showUsageInline = true

    @ViewBuilder
    private var usageButtonsOverlay: some View {
        if showUsageLimits {
            HStack(spacing: usageButtonSpacing) {
                usageButton(for: .claudeCode)
                usageButton(for: .codex)
            }
        }
    }

    @ViewBuilder
    private func usageButton(for type: AgentType) -> some View {
        let usage = aggregatedUsage(for: type)
        let isHovering = hoveredUsageButton == type
        let isAvailable = usage != nil
        let primary: Int? = usage?.primaryPercentUsed.map { max(0, 100 - Int($0.rounded())) }
        let secondary: Int? = usage?.secondaryPercentUsed.map { max(0, 100 - Int($0.rounded())) }

        HStack(spacing: 4) {
            Group {
                switch type {
                case .claudeCode:
                    ClaudePixelChar(isAnimating: false)
                case .codex:
                    CodexPixelChar(isAnimating: false)
                case .codebuddy:
                    CodeBuddyPixelChar(isAnimating: false)
                case .trae:
                    GlyphPixelChar(glyph: .trae, isAnimating: false)
                case .codeArts:
                    GlyphPixelChar(glyph: .codeArts, isAnimating: false)
                case .workBuddy:
                    GlyphPixelChar(glyph: .workBuddy, isAnimating: false)
                case .duMate:
                    GlyphPixelChar(glyph: .duMate, isAnimating: false)
                case .zcode:
                    GlyphPixelChar(glyph: .zcode, isAnimating: false)
                case .qoder:
                    GlyphPixelChar(glyph: .qoder, isAnimating: false)
                }
            }
            .scaleEffect(0.9)
            .opacity(isAvailable ? 1.0 : 0.35)

            if isAvailable && showUsageInline {
                VStack(alignment: .leading, spacing: 1) {
                    if let p5h = primary {
                        Text("5h \(p5h)%")
                            .font(.system(size: 8, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.6))
                    }
                    if let pW = secondary {
                        Text(" W \(pW)%")
                            .font(.system(size: 8, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.35))
                    }
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isHovering ? Color.white.opacity(0.15) : Color.clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 7))
        .onHover { hovering in
            handleUsageHover(type: type, hovering: hovering, source: .icon)
        }
    }

    private enum UsageHoverSource { case icon, popover }

    private func handleUsageHover(type: AgentType, hovering: Bool, source: UsageHoverSource) {
        if hovering {
            usagePopoverShowTimer?.invalidate()
            usagePopoverDismissTimer?.invalidate()
            if source == .icon {
                usageManager.refreshIfStale()
                usagePopoverShowTimer = Timer.scheduledTimer(
                    withTimeInterval: usagePopoverShowDelay, repeats: false
                ) { _ in
                    DispatchQueue.main.async {
                        hoveredUsageButton = type
                    }
                }
            } else {
                usagePopoverShowTimer = nil
                hoveredUsageButton = type
            }
        } else {
            // Defer dismissal a tick so the cursor can travel between
            // the icon and the popover without flicker. If a hover
            // begins on the other element before the timer fires, the
            // hovering branch above invalidates it.
            usagePopoverShowTimer?.invalidate()
            usagePopoverShowTimer = nil
            usagePopoverDismissTimer?.invalidate()
            usagePopoverDismissTimer = Timer.scheduledTimer(
                withTimeInterval: 0.25, repeats: false
            ) { _ in
                DispatchQueue.main.async {
                    hoveredUsageButton = nil
                }
            }
        }
    }

    @ViewBuilder
    private func usagePopover(for type: AgentType, usage: UsageInfo?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // Header row
            HStack(spacing: 6) {
                Image(systemName: "speedometer")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
                Text("Rate limits remaining")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
            }

            if let usage = usage {
                rateLimitRow(label: "5h",
                             percentUsed: usage.primaryPercentUsed,
                             resetsAt: usage.primaryResetsAt,
                             windowMinutes: usage.primaryWindowMinutes,
                             style: .time)
                rateLimitRow(label: "Weekly",
                             percentUsed: usage.secondaryPercentUsed,
                             resetsAt: usage.secondaryResetsAt,
                             windowMinutes: usage.secondaryWindowMinutes,
                             style: .date)
            } else {
                Text(type == .claudeCode
                     ? "No usage data yet"
                     : "No active session yet")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.55))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 240, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(red: 0.10, green: 0.10, blue: 0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.white.opacity(0.16), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
    }

    @ViewBuilder
    private var refreshControl: some View {
        if usageManager.isRefreshing {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.mini)
                .colorInvert()
                .colorMultiply(.white)
                .frame(width: 16, height: 16)
        } else {
            Button {
                Task { await usageManager.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white.opacity(0.7))
                    .frame(width: 18, height: 18)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.white.opacity(0.08))
                    )
            }
            .buttonStyle(.plain)
        }
    }

    private enum ResetStyle { case time, date }

    @ViewBuilder
    private func rateLimitRow(
        label: String,
        percentUsed: Double?,
        resetsAt: Date?,
        windowMinutes: Int?,
        style: ResetStyle
    ) -> some View {
        // Effective state: if the snapshot's resetsAt is already in the
        // past, the window has rolled over since the last token_count
        // event was written (Codex only writes a new event on the next
        // API call). Treat as fully reset and project the next reset
        // time forward by `windowMinutes`.
        let now = Date()
        let isPastReset: Bool = {
            guard let resets = resetsAt else { return false }
            return resets <= now
        }()
        let effectiveRemaining: Int? = {
            guard let p = percentUsed else { return nil }
            return isPastReset ? 100 : max(0, 100 - Int(p.rounded()))
        }()
        let effectiveReset: Date? = {
            guard let resets = resetsAt else { return nil }
            if !isPastReset { return resets }
            // Project forward by full window cycles until > now.
            guard let wm = windowMinutes, wm > 0 else { return resets }
            let step = TimeInterval(wm * 60)
            var next = resets
            while next <= now { next.addTimeInterval(step) }
            return next
        }()

        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white.opacity(0.92))
            Spacer(minLength: 8)
            if let r = effectiveRemaining {
                Text("\(r)%")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.7))
            } else {
                Text("—")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.4))
            }
            if let resets = effectiveReset {
                Text(formatResetTimestamp(resets, style: style))
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.7))
                    .frame(minWidth: 56, alignment: .trailing)
            }
        }
    }

    private func aggregatedUsage(for type: AgentType) -> UsageInfo? {
        switch type {
        case .claudeCode: return usageManager.claudeUsage
        case .codex:      return usageManager.codexUsage
        case .codebuddy:  return nil
        case .trae:       return nil   // no usage source for Trae
        case .codeArts:   return nil   // no usage source for CodeArts
        case .workBuddy:  return nil   // no usage source for WorkBuddy
        case .duMate:     return nil   // no usage source for DuMate
        case .zcode:      return nil   // no usage source for ZCode
        case .qoder:      return nil   // no usage source for Qoder
        }
    }

    private func usagePopoverLeadingOffset(for type: AgentType) -> CGFloat {
        switch type {
        case .claudeCode:
            return 0
        case .codex:
            return usageButtonSize.width + usageButtonSpacing
        case .codebuddy:
            // No usage source for CodeBuddy, so no button is rendered.
            return 0
        case .trae:
            // Same: Trae exposes no usage data.
            return 0
        case .codeArts:
            // Same: CodeArts exposes no usage data.
            return 0
        case .workBuddy:
            // Same: WorkBuddy exposes no usage data.
            return 0
        case .duMate:
            // Same: DuMate exposes no usage data.
            return 0
        case .zcode:
            // Same: ZCode exposes no usage data.
            return 0
        case .qoder:
            // Same: Qoder exposes no usage data.
            return 0
        }
    }

    private func formatResetTimestamp(_ date: Date, style: ResetStyle) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        switch style {
        case .time:
            f.dateFormat = "h:mm a"  // 9:30 PM
        case .date:
            f.dateFormat = "MMM d"   // Apr 10
        }
        return f.string(from: date)
    }

    private var topReservedSpace: CGFloat {
        // Reserve the menu-bar / safe-area strip at the top so the first
        // card clears the camera cutout on notch Macs and the menu-bar
        // area on non-notch Macs. The icon row sits in this same band,
        // off to the sides of the cutout, so no extra space is needed
        // for it on either screen type.
        return max(0, viewModel.topInset - 8)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Text("🏝")
                .font(.system(size: 32))
            Text("No active agents")
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundColor(.gray)
            Text("Start an agent\nto see sessions here")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.gray.opacity(0.6))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }
}

// MARK: - Expanded Sizing View
//
// Mirrors `IslandView.expandedContentBody` *without* the ScrollView so
// `NSHostingView.fittingSize` can report the natural content height.
// `NotchWindow.animateWindowResize` measures this view to decide the
// expanded panel height (then caps at 0.7 * screen). The visible UI uses
// a ScrollView so when the natural height exceeds the cap, content
// scrolls instead of being pushed off the top edge.
//
// Keep this in sync with the visible layout's vertical contributors:
// `Spacer(topReservedSpace)` + orphan banners + (empty state | session
// cards) + `padding(12)`. Horizontal padding is handled by
// `IslandView.inset`; the bottom inset is added by the caller.
// MARK: - NSScrollView Knob-Style Configurator
//
// SwiftUI's overlay-style scroll indicators are nearly invisible on a
// solid-black background because macOS defaults to a dark knob. This
// NSViewRepresentable walks up to the enclosing NSScrollView and sets
// `scrollerKnobStyle = .light` so the scrollbar renders white. It also
// shows/hides the scroller based on hover state.


struct ExpandedSizingView: View {
    let sessions: [AgentSession]
    let orphans: [PermissionRequest]
    let pendingPermissionsCount: Int
    let pendingAsksCount: Int
    let topReservedSpace: CGFloat
    let selectedPendingTabId: String?
    @ObservedObject var viewModel: NotchWindowViewModel
    let agentManager: AgentManager

    var body: some View {
        let tabs = pendingTabItems(
            permissions: viewModel.pendingPermissions,
            asks: viewModel.pendingAsks,
            sessions: sessions
        )
        let selectedId = selectedPendingTabId ?? tabs.first?.id ?? ""
        let tabbedSessions = Set(tabs.map(\.sessionId))
        return VStack(spacing: 4) {
            Spacer().frame(height: topReservedSpace + IslandView.extraTopClearance)

            if tabs.count >= 2 {
                // Mirrors the visible queue mode exactly — same strip, same card,
                // same exclusions. Any divergence shows up as a clipped card.
                PendingTabStrip(items: tabs, selectedId: selectedId, onSelect: { _ in })
                    .padding(.bottom, 2)

                if let tab = tabs.first(where: { $0.id == selectedId }) {
                    PendingTabCard(
                        tab: tab,
                        sessions: sessions,
                        viewModel: viewModel,
                        agentManager: agentManager,
                        interactive: false
                    )
                }

                ForEach(sessions.filter { !tabbedSessions.contains($0.id) }) { session in
                    SessionCard(session: session, viewModel: viewModel, agentManager: agentManager)
                }
            } else {
                ForEach(orphans) { req in
                    PermissionBannerView(
                        request: req,
                        onAllow: { },
                        onAllowAlways: { },
                        onDeny: { }
                    )
                }
                if sessions.isEmpty && pendingPermissionsCount == 0 && pendingAsksCount == 0 {
                    VStack(spacing: 12) {
                        Text("🏝").font(.system(size: 32))
                        Text("No active agents")
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                        Text("Start an agent\nto see sessions here")
                            .font(.system(size: 11, design: .monospaced))
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else {
                    ForEach(sessions) { session in
                        SessionCard(session: session, viewModel: viewModel, agentManager: agentManager)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .top)
    }
}

// MARK: - Session Card (with hover effect)

struct SessionCard: View {
    @ObservedObject var session: AgentSession
    @ObservedObject var viewModel: NotchWindowViewModel
    @ObservedObject var agentManager: AgentManager
    @State private var isHovered = false

    private var hasAsk: Bool {
        viewModel.pendingAsks.contains { $0.sessionId == session.id } || (session.status == .waiting && session.askQuestion != nil)
    }

    private var pendingPermission: PermissionRequest? {
        viewModel.pendingPermissions.first { $0.sessionId == session.id }
    }

    private var hasAttentionCard: Bool {
        hasAsk || pendingPermission != nil
    }

    // MARK: Card surface — `docs/design-spec.md` §2
    //
    // A solid fill plus a bottom colour wash. The wash is an explicit RGB with
    // opacity, never white-at-low-alpha over black: the compositor eats that
    // (AGENTS.md §7.1 item 7). Colour carries the state, so the card never
    // needs a tinted background.
    private let cardCorner: CGFloat = 20
    private let cardFill = Color(red: 0.078, green: 0.082, blue: 0.094)         // #141518
    private let cardFillHovered = Color(red: 0.102, green: 0.106, blue: 0.125)  // #1A1B20

    private var cardGlow: Color {
        switch session.status {
        case .waiting:              return Color(red: 0.96, green: 0.65, blue: 0.14).opacity(0.42)
        case .running:              return Color(red: 0.13, green: 0.83, blue: 0.93).opacity(0.38)
        case .justFinished, .done:  return Color(red: 0.20, green: 0.83, blue: 0.60).opacity(0.50)
        case .error:                return Color(red: 0.96, green: 0.31, blue: 0.37).opacity(0.55)
        case .idle:                 return Color.white.opacity(0.08)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                session.jumpToTerminal()
                if session.status.isRecentlyFinished {
                    agentManager.acknowledgeRecentCompletion(sessionId: session.id)
                }
                viewModel.collapse()
            } label: {
                AgentRowView(
                    session: session,
                    hasAskCard: hasAttentionCard,
                    hasPendingPermission: pendingPermission != nil,
                    hasPendingAsk: hasAsk
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(PassthroughButtonStyle())

            if let perm = pendingPermission {
                PermissionBannerView(
                    request: perm,
                    onAllow: { viewModel.allowPermission(perm.id) },
                    onAllowAlways: { viewModel.allowPermissionAlways(perm.id) },
                    onAllowAutoMode: { viewModel.allowPermissionAutoMode(perm.id) },
                    onDeny: { viewModel.denyPermission(perm.id) },
                    onCancel: { viewModel.cancelPermission(perm.id) }
                )
            } else if let hookAsk = viewModel.pendingAsks.first(where: { $0.sessionId == session.id }) {
                if hookAsk.readOnly {
                    // Seeded but not answerable: the CLI owns the answer, we only
                    // mirror the question and take the user there.
                    AskCardSwiftUI(
                        question: hookAsk.question,
                        options: hookAsk.options,
                        onSelect: { _ in },
                        showTerminalHint: true,
                        // Name the platform, not "the terminal" — a GUI agent's
                        // answer lives in its own app (same wording as the
                        // polled branch below).
                        terminalHint: "Answer in \(session.agentType.displayName) — this agent cannot take answers from Coder Island",
                        userMessage: session.lastUserMessage,
                        multiSelect: hookAsk.multiSelect,
                        onOpenTerminal: { session.jumpToTerminal() }
                    )
                } else {
                    AskCardSwiftUI(
                        question: hookAsk.question,
                        options: hookAsk.options,
                        onSelect: { label in viewModel.answerAsk(hookAsk.id, answer: label) },
                        userMessage: session.lastUserMessage,
                        onCancel: { viewModel.cancelAsk(hookAsk.id) },
                        multiSelect: hookAsk.multiSelect
                    )
                }
            } else if session.status == .waiting && session.askQuestion != nil {
                // Polled agents (Trae, WorkBuddy) have no terminal to answer in:
                // the GUI owns the answer, so the whole card is the jump action
                // and the hint names the app instead of "terminal".
                AskCardSwiftUI(
                    question: session.askQuestion ?? "",
                    options: session.askOptions ?? [],
                    onSelect: { _ in },
                    showTerminalHint: true,
                    terminalHint: "Answer in \(session.agentType.displayName) — this agent cannot take answers from Coder Island",
                    userMessage: session.lastUserMessage,
                    onOpenTerminal: { session.jumpToTerminal() }
                )
            }
        }
        .background(
            RoundedRectangle(cornerRadius: cardCorner)
                .fill(isHovered ? cardFillHovered : cardFill)
                .overlay(
                    RoundedRectangle(cornerRadius: cardCorner)
                        .fill(RadialGradient(
                            gradient: Gradient(colors: [cardGlow, cardGlow.opacity(0)]),
                            center: UnitPoint(x: 0.5, y: 1.3),
                            startRadius: 0,
                            endRadius: 280
                        ))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: cardCorner)
                .stroke(Color.white.opacity(0.035), lineWidth: 1)
        )
        .onHover { isHovered = $0 }
        .retiringCard(isRetiring)
    }

    /// True while the request this card shows just ended without an answer.
    private var isRetiring: Bool {
        if let perm = pendingPermission, viewModel.retiringRequestIds.contains(perm.id) {
            return true
        }
        if let ask = viewModel.pendingAsks.first(where: { $0.sessionId == session.id }) {
            return viewModel.retiringRequestIds.contains(ask.id)
        }
        return false
    }
}

/// Dim the card and label it for the beat between "retired" and "gone" (SRS 6.3).
/// Answering a card still removes it immediately — this marks the endings the
/// user did not cause, where a silent disappearance looks like a failed click.
private struct RetiringCardModifier: ViewModifier {
    let isRetiring: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isRetiring ? 0.45 : 1)
            .overlay(alignment: .topTrailing) {
                if isRetiring {
                    Text("Closed")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.9))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color(red: 0.22, green: 0.22, blue: 0.24)))
                        .padding(8)
                }
            }
            .animation(.easeOut(duration: 0.15), value: isRetiring)
            .allowsHitTesting(!isRetiring)
    }
}

extension View {
    func retiringCard(_ isRetiring: Bool) -> some View {
        modifier(RetiringCardModifier(isRetiring: isRetiring))
    }
}

// MARK: - Pending Tabs (queue tab strip)
/// One entry in the queue tab strip.
///
/// Permission requests and ask requests are different types with different
/// fields, but the strip only needs to answer "which session, which platform,
/// what do I call it" — so both collapse into this shape.
struct PendingTabItem: Identifiable {
    enum Kind { case permission, ask }
    let id: String
    let kind: Kind
    let sessionId: String
    let agentType: AgentType
    let title: String
}

/// Builds the ordered tab list.
///
/// Order is arrival order: both `pendingPermissions` and `pendingAsks` are
/// append-only arrays, so preserving their order means appending and answering
/// behaves like a FIFO queue. Permissions come before asks because there is no
/// cross-array timestamp to sort by (`createdAt` never leaves HookServer).
///
/// Title resolution: the session's `taskName` is authoritative (it is the same
/// string the session row shows). Permission requests can fall back to the last
/// path component of `cwd`; ask requests carry no directory at all, so they fall
/// back to a fixed label — see the Q7 decision.
func pendingTabItems(
    permissions: [PermissionRequest],
    asks: [AskRequest],
    sessions: [AgentSession]
) -> [PendingTabItem] {
    var sessionsById: [String: AgentSession] = [:]
    for session in sessions where sessionsById[session.id] == nil {
        sessionsById[session.id] = session
    }

    var items: [PendingTabItem] = []
    items.reserveCapacity(permissions.count + asks.count)

    for request in permissions {
        let session = sessionsById[request.sessionId]
        let fallback: String
        if request.cwd.isEmpty {
            fallback = "\(request.agentDisplayName) · \(request.toolName)"
        } else {
            fallback = (request.cwd as NSString).lastPathComponent
        }
        items.append(PendingTabItem(
            id: request.id,
            kind: .permission,
            sessionId: request.sessionId,
            agentType: session?.agentType ?? (request.origin == .codebuddy ? .codebuddy : .claudeCode),
            title: session?.taskName ?? fallback
        ))
    }

    for ask in asks {
        let session = sessionsById[ask.sessionId]
        items.append(PendingTabItem(
            id: ask.id,
            kind: .ask,
            sessionId: ask.sessionId,
            agentType: session?.agentType ?? .claudeCode,
            title: session?.taskName ?? "Question"
        ))
    }

    return items
}

/// The card for one queue tab.
///
/// Shared by the live panel (`interactive: true`) and `ExpandedSizingView`
/// (`interactive: false`) so the two can never drift in height — the window is
/// sized from the mirror, so a mismatch would clip the card on screen.
struct PendingTabCard: View {
    let tab: PendingTabItem
    let sessions: [AgentSession]
    @ObservedObject var viewModel: NotchWindowViewModel
    @ObservedObject var agentManager: AgentManager
    let interactive: Bool

    var body: some View {
        Group {
            if let session = sessions.first(where: { $0.id == tab.sessionId }) {
                SessionCard(session: session, viewModel: viewModel, agentManager: agentManager)
            } else if let perm = viewModel.pendingPermissions.first(where: { $0.id == tab.id }) {
                PermissionBannerView(
                    request: perm,
                    onAllow: { if interactive { viewModel.allowPermission(perm.id) } },
                    onAllowAlways: { if interactive { viewModel.allowPermissionAlways(perm.id) } },
                    onDeny: { if interactive { viewModel.denyPermission(perm.id) } },
                    onCancel: cancelAction(perm.id)
                )
            } else if let ask = viewModel.pendingAsks.first(where: { $0.id == tab.id }) {
                if ask.readOnly {
                    // Orphan cards have no row to name, so degrade to the
                    // generic wording instead of guessing a platform.
                    let agentName = sessions.first(where: { $0.id == ask.sessionId })?
                        .agentType.displayName
                    AskCardSwiftUI(
                        question: ask.question,
                        options: ask.options,
                        onSelect: { _ in },
                        showTerminalHint: true,
                        terminalHint: agentName.map {
                            "Answer in \($0) — this agent cannot take answers from Coder Island"
                        } ?? "Answer in the terminal — this agent cannot take answers from Coder Island",
                        multiSelect: ask.multiSelect,
                        onOpenTerminal: {
                            if interactive {
                                sessions.first(where: { $0.id == ask.sessionId })?.jumpToTerminal()
                            }
                        }
                    )
                } else {
                    AskCardSwiftUI(
                        question: ask.question,
                        options: ask.options,
                        onSelect: { label in if interactive { viewModel.answerAsk(ask.id, answer: label) } },
                        onCancel: cancelAskAction(ask.id),
                        multiSelect: ask.multiSelect
                    )
                }
            }
        }
        .retiringCard(viewModel.retiringRequestIds.contains(tab.id))
    }

    private func cancelAction(_ id: String) -> (() -> Void)? {
        interactive ? { viewModel.cancelPermission(id) } : nil
    }

    private func cancelAskAction(_ id: String) -> (() -> Void)? {
        interactive ? { viewModel.cancelAsk(id) } : nil
    }
}

/// The queue tab strip itself.
///
/// Width is content-sized with a 88–176 clamp rather than a fixed slot: project
/// names vary in length and a fixed slot leaves short names looking like empty
/// cells. Overflow relies on the enclosing horizontal ScrollView, which is the
/// native trackpad gesture on macOS — no custom gesture recognizer.
///
/// The selected fill is an explicit RGB value on purpose. macOS 15's compositor
/// rasterises low-alpha white over black to fully transparent at this size, which
/// is why `TagBadge` also hard-codes `Color(red: 0.19, ...)` instead of
/// `Color.white.opacity(0.08)` (see TagBadge.swift).
struct PendingTabStrip: View {
    let items: [PendingTabItem]
    let selectedId: String?
    let onSelect: (String) -> Void

    private static let selectedFill = Color(red: 0.19, green: 0.19, blue: 0.21)

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(items) { item in
                    Button {
                        onSelect(item.id)
                    } label: {
                        tabLabel(for: item)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 32)
    }

    private func tabLabel(for item: PendingTabItem) -> some View {
        let isSelected = item.id == selectedId
        return HStack(spacing: 6) {
            sprite(item.agentType)

            Text(displayTitle(item.title))
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected ? .white : Color.white.opacity(0.55))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .frame(minWidth: 88, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Self.selectedFill : Color.clear)
        )
        .contentShape(Rectangle())
    }

    /// Titles are truncated here rather than by a `frame(maxWidth:)` on the
    /// `Text`. Inside a horizontal ScrollView a flexible max width resolves to
    /// that maximum, so every tab would render at 176pt — measured in the real
    /// panel: a 6-character project name filled the same width as a 20-character
    /// one, and four tabs already overflowed.
    private func displayTitle(_ title: String) -> String {
        title.count > 16 ? String(title.prefix(16)) + "…" : title
    }

    /// Reuses the platform sprites from `AgentRowView` — they are already
    /// non-private and sized for a 16pt slot, so no new icon set is needed.
    @ViewBuilder
    private func sprite(_ type: AgentType) -> some View {
        Group {
            switch type {
            case .claudeCode:
                ClaudePixelChar(isAnimating: false)
            case .codex:
                CodexPixelChar(isAnimating: false)
            case .codebuddy:
                CodeBuddyPixelChar(isAnimating: false)
            case .trae:
                GlyphPixelChar(glyph: .trae, isAnimating: false)
            case .codeArts:
                GlyphPixelChar(glyph: .codeArts, isAnimating: false)
            case .workBuddy:
                GlyphPixelChar(glyph: .workBuddy, isAnimating: false)
            case .duMate:
                GlyphPixelChar(glyph: .duMate, isAnimating: false)
            case .zcode:
                GlyphPixelChar(glyph: .zcode, isAnimating: false)
            case .qoder:
                GlyphPixelChar(glyph: .qoder, isAnimating: false)
            }
        }
        .scaleEffect(0.8)
        .frame(width: 13, height: 13)
    }
}

// MARK: - Notch Shape

/// Notch shape with concave top corners extending OUTSIDE the rect
/// (connecting to the screen edge) and rounded bottom corners inside.
/// Both radii are animatable for smooth expand/collapse transitions.
struct NotchShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat

    init(topCornerRadius: CGFloat = 10, bottomCornerRadius: CGFloat = 14) {
        self.topCornerRadius = topCornerRadius
        self.bottomCornerRadius = bottomCornerRadius
    }

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let tr = topCornerRadius
        let br = bottomCornerRadius

        // Start at top-left, OUTSIDE the rect for concave connection
        path.move(to: CGPoint(x: rect.minX - tr, y: rect.minY))

        // Top-left concave corner (curves inward from screen edge)
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.minY + tr),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )

        // Left side down
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - br))

        // Bottom-left rounded corner
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + br, y: rect.maxY),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )

        // Bottom edge
        path.addLine(to: CGPoint(x: rect.maxX - br, y: rect.maxY))

        // Bottom-right rounded corner
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.maxY - br),
            control: CGPoint(x: rect.maxX, y: rect.maxY)
        )

        // Right side up
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + tr))

        // Top-right concave corner (extends OUTSIDE the rect)
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX + tr, y: rect.minY),
            control: CGPoint(x: rect.maxX, y: rect.minY)
        )

        path.closeSubpath()
        return path
    }
}

/// A transparent button style that renders its label as-is without any
/// default button chrome. Unlike `onTapGesture`, a `Button` correctly
/// receives the first mouse-down in a `nonactivatingPanel` (NSPanel)
/// even when the app is not focused.
struct PassthroughButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// Compact-bar sprite + status indicator for a single session.
/// Extracted so `@ObservedObject` can subscribe to the AgentSession's
/// @Published properties (status, etc.). Previously rendered inline in
/// NotchView.compactContent, which only observes `agentManager` — array
/// mutations re-render, but AgentSession property mutations (e.g. the
/// Stop hook flipping .running → .justFinished) do not, leaving the
/// comet trail painted until some other parent state happened to change.
struct CompactSpriteAndIndicator: View {
    @ObservedObject var session: AgentSession
    let hasPendingPermission: Bool
    var hasPendingAsk: Bool = false

    var body: some View {
        let needsAttention = hasPendingPermission || hasPendingAsk
        let isActive = session.status == .running
            || session.status == .waiting
            || needsAttention
        let waitingColor: Color? = (session.status == .waiting || needsAttention)
            ? .orange
            : nil

        // Mirror the AgentRowView spacing rule: running's CometTrail
        // reads as attached to the sprite (flush), every other glyph
        // (! ? cursor blink) gets a small breathing gap so it doesn't
        // fuse into the character.
        let indicatorPad: CGFloat = (session.status == .running && !needsAttention) ? 0 : 3
        // Sprite pulses in sync with the indicator for waiting/permission
        // so the "look at me" signal reads at a glance.
        let spritePulse = needsAttention || session.status == .waiting
        HStack(spacing: 0) {
            ZStack {
                switch session.agentType {
                case .claudeCode:
                    ClaudePixelChar(isAnimating: isActive, colorOverride: waitingColor)
                case .codex:
                    CodexPixelChar(isAnimating: isActive, colorOverride: waitingColor)
                case .codebuddy:
                    CodeBuddyPixelChar(isAnimating: isActive, colorOverride: waitingColor)
                case .trae:
                    GlyphPixelChar(glyph: .trae, isAnimating: isActive, colorOverride: waitingColor)
                case .codeArts:
                    GlyphPixelChar(glyph: .codeArts, isAnimating: isActive, colorOverride: waitingColor)
                case .workBuddy:
                    GlyphPixelChar(glyph: .workBuddy, isAnimating: isActive, colorOverride: waitingColor)
                case .duMate:
                    GlyphPixelChar(glyph: .duMate, isAnimating: isActive, colorOverride: waitingColor)
                case .zcode:
                    GlyphPixelChar(glyph: .zcode, isAnimating: isActive, colorOverride: waitingColor)
                case .qoder:
                    GlyphPixelChar(glyph: .qoder, isAnimating: isActive, colorOverride: waitingColor)
                }
                // Compact bar takes every sound event (no sessionId
                // filter) since whichever session fires we want the
                // burst to show on the visible sprite.
                PixelEffectOverlay()
            }
            .pulsingOpacity(enabled: spritePulse)

            // Show the status indicator for all states — idle/finished
            // now renders the ▌▌ cursor blink (tinted with the agent's
            // idle color) so the compact bar still signals "agent here,
            // resting" instead of looking empty next to the sprite.
            // Pass isDimmed so the idle/finished cursor blinks and
            // dims, matching the expanded-row behavior.
            let dimmed = session.status.isDimmedInUI && !needsAttention
            SessionStatusIndicator(
                session: session,
                hasPendingPermission: hasPendingPermission,
                hasPendingAsk: hasPendingAsk,
                isDimmed: dimmed
            )
            .padding(.leading, indicatorPad)
        }
    }
}

extension NotchWindowViewModel {
    /// The permission card's corner ×: drop the card and hand the decision back
    /// to the CLI's own prompt by replying "no decision".
    ///
    /// Deliberately lives here instead of `NotchWindow.swift` — that file is a
    /// red line (the window layer is not to be modified).
    func cancelPermission(_ id: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let fallback = self.pendingSelectionFallback()
            withAnimation(Self.expandAnimation) {
                self.pendingPermissions.removeAll { $0.id == id }
            }
            HookServer.shared.cancelPermission(requestId: id)
            self.reconcileSelection(preferredFallback: fallback)
            self.onStateChange?(self.isExpanded)
        }
    }
}
