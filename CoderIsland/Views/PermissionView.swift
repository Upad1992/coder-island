import SwiftUI

/// Permission card shown inline inside a SessionCard, mirroring AskCardSwiftUI.
/// Three affordances: Allow once, Allow + don't ask again, Deny — plus a corner
/// dismiss that hands the decision back to the CLI's own terminal prompt.
///
/// There is deliberately no "tell it what to do instead" box: neither Claude nor
/// CodeBuddy treats a denial reason as an instruction, so the field only invited
/// people to write text that got read as an error. Reasons are written in the
/// agent's own terminal after jumping back.
struct PermissionBannerView: View {
    let request: PermissionRequest
    let onAllow: () -> Void
    let onAllowAlways: () -> Void
    /// Allow this call and hand the rest of the session to auto mode's
    /// classifier. Only offered where the platform honours `setMode`.
    var onAllowAutoMode: (() -> Void)? = nil
    /// Plain denial.
    let onDeny: () -> Void
    /// Dismiss here without deciding; the CLI falls back to its own prompt.
    var onCancel: (() -> Void)? = nil

    private let orangeColor = Color.orange
    private let optBg = Color(red: 0.32, green: 0.22, blue: 0.08)

    private var titleLine: String {
        questionTitle(toolName: request.toolName)
    }

    private var bodyLine: String {
        // Primary content line — full URL / command / path, not truncated.
        primaryInput(toolName: request.toolName, input: request.toolInput)
            ?? request.description
    }

    private var subLine: String? {
        subText(toolName: request.toolName, input: request.toolInput)
    }

    private var allowAlwaysLabel: String {
        if let hint = request.allowSuggestion?.displayHint, !hint.isEmpty {
            return "Yes, and don't ask again for \(hint)"
        }
        return "Yes, and don't ask again for \(request.toolName)"
    }

    /// The middle row only appears when we both have a rule to persist *and*
    /// the platform actually honours it — see `PermissionRequest.canPersistRule`.
    private var showsAllowAlwaysRow: Bool {
        request.allowSuggestion != nil && request.canPersistRule
    }

    private var showsAutoModeRow: Bool {
        onAllowAutoMode != nil && request.canSwitchToAutoMode
    }

    /// Deny is numbered last, and the optional rows above it come and go.
    private var denyRowIndex: Int {
        var index = 1                                   // "Yes"
        if showsAllowAlwaysRow { index += 1 }
        if showsAutoModeRow { index += 1 }
        return index
    }

    /// False when the platform's "approve in place" switch is off. The card
    /// still shows what is being asked — it just doesn't offer buttons that
    /// cannot send a decision back.
    private var canApprove: Bool {
        AgentCapabilitySettings.isEnabled(.approve, for: request.origin.agentType)
    }

    /// The corner × means different things on the two platforms, so one tooltip
    /// cannot be right for both (SRS 6.4, measured 2026-10-21). Claude's own
    /// prompt is already on screen next to our card, so the × only removes our
    /// copy; CodeBuddy's dialog appears only after we decline to decide.
    private var dismissHelp: String {
        switch request.origin {
        case .codebuddy:
            return "Close this card — the prompt then appears in the terminal"
        case .codeArts:
            // The plugin is blocked on us; dropping the card without deciding
            // means it keeps waiting until its own timeout, then CodeArts
            // shows its prompt.
            return "Close this card — CodeArts asks again once the wait ends"
        case .claude:
            return "Hide this card — the same prompt is still open in the terminal"
        case .zcode:
            // ZCode cards are read-only notices: the prompt it is about is
            // already open in the app, so removing the card changes nothing
            // there. Answered requests retire on their own via PostToolUse.
            return "Close this card — ZCode's own prompt stays open in the app"
        case .qoder:
            // Qoder's PermissionRequest hook blocks until something answers it;
            // dropping our card just moves the question back into the GUI's own
            // chat, same shape as CodeBuddy (its dialog appears only after we
            // decline to decide).
            return "Close this card — Qoder then shows its own prompt in the chat"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header line with tool tag
            HStack(spacing: 6) {
                Circle()
                    .fill(orangeColor)
                    .frame(width: 7, height: 7)
                Text("Permission Request")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(orangeColor)
                Spacer()
                TagBadge(text: request.toolName)
                if let onCancel {
                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.gray)
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help(dismissHelp)
                }
            }

            // Claude Code-style body: tool title → primary content → description
            VStack(alignment: .leading, spacing: 4) {
                Text(titleLine)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                Text(bodyLine)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let sub = subLine {
                    Text(sub)
                        .font(.system(size: 11))
                        .foregroundColor(.gray)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Numbered option rows (matches AskCardSwiftUI styling). The auto
            // mode row only exists where the CLI applies `setMode`; a row that
            // cannot take effect would read as a broken button.
            if canApprove {
                VStack(spacing: 6) {
                    PermissionOptionRow(index: 0, label: "Yes", tint: orangeColor, bg: optBg, action: onAllow)
                    if showsAllowAlwaysRow {
                        PermissionOptionRow(index: 1, label: allowAlwaysLabel, tint: orangeColor, bg: optBg, action: onAllowAlways)
                    }
                    if let onAllowAutoMode, showsAutoModeRow {
                        PermissionOptionRow(
                            index: showsAllowAlwaysRow ? 2 : 1,
                            label: "Yes, and let auto mode review the rest",
                            tint: orangeColor,
                            bg: optBg,
                            action: onAllowAutoMode
                        )
                    }
                    PermissionOptionRow(
                        index: denyRowIndex,
                        label: "No",
                        tint: Color.red.opacity(0.75),
                        bg: Color(red: 0.32, green: 0.1, blue: 0.1),
                        action: onDeny
                    )
                }
            } else {
                Text("In-place approval is off for \(request.origin.agentType.displayName). Open the terminal to answer.")
                    .font(.system(size: 11))
                    .foregroundColor(.gray)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func questionTitle(toolName: String) -> String {
        let who = request.agentDisplayName
        switch toolName {
        case "WebFetch": return "Do you want to allow \(who) to fetch this content?"
        case "WebSearch": return "Do you want to allow \(who) to run this web search?"
        case "Bash": return "Do you want to allow \(who) to run this command?"
        case "Edit", "MultiEdit": return "Do you want to allow \(who) to edit this file?"
        case "Write": return "Do you want to allow \(who) to write this file?"
        case "Read": return "Do you want to allow \(who) to read this file?"
        case "NotebookEdit": return "Do you want to allow \(who) to edit this notebook?"
        case "Glob": return "Do you want to allow \(who) to run this glob?"
        case "Grep": return "Do you want to allow \(who) to run this grep?"
        case "Task": return "Do you want to allow \(who) to launch this subagent?"
        default: return "Do you want to allow \(who) to use \(toolName)?"
        }
    }

    private func primaryInput(toolName: String, input: [String: Any]) -> String? {
        switch toolName {
        case "WebFetch": return input["url"] as? String
        case "WebSearch": return input["query"] as? String
        case "Bash": return (input["command"] as? String).map { "$ \($0)" }
        case "Edit", "MultiEdit", "Write", "Read": return input["file_path"] as? String
        case "NotebookEdit": return input["notebook_path"] as? String
        case "Glob": return input["pattern"] as? String
        case "Grep":
            let pattern = input["pattern"] as? String ?? ""
            let path = input["path"] as? String ?? ""
            return path.isEmpty ? pattern : "\(pattern)  in  \(path)"
        case "Task": return input["description"] as? String
        default: return nil
        }
    }

    private func subText(toolName: String, input: [String: Any]) -> String? {
        switch toolName {
        case "WebFetch":
            if let url = input["url"] as? String,
               let host = URL(string: url)?.host {
                let prompt = (input["prompt"] as? String) ?? ""
                return prompt.isEmpty
                    ? "Claude wants to fetch content from \(host)"
                    : "Claude wants to fetch content from \(host) — \(prompt)"
            }
            return input["prompt"] as? String
        case "Bash":
            return input["description"] as? String
        case "Task":
            return input["prompt"] as? String
        default: return nil
        }
    }
}

private struct PermissionOptionRow: View {
    let index: Int
    let label: String
    let tint: Color
    let bg: Color
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.3))
                        .frame(width: 26, height: 26)
                    Text("\(index + 1)")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(tint)
                }

                Text(label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Capsule()
                    .fill(isHovered ? bg.opacity(1) : bg.opacity(0.7))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Pure SwiftUI Ask Card (used by both hook and JSONL)

struct AskCardSwiftUI: View {
    let question: String
    let options: [(label: String, description: String)]
    let onSelect: (String) -> Void
    var showTerminalHint: Bool = false
    /// Copy for the "you have to answer elsewhere" line. The default explains
    /// the hooks case; a read-only notice (an agent that cannot take answers
    /// from us at all) says so instead of blaming the hooks.
    var terminalHint: String = "Select in terminal — enable hooks for direct answers"
    var userMessage: String? = nil
    /// Dismiss without answering, handing the prompt back to the terminal.
    var onCancel: (() -> Void)? = nil
    /// The CLI wants several options ticked and submitted together. Rendered as
    /// toggles plus an explicit Submit, because a click no longer answers it.
    var multiSelect: Bool = false
    /// Read-only cards have no channel back to the agent, so the whole card is
    /// the way to the terminal. Without it the option rows look like buttons
    /// and a click "does nothing" — the exact complaint in SRS 6.5.
    var onOpenTerminal: (() -> Void)? = nil

    @State private var customAnswer = ""
    @State private var picked: Set<String> = []

    private let tealColor = Color(red: 0.0, green: 0.75, blue: 0.75)
    private let optBg = Color(red: 0.1, green: 0.3, blue: 0.32)

    var body: some View {
        if showTerminalHint, let onOpenTerminal {
            Button(action: onOpenTerminal) { content }
                .buttonStyle(.plain)
                .help("Open the terminal to answer there")
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Show user's message that triggered this ask
            if let msg = userMessage, !msg.isEmpty {
                Text(msg)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.gray)
                    .lineLimit(1)
                    .padding(.top, 4)
            }

            HStack(alignment: .top, spacing: 8) {
                Text(question)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                // Immediate cancel, the ESC equivalent. The reply box below
                // is always visible, so dismissing must not open it.
                if let onCancel, !showTerminalHint {
                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.gray)
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help("Cancel the question — same as pressing Esc in the terminal")
                }
            }

            VStack(spacing: 6) {
                ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                    if showTerminalHint {
                        // Nothing here can submit, so nothing here looks like it
                        // can: no number, no hover fill, no button chrome.
                        ReadOnlyOptionRow(label: option.label, desc: option.description)
                    } else {
                        SwiftUIOptionRow(
                            index: index,
                            label: option.label,
                            desc: option.description,
                            tealColor: tealColor,
                            optBg: optBg,
                            selected: multiSelect && picked.contains(option.label)
                        ) {
                            if multiSelect {
                                if picked.contains(option.label) {
                                    picked.remove(option.label)
                                } else {
                                    picked.insert(option.label)
                                }
                            } else {
                                onSelect(option.label)
                            }
                        }
                    }
                }

                if multiSelect && !showTerminalHint {
                    HStack(spacing: 6) {
                        Text(picked.isEmpty
                             ? "可多选，选完提交"
                             : "已选 \(picked.count) 项")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(.gray.opacity(0.6))

                        Spacer(minLength: 0)

                        Button(action: submitMultiSelection) {
                            Text("Submit")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(tealColor.opacity(picked.isEmpty ? 0.15 : 0.35))
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(picked.isEmpty)
                    }
                }

                // Always-visible reply box: any text is sent as the answer,
                // an empty send cancels. Replaces Claude's "Type something"
                // row, which is terminal-only UI and never in the payload.
                if !showTerminalHint {
                    HStack(spacing: 6) {
                        TextField("Message — send empty to cancel", text: $customAnswer)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.white)
                            .padding(6)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.white.opacity(0.08))
                            )
                            .onSubmit { submitCustomAnswer() }

                        Button(action: submitCustomAnswer) {
                            Text("Send")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(tealColor.opacity(0.35))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

            }

            if showTerminalHint {
                Text(terminalHint)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.gray.opacity(0.5))
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    /// Order follows the option list, not the click order, so the answer is
    /// stable no matter how the user got there. CodeBuddy joins arrays with
    /// ", " itself; sending the joined string matches its normalisation.
    private func submitMultiSelection() {
        guard !picked.isEmpty else { return }
        let selected = options.map(\.label).filter { picked.contains($0) }
        picked.removeAll()
        onSelect(selected.joined(separator: ", "))
    }

    private func submitCustomAnswer() {
        let trimmed = customAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            onCancel?()
        } else {
            customAnswer = ""
            onSelect(trimmed)
        }
    }
}

// MARK: - Read-only option row

/// One option on a card we cannot answer. Same text as a clickable row, none of
/// its affordances: no number, no hover, no button. The fill is an explicit RGB
/// because a low-alpha white over black is eaten by the compositor at this size
/// (see `PendingTabStrip.selectedFill`).
private struct ReadOnlyOptionRow: View {
    let label: String
    let desc: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white.opacity(0.7))
            if !desc.isEmpty {
                Text(desc)
                    .font(.system(size: 11))
                    .foregroundColor(.gray.opacity(0.7))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(red: 0.14, green: 0.16, blue: 0.18))
        )
    }
}

struct SwiftUIOptionRow: View {
    let index: Int
    let label: String
    let desc: String
    let tealColor: Color
    let optBg: Color
    /// Multi-select only: this row is currently ticked.
    var selected: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        // Use SwiftUI `Button` (not `.onTapGesture`) so the first click
        // lands on the button even when the Notch window is not the key
        // window — AppKit's window-activation gesture swallows the first
        // click for tap-gesture recognizers, but Button has special
        // handling. Matches PermissionOptionRow's pattern.
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(tealColor.opacity(0.3))
                        .frame(width: 26, height: 26)
                    Text("\(index + 1)")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(tealColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white)
                    if !desc.isEmpty {
                        Text(desc)
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 0)

                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(tealColor)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Capsule()
                    .fill(selected ? optBg.opacity(1) : (isHovered ? optBg.opacity(1) : optBg.opacity(0.7)))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Legacy AskBannerView (kept for compatibility)

struct AskBannerView: View {
    let request: AskRequest
    let onSubmit: (String) -> Void

    @State private var answer = ""

    private let tealColor = Color(red: 0.0, green: 0.75, blue: 0.75)
    private let optionBg = Color(red: 0.1, green: 0.3, blue: 0.32)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("🤖")
                    .font(.system(size: 12))
                Text("Question")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundColor(tealColor)
            }

            Text(request.question)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white)

            if !request.options.isEmpty {
                VStack(spacing: 8) {
                    ForEach(Array(request.options.enumerated()), id: \.offset) { index, option in
                        OptionRow(index: index, label: option.label, desc: option.description, tealColor: tealColor, optionBg: optionBg) {
                            onSubmit(option.label)
                        }
                    }
                }
            } else {
                HStack(spacing: 6) {
                    TextField("Your answer...", text: $answer)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.white)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))

                    Button(action: { onSubmit(answer) }) {
                        Text("Send")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 6).fill(tealColor.opacity(0.4)))
                    }
                    .buttonStyle(.plain)
                    .disabled(answer.isEmpty)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Clickable Option Row (NSView for reliable clicks in floating panels)

struct OptionRow: NSViewRepresentable {
    let index: Int
    let label: String
    let desc: String
    let tealColor: NSColor
    let optionBg: NSColor
    let action: () -> Void

    func makeNSView(context: Context) -> OptionButton {
        let btn = OptionButton(index: index, label: label, desc: desc, tealColor: tealColor, optionBg: optionBg)
        btn.onTap = action
        return btn
    }

    func updateNSView(_ nsView: OptionButton, context: Context) {}

    init(index: Int, label: String, desc: String = "", tealColor: Color, optionBg: Color, action: @escaping () -> Void) {
        self.index = index
        self.label = label
        self.desc = desc
        self.tealColor = NSColor(tealColor)
        self.optionBg = NSColor(optionBg)
        self.action = action
    }
}

class OptionButton: NSView {
    var onTap: (() -> Void)?
    private let index: Int
    private let label: String
    private let desc: String
    private let tealColor: NSColor
    private let optionBg: NSColor
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(index: Int, label: String, desc: String, tealColor: NSColor, optionBg: NSColor) {
        self.index = index
        self.label = label
        self.desc = desc
        self.tealColor = tealColor
        self.optionBg = optionBg
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.backgroundColor = optionBg.withAlphaComponent(0.6).cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: desc.isEmpty ? 40 : 52)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        trackingArea = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(trackingArea!)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        layer?.backgroundColor = optionBg.withAlphaComponent(0.9).cgColor
    }
    override func mouseExited(with event: NSEvent) {
        isHovered = false
        layer?.backgroundColor = optionBg.withAlphaComponent(0.6).cgColor
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) { onTap?() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // Left: number circle
        let numStr = "\(index + 1)"
        let circleSize: CGFloat = 26
        let circleY = (bounds.height - circleSize) / 2
        let circleRect = NSRect(x: 12, y: circleY, width: circleSize, height: circleSize)

        let circlePath = NSBezierPath(ovalIn: circleRect)
        tealColor.withAlphaComponent(0.3).setFill()
        circlePath.fill()

        let numAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .bold),
            .foregroundColor: tealColor
        ]
        let numSize = (numStr as NSString).size(withAttributes: numAttrs)
        (numStr as NSString).draw(at: NSPoint(
            x: circleRect.midX - numSize.width / 2,
            y: circleRect.midY - numSize.height / 2
        ), withAttributes: numAttrs)

        // Center: label + description
        let labelX: CGFloat = circleRect.maxX + 12
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white
        ]

        if desc.isEmpty {
            let labelSize = (label as NSString).size(withAttributes: labelAttrs)
            (label as NSString).draw(at: NSPoint(x: labelX, y: (bounds.height - labelSize.height) / 2), withAttributes: labelAttrs)
        } else {
            (label as NSString).draw(at: NSPoint(x: labelX, y: bounds.height - 20), withAttributes: labelAttrs)
            let descAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.gray
            ]
            (desc as NSString).draw(at: NSPoint(x: labelX, y: 8), withAttributes: descAttrs)
        }

    }
}

// MARK: - AskUserQuestion Card (from JSONL state)

struct AskQuestionCard: View {
    @ObservedObject var session: AgentSession

    private let tealColor = Color(red: 0.0, green: 0.75, blue: 0.75)
    private let optionBg = Color(red: 0.1, green: 0.3, blue: 0.32)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("🤖")
                    .font(.system(size: 12))
                Text("\(session.agentType.displayName)'s Question")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundColor(tealColor)
            }

            if let question = session.askQuestion {
                Text(question)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
            }

            if let options = session.askOptions {
                VStack(spacing: 8) {
                    ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                        OptionRow(index: index, label: option.label, desc: option.description, tealColor: tealColor, optionBg: optionBg) {
                            session.jumpToTerminal()
                        }
                    }
                }
                Text("Select in terminal — enable hooks in Settings for direct answers")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.gray.opacity(0.5))
                    .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
