import Foundation

/// Installs Claude Code hooks to communicate with Coder Island
class HookInstaller {
    static let shared = HookInstaller()

    private let hookDir: URL = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".coder-island/hooks")
    }()

    private let permissionScript = "coder-island-permission"
    /// CodeBuddy asks for the same decision shape but words a denial
    /// differently, so it gets its own launcher that tells the app which CLI
    /// is calling (`permission-cb` instead of `permission`).
    private let permissionCBScript = "coder-island-cb-permission"
    private let askScript = "coder-island-ask"
    private let eventScript = "coder-island-event"
    /// Same relay as `eventScript`, but the action it sends (`event-cb`) names
    /// the platform. CodeBuddy's `PreToolUse` is the only place a question can
    /// be seen before it is answered, and Claude relays `PreToolUse` too — the
    /// action line is what keeps the two apart without inspecting payloads.
    private let codebuddyEventScript = "coder-island-cb-event"
    /// ZCode's launchers. Its `PermissionRequest` card is read-only (the
    /// decision happens in ZCode's own dialog), so it gets a dedicated
    /// permission launcher whose action (`permission-zc`) the app answers
    /// immediately instead of holding the connection. `event-zc` is the
    /// lifecycle relay; the action line keeps ZCode's events from being read
    /// as Claude's, the same way `event-cb` works for CodeBuddy.
    private let zcodePermissionScript = "coder-island-zc-permission"
    private let zcodeEventScript = "coder-island-zc-event"
    /// Qoder's launchers (`permission-qoder` / `event-qoder`). Same wire shape
    /// as every other platform; the action name is the only thing that tells
    /// the app which agent is calling (ADR 0016).
    private let qoderPermissionScript = "coder-island-qoder-permission"
    private let qoderEventScript = "coder-island-qoder-event"
    private let statusLineScript = "coder-island-statusline"

    /// Cache directory for statusLine data (rate limits etc.)
    static let cacheDir: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".coder-island/cache")
    }()
    /// Path where the statusLine script writes Claude rate_limits JSON.
    static let claudeRateLimitsCache: URL = {
        cacheDir.appendingPathComponent("claude-rl.json")
    }()

    /// Claude Code lifecycle hook event names. The event relay script is
    /// registered under each of these keys in ~/.claude/settings.json.
    /// Keep in sync with AgentManager.applyHookEvent.
    private let eventHookNames: [String] = [
        "PreToolUse",
        "PostToolUse",
        "PostToolUseFailure",
        "UserPromptSubmit",
        "Stop",
        "StopFailure",
    ]

    /// Codex hook event names (from codex-rs/app-server-protocol HookEventName).
    /// Codex only exposes 5 events total — keys are PascalCase in the JSON
    /// hooks file (same as Claude). PreToolUse/PostToolUse currently only
    /// fire for the Bash tool inside Codex.
    private let codexEventHookNames: [String] = [
        "SessionStart",
        "UserPromptSubmit",
        "PreToolUse",
        "PostToolUse",
        "Stop",
    ]

    /// Path to Codex's hook configuration (separate from Claude Code's
    /// ~/.claude/settings.json). Codex reads this when `codex_hooks = true`
    /// is set in ~/.codex/config.toml.
    private var codexHooksFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/hooks.json")
    }

    /// CodeBuddy keeps its hooks inside the same settings file as everything
    /// else (model, permissions, plugins…), so this path must be merged into,
    /// never overwritten. Same schema as Claude Code.
    private var codebuddySettingsFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codebuddy/settings.json")
    }

    /// CodeBuddy lifecycle events we subscribe to. `PreToolUse` is deliberately
    /// absent from this list: that hook runs synchronously before *every* tool
    /// call, so mounting it broadly is the one way this app could slow the tool
    /// path down. A narrow `AskUserQuestion` matcher is the exception — it is
    /// installed through `codebuddyPreToolUseMatcher` below, with its own
    /// launcher, and it does fire with the full `tool_input` plus
    /// `tool_use_id` (measured 2026-10-21).
    static let codebuddyEventHookNames: [String] = [
        "UserPromptSubmit",
        "Stop",
        "PostToolUse",
        // Fires the moment the CLI needs the user. This is what a hand-written
        // bark script on this machine used to get the popup timing right.
        "Notification",
    ]

    /// The only tool whose `PreToolUse` we subscribe to on CodeBuddy, and the
    /// reason the exception above exists.
    static let codebuddyPreToolUseMatcher = "AskUserQuestion"

    /// ZCode lifecycle events we subscribe to (from the ZCode client's hook
    /// documentation — exactly seven events exist; `PreToolUse` is deliberately
    /// absent because it runs inline before *every* tool call and PostToolUse
    /// plus UserPromptSubmit already cover liveness). `PermissionRequest` is
    /// handled separately by `zcodePermissionScript`.
    static let zcodeEventHookNames: [String] = [
        "SessionStart",
        "UserPromptSubmit",
        "PostToolUse",
        "PostToolUseFailure",
        "Stop",
    ]

    /// ZCode keeps its hooks in its own client config, not a settings.json:
    /// `~/.zcode/cli/config.json`, under `hooks.events.<Event>`. The whole
    /// block is disabled by default — configuration-file hooks only run when
    /// `hooks.enabled` is true (no plugin hook exists to auto-enable it), so
    /// the merge below always sets that flag. Everything else in the file
    /// (plugins, mcp servers) must be preserved verbatim.
    private var zcodeConfigFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".zcode/cli/config.json")
    }

    /// Qoder lifecycle events we subscribe to (ADR 0016). Its hook system is
    /// Claude-shaped (bundled `hook-config` skill + Zod schemas in the worker
    /// runtime), so the names are Claude's. `Notification` is left out on
    /// purpose: Qoder's own idle/completion tips would only duplicate what
    /// `Stop` already gives us, and unlike Claude we have no transcript-path
    /// question fallback that needs it.
    static let qoderEventHookNames: [String] = [
        "UserPromptSubmit",
        "PreToolUse",
        "PostToolUse",
        "Stop",
        "StopFailure",
    ]

    /// Qoder keeps its hooks in the same settings file as everything else
    /// (plugins…), so this path must be merged into, never overwritten —
    /// same rule as CodeBuddy. The CN product uses `~/.qoder-cn`; the global
    /// one would be `~/.qoder` (both verified in the worker runtime).
    private var qoderSettingsFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".qoder-cn/settings.json")
    }

    private init() {}

    /// Bash snippet injected at the top of every generated hook script.
    /// Fails fast (exit 0, no-op) when a usable CoderIsland.app cannot be
    /// found. A "usable" app is one that actually ships the helper binary
    /// at Contents/Helpers/coder-island-hook — not just any bundle with
    /// the matching bundle id. This matters on dev machines (and after
    /// failed uninstalls) where multiple Coder Island.app copies can
    /// exist in Spotlight's index, some of them stale. The guard checks
    /// standard install locations first, then a cached path, then
    /// iterates all mdfind results and picks the first one whose helper
    /// is executable. On success the path is cached for next time.
    private static let appGuard = """
    # ── Coder Island app guard (fail-fast if helper is missing) ──
    _CI_HOOK="Contents/Helpers/coder-island-hook"
    _CI_APP=""
    for _CI_P in "/Applications/CoderIsland.app" "$HOME/Applications/CoderIsland.app"; do
        if [ -x "$_CI_P/$_CI_HOOK" ]; then _CI_APP="$_CI_P"; break; fi
    done
    if [ -z "$_CI_APP" ]; then
        _CI_CACHE="$HOME/.coder-island/cache/app-path"
        if [ -f "$_CI_CACHE" ]; then
            _CI_P=$(cat "$_CI_CACHE" 2>/dev/null)
            [ -n "$_CI_P" ] && [ -x "$_CI_P/$_CI_HOOK" ] && _CI_APP="$_CI_P"
        fi
    fi
    if [ -z "$_CI_APP" ]; then
        while IFS= read -r _CI_P; do
            if [ -n "$_CI_P" ] && [ -x "$_CI_P/$_CI_HOOK" ]; then
                _CI_APP="$_CI_P"
                mkdir -p "$HOME/.coder-island/cache"
                echo "$_CI_P" > "$HOME/.coder-island/cache/app-path"
                break
            fi
        done <<< "$(/usr/bin/mdfind 'kMDItemCFBundleIdentifier == "com.coderisland.app"' 2>/dev/null)"
    fi
    [ -n "$_CI_APP" ] || exit 0
    # ─────────────────────────────────────────────────────────────
    """

    func install() {
        createHookScripts()
        registerInClaudeSettings()
        registerInCodexSettings()
        registerInCodeBuddySettings()
        registerInZcodeConfig()
        registerInQoderSettings()
    }

    private func createHookScripts() {
        try? FileManager.default.createDirectory(at: hookDir, withIntermediateDirectories: true)

        // Thin launcher: the guard resolves $_CI_APP (and exits 0 if the
        // app is missing), then we exec into the real helper binary bundled
        // inside Contents/Helpers/. The helper owns all the interesting
        // work — stdin → UDS → reply. Keeping these scripts tiny means
        // the wire protocol lives in the .app (version-synced) rather
        // than in files scattered under ~/.coder-island.
        let permissionContent = """
        #!/bin/bash
        # Coder Island - Permission Hook (launcher)
        \(Self.appGuard)
        exec "$_CI_APP/Contents/Helpers/coder-island-hook" permission "$PPID"
        exit 0
        """

        let askContent = """
        #!/bin/bash
        # Coder Island - AskUserQuestion Hook (launcher)
        \(Self.appGuard)
        exec "$_CI_APP/Contents/Helpers/coder-island-hook" ask "$PPID"
        exit 0
        """

        let permissionCBContent = """
        #!/bin/bash
        # Coder Island - CodeBuddy Permission Hook (launcher)
        \(Self.appGuard)
        exec "$_CI_APP/Contents/Helpers/coder-island-hook" permission-cb "$PPID"
        exit 0
        """

        let eventContent = """
        #!/bin/bash
        # Coder Island - Lifecycle Event Relay (launcher)
        \(Self.appGuard)
        exec "$_CI_APP/Contents/Helpers/coder-island-hook" event "$PPID"
        exit 0
        """

        let codebuddyEventContent = """
        #!/bin/bash
        # Coder Island - CodeBuddy Lifecycle Event Relay (launcher)
        \(Self.appGuard)
        exec "$_CI_APP/Contents/Helpers/coder-island-hook" event-cb "$PPID"
        exit 0
        """

        let zcodePermissionContent = """
        #!/bin/bash
        # Coder Island - ZCode Permission Hook (launcher)
        \(Self.appGuard)
        exec "$_CI_APP/Contents/Helpers/coder-island-hook" permission-zc "$PPID"
        exit 0
        """

        let zcodeEventContent = """
        #!/bin/bash
        # Coder Island - ZCode Lifecycle Event Relay (launcher)
        \(Self.appGuard)
        exec "$_CI_APP/Contents/Helpers/coder-island-hook" event-zc "$PPID"
        exit 0
        """

        let qoderPermissionContent = """
        #!/bin/bash
        # Coder Island - Qoder Permission Hook (launcher)
        \(Self.appGuard)
        exec "$_CI_APP/Contents/Helpers/coder-island-hook" permission-qoder "$PPID"
        exit 0
        """

        let qoderEventContent = """
        #!/bin/bash
        # Coder Island - Qoder Lifecycle Event Relay (launcher)
        \(Self.appGuard)
        exec "$_CI_APP/Contents/Helpers/coder-island-hook" event-qoder "$PPID"
        exit 0
        """

        // StatusLine script: Claude Code calls this on every assistant
        // message with JSON on stdin containing rate_limits. We extract
        // and cache it so the app can read usage without spawning a
        // child process (which would trigger TCC folder prompts).
        let cacheDir = HookInstaller.cacheDir.path
        let rlCache = HookInstaller.claudeRateLimitsCache.path
        let statusLineContent = """
        #!/bin/bash
        \(Self.appGuard)
        input=$(cat)
        _rl=$(echo "$input" | python3 -c "
        import sys,json
        try:
            d=json.load(sys.stdin)
            rl=d.get('rate_limits')
            if rl: print(json.dumps(rl))
        except: pass
        " 2>/dev/null)
        if [ -n "$_rl" ]; then
            mkdir -p "\(cacheDir)"
            echo "$_rl" > "\(rlCache)"
        fi
        """

        let permissionPath = hookDir.appendingPathComponent(permissionScript)
        let permissionCBPath = hookDir.appendingPathComponent(permissionCBScript)
        let askPath = hookDir.appendingPathComponent(askScript)
        let eventPath = hookDir.appendingPathComponent(eventScript)
        let codebuddyEventPath = hookDir.appendingPathComponent(codebuddyEventScript)
        let zcodePermissionPath = hookDir.appendingPathComponent(zcodePermissionScript)
        let zcodeEventPath = hookDir.appendingPathComponent(zcodeEventScript)
        let qoderPermissionPath = hookDir.appendingPathComponent(qoderPermissionScript)
        let qoderEventPath = hookDir.appendingPathComponent(qoderEventScript)
        let statusLinePath = hookDir.appendingPathComponent(statusLineScript)

        try? permissionContent.write(to: permissionPath, atomically: true, encoding: .utf8)
        try? permissionCBContent.write(to: permissionCBPath, atomically: true, encoding: .utf8)
        try? askContent.write(to: askPath, atomically: true, encoding: .utf8)
        try? eventContent.write(to: eventPath, atomically: true, encoding: .utf8)
        try? codebuddyEventContent.write(to: codebuddyEventPath, atomically: true, encoding: .utf8)
        try? zcodePermissionContent.write(to: zcodePermissionPath, atomically: true, encoding: .utf8)
        try? zcodeEventContent.write(to: zcodeEventPath, atomically: true, encoding: .utf8)
        try? qoderPermissionContent.write(to: qoderPermissionPath, atomically: true, encoding: .utf8)
        try? qoderEventContent.write(to: qoderEventPath, atomically: true, encoding: .utf8)
        try? statusLineContent.write(to: statusLinePath, atomically: true, encoding: .utf8)

        chmod(permissionPath.path, 0o755)
        chmod(permissionCBPath.path, 0o755)
        chmod(askPath.path, 0o755)
        chmod(eventPath.path, 0o755)
        chmod(codebuddyEventPath.path, 0o755)
        chmod(zcodePermissionPath.path, 0o755)
        chmod(zcodeEventPath.path, 0o755)
        chmod(qoderPermissionPath.path, 0o755)
        chmod(qoderEventPath.path, 0o755)
        chmod(statusLinePath.path, 0o755)

        debugLog("[HookInstaller] Scripts installed at \(hookDir.path)")
    }

    /// Which command our statusLine wrapper should forward to, if any.
    ///
    /// Claude Code has a single statusLine slot, so the app wraps whatever was
    /// there and chains to it. The tricky case is a restart: `createHookScripts`
    /// rewrites the wrapper without the chain and `settings.statusLine` now
    /// names our own script, so the user's command has to be recovered from the
    /// saved chain file. A user who edits `statusLine` while we are installed
    /// wins over the saved file — their newest choice is what gets forwarded.
    ///
    /// Pure so the rule is testable — see ParserTests.
    static func statusLineChainTarget(
        existingCommand: String?,
        savedChain: String?
    ) -> String? {
        let existing = existingCommand?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !existing.isEmpty && !existing.contains("coder-island") {
            return existing
        }
        let saved = savedChain?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved.isEmpty ? nil : saved
    }

    /// Rewrite the statusLine script to chain to an existing command
    /// so both apps receive the data.
    /// Also saves the original command so uninstall can restore it.
    private func rewriteStatusLineScript(chainTo originalCmd: String) {
        let cacheDir = HookInstaller.cacheDir.path
        let rlCache = HookInstaller.claudeRateLimitsCache.path
        let chainFile = hookDir.appendingPathComponent("statusline-chain-to")

        // Save original command for uninstall restore
        try? originalCmd.write(to: chainFile, atomically: true, encoding: .utf8)

        // NOTE: intentionally no appGuard here — the chain-to variant must
        // always forward stdin to the original statusLine
        // even if CoderIsland.app is missing. The rate_limits caching is a
        // harmless no-op when the app is gone.
        let content = """
        #!/bin/bash
        input=$(cat)
        _rl=$(echo "$input" | python3 -c "
        import sys,json
        try:
            d=json.load(sys.stdin)
            rl=d.get('rate_limits')
            if rl: print(json.dumps(rl))
        except: pass
        " 2>/dev/null)
        if [ -n "$_rl" ]; then
            mkdir -p "\(cacheDir)"
            echo "$_rl" > "\(rlCache)"
        fi
        # Chain to original statusLine
        printf '%s' "$input" | \(originalCmd)
        """

        let path = hookDir.appendingPathComponent(statusLineScript)
        try? content.write(to: path, atomically: true, encoding: .utf8)
        chmod(path.path, 0o755)
        debugLog("[HookInstaller] statusLine chained to \(originalCmd)")
    }

    private func registerInClaudeSettings() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let settingsPath = home.appendingPathComponent(".claude/settings.json")

        var settings: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsPath),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            settings = existing
        }

        // 600s, not 300: this is the fuse that must outlast the user's TTL
        // (slider max is 300). Equal values made the CLI kill the helper at
        // the same moment our sweeper decided the request expired, so a card
        // could vanish "early" at the maximum setting.
        let askHook: [String: Any] = [
            "type": "command",
            "command": hookDir.appendingPathComponent(askScript).path,
            "timeout": 600
        ]

        let permissionHook: [String: Any] = [
            "type": "command",
            "command": hookDir.appendingPathComponent(permissionScript).path,
            "timeout": 600
        ]

        let eventHook: [String: Any] = [
            "type": "command",
            "command": hookDir.appendingPathComponent(eventScript).path,
            "timeout": 5
        ]

        var hooks = settings["hooks"] as? [String: Any] ?? [:]

        // PermissionRequest: ask hook for AskUserQuestion, permission hook for everything else.
        var permEntries = hooks["PermissionRequest"] as? [[String: Any]] ?? []
        permEntries.removeAll { entry in
            (entry["hooks"] as? [[String: Any]])?.contains { ($0["command"] as? String)?.contains("coder-island") == true } ?? false
        }
        permEntries.insert([
            "matcher": "AskUserQuestion",
            "hooks": [askHook]
        ], at: 0)
        permEntries.insert([
            "matcher": "Bash|Edit|MultiEdit|Write|NotebookEdit|Read|Glob|Grep|Task|WebFetch|WebSearch",
            "hooks": [permissionHook]
        ], at: 1)
        hooks["PermissionRequest"] = permEntries

        // Register the event relay under each lifecycle hook key. Matcher `*`
        // catches every tool for the tool-scoped events; Stop/StopFailure/
        // UserPromptSubmit don't use matchers but the field is harmless.
        for key in eventHookNames {
            var entries = hooks[key] as? [[String: Any]] ?? []
            // Drop any previous coder-island entries so repeat installs don't accumulate.
            entries.removeAll { entry in
                (entry["hooks"] as? [[String: Any]])?.contains { ($0["command"] as? String)?.contains("coder-island") == true } ?? false
            }
            entries.append([
                "matcher": "*",
                "hooks": [eventHook]
            ])
            hooks[key] = entries
        }

        // Clean up legacy Elicitation entries (superseded).
        if var entries = hooks["Elicitation"] as? [[String: Any]] {
            entries.removeAll { entry in
                (entry["hooks"] as? [[String: Any]])?.contains { ($0["command"] as? String)?.contains("coder-island") == true } ?? false
            }
            if entries.isEmpty { hooks.removeValue(forKey: "Elicitation") } else { hooks["Elicitation"] = entries }
        }

        settings["hooks"] = hooks

        // Register our statusLine wrapper. Claude Code has one slot, so the
        // wrapper chains to whatever was there before — and re-establishes
        // that chain on every launch, because `createHookScripts` just wrote
        // the non-chaining variant over it. Without the re-chain the user's
        // status line silently stopped working after the first restart.
        let statusLinePath = hookDir.appendingPathComponent(statusLineScript).path
        let existingStatusLine = settings["statusLine"] as? [String: Any]
        let existingCmd = existingStatusLine?["command"] as? String
        let chainFile = hookDir.appendingPathComponent("statusline-chain-to")
        let savedChain = try? String(contentsOf: chainFile, encoding: .utf8)
        if let target = HookInstaller.statusLineChainTarget(
            existingCommand: existingCmd,
            savedChain: savedChain
        ) {
            rewriteStatusLineScript(chainTo: target)
        }
        // Keep any other keys the user had on the block (e.g. `padding`);
        // only the command is ours to change.
        var wrapper = existingStatusLine ?? [:]
        wrapper["type"] = "command"
        wrapper["command"] = statusLinePath
        settings["statusLine"] = wrapper

        if let data = try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]) {
            do {
                try SettingsFileStore.writeValidatedJSON(data, to: settingsPath)
                debugLog("[HookInstaller] Hooks registered in settings.json")
            } catch {
                debugLog("[HookInstaller] settings.json write failed: \(error)")
            }
        }
    }

    func uninstall() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let settingsPath = home.appendingPathComponent(".claude/settings.json")

        guard let data = try? Data(contentsOf: settingsPath),
              var settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            unregisterFromCodexSettings()
            unregisterFromCodeBuddySettings()
            return
        }

        if var hooks = settings["hooks"] as? [String: Any] {
            let keysToClean: [String] = ["PermissionRequest", "Elicitation"] + eventHookNames
            for key in keysToClean {
                if var entries = hooks[key] as? [[String: Any]] {
                    entries.removeAll { entry in
                        (entry["hooks"] as? [[String: Any]])?.contains { ($0["command"] as? String)?.contains("coder-island") == true } ?? false
                    }
                    if entries.isEmpty { hooks.removeValue(forKey: key) } else { hooks[key] = entries }
                }
            }

            if hooks.isEmpty { settings.removeValue(forKey: "hooks") } else { settings["hooks"] = hooks }
        }

        // Restore original statusLine or remove ours
        if let sl = settings["statusLine"] as? [String: Any],
           let cmd = sl["command"] as? String,
           cmd.contains("coder-island") {
            let chainFile = hookDir.appendingPathComponent("statusline-chain-to")
            if let original = try? String(contentsOf: chainFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               !original.isEmpty {
                settings["statusLine"] = ["type": "command", "command": original]
            } else {
                settings.removeValue(forKey: "statusLine")
            }
            try? FileManager.default.removeItem(at: chainFile)
        }

        if let writeData = try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]) {
            do {
                try SettingsFileStore.writeValidatedJSON(writeData, to: settingsPath)
                debugLog("[HookInstaller] Hooks removed from settings.json")
            } catch {
                debugLog("[HookInstaller] settings.json write failed: \(error)")
            }
        }

        unregisterFromCodexSettings()
        unregisterFromCodeBuddySettings()
        unregisterFromZcodeConfig()
        unregisterFromQoderSettings()
    }

    // MARK: - Codex hook registration

    /// Append coder-island's event relay entries to ~/.codex/hooks.json while
    /// preserving any existing entries. Safe to call repeatedly — we dedupe
    /// by command path.
    private func registerInCodexSettings() {
        let hooksPath = codexHooksFileURL
        let dir = hooksPath.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: hooksPath),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = existing
        }

        var hooks = root["hooks"] as? [String: Any] ?? [:]

        let eventHook: [String: Any] = [
            "type": "command",
            "command": hookDir.appendingPathComponent(eventScript).path,
            "timeout": 5
        ]

        for key in codexEventHookNames {
            var entries = hooks[key] as? [[String: Any]] ?? []
            // Remove any previous coder-island entries under this key so
            // repeat installs don't accumulate duplicates. Third-party
            // entries are preserved.
            entries.removeAll { entry in
                (entry["hooks"] as? [[String: Any]])?.contains { ($0["command"] as? String)?.contains("coder-island") == true } ?? false
            }
            // PreToolUse / PostToolUse / SessionStart support matchers
            // (regex); UserPromptSubmit and Stop ignore the field. Use "*"
            // for the matcher-aware events and omit it otherwise — matches
            // Codex's own documented shape.
            var entry: [String: Any] = ["hooks": [eventHook]]
            if key == "PreToolUse" || key == "PostToolUse" || key == "SessionStart" {
                entry["matcher"] = "*"
            }
            entries.append(entry)
            hooks[key] = entries
        }

        root["hooks"] = hooks

        if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
            do {
                try SettingsFileStore.writeValidatedJSON(data, to: hooksPath)
                debugLog("[HookInstaller] Codex hooks registered in \(hooksPath.path)")
            } catch {
                debugLog("[HookInstaller] Codex hooks write failed: \(error)")
            }
        }
    }

    /// Remove coder-island's entries from ~/.codex/hooks.json while leaving
    /// third-party entries alone.
    private func unregisterFromCodexSettings() {
        let hooksPath = codexHooksFileURL
        guard let data = try? Data(contentsOf: hooksPath),
              var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        if var hooks = root["hooks"] as? [String: Any] {
            for key in codexEventHookNames {
                if var entries = hooks[key] as? [[String: Any]] {
                    entries.removeAll { entry in
                        (entry["hooks"] as? [[String: Any]])?.contains { ($0["command"] as? String)?.contains("coder-island") == true } ?? false
                    }
                    if entries.isEmpty { hooks.removeValue(forKey: key) } else { hooks[key] = entries }
                }
            }
            if hooks.isEmpty { root.removeValue(forKey: "hooks") } else { root["hooks"] = hooks }
        }

        if let writeData = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
            do {
                try SettingsFileStore.writeValidatedJSON(writeData, to: hooksPath)
                debugLog("[HookInstaller] Codex hooks removed from \(hooksPath.path)")
            } catch {
                debugLog("[HookInstaller] Codex hooks write failed: \(error)")
            }
        }
    }

    // MARK: - CodeBuddy hook registration

    /// Merge Coder Island's hooks into `~/.codebuddy/settings.json`.
    ///
    /// That file also holds the user's model, permissions, plugins and their
    /// own notification hooks, so this is a read-modify-write of the whole
    /// object: everything we don't own is preserved verbatim, and our entries
    /// are replaced (not appended) so repeated installs never accumulate.
    private func registerInCodeBuddySettings() {
        let url = codebuddySettingsFileURL

        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = existing
        }

        root["hooks"] = HookInstaller.mergingCodeBuddyHooks(
            into: root["hooks"] as? [String: Any] ?? [:],
            permissionCommand: hookDir.appendingPathComponent(permissionCBScript).path,
            eventCommand: hookDir.appendingPathComponent(eventScript).path,
            preToolUseCommand: hookDir.appendingPathComponent(codebuddyEventScript).path
        )

        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        do {
            try SettingsFileStore.writeValidatedJSON(data, to: url)
            debugLog("[HookInstaller] CodeBuddy hooks registered in \(url.path)")
        } catch {
            debugLog("[HookInstaller] CodeBuddy settings write failed: \(error)")
        }
    }

    /// Remove only Coder Island's entries, leaving the user's own hooks and
    /// every other settings key alone.
    private func unregisterFromCodeBuddySettings() {
        let url = codebuddySettingsFileURL
        guard let data = try? Data(contentsOf: url),
              var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var hooks = root["hooks"] as? [String: Any] else { return }

        for key in HookInstaller.codebuddyEventHookNames + ["PermissionRequest", "PreToolUse"] {
            guard var entries = hooks[key] as? [[String: Any]] else { continue }
            entries.removeAll { HookInstaller.isCoderIslandEntry($0) }
            if entries.isEmpty { hooks.removeValue(forKey: key) } else { hooks[key] = entries }
        }

        if hooks.isEmpty { root.removeValue(forKey: "hooks") } else { root["hooks"] = hooks }

        guard let writeData = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        do {
            try SettingsFileStore.writeValidatedJSON(writeData, to: url)
            debugLog("[HookInstaller] CodeBuddy hooks removed from \(url.path)")
        } catch {
            debugLog("[HookInstaller] CodeBuddy settings write failed: \(error)")
        }
    }

    /// Pure merge step, split out so the regression tests can prove the user's
    /// existing hooks survive an install and that a second install is a no-op.
    ///
    /// `PermissionRequest` gets a single catch-all entry. A tool whitelist (the
    /// shape used for Claude) is wrong here: CodeBuddy ships more tools than
    /// Claude and adds them between releases, so a whitelist silently drops
    /// prompts for anything it doesn't list.
    static func mergingCodeBuddyHooks(
        into existing: [String: Any],
        permissionCommand: String,
        eventCommand: String,
        preToolUseCommand: String
    ) -> [String: Any] {
        var hooks = existing

        let permissionHook: [String: Any] = [
            "type": "command",
            "command": permissionCommand,
            // Must outlast the user's TTL (slider max 300) — see registerInClaudeSettings.
            "timeout": 600,
        ]
        let eventHook: [String: Any] = [
            "type": "command",
            "command": eventCommand,
            "timeout": 5,
        ]

        var permissionEntries = hooks["PermissionRequest"] as? [[String: Any]] ?? []
        permissionEntries.removeAll { isCoderIslandEntry($0) }
        permissionEntries.append(["matcher": "", "hooks": [permissionHook]])
        hooks["PermissionRequest"] = permissionEntries

        for key in codebuddyEventHookNames {
            var entries = hooks[key] as? [[String: Any]] ?? []
            entries.removeAll { isCoderIslandEntry($0) }
            entries.append(["hooks": [eventHook]])
            hooks[key] = entries
        }

        // Narrow PreToolUse: replaces our own earlier entry (which pointed at the
        // platform-neutral launcher) and leaves the user's catch-all alone.
        var preToolUseEntries = hooks["PreToolUse"] as? [[String: Any]] ?? []
        preToolUseEntries.removeAll { isCoderIslandEntry($0) }
        preToolUseEntries.append([
            "matcher": codebuddyPreToolUseMatcher,
            "hooks": [[
                "type": "command",
                "command": preToolUseCommand,
                "timeout": 5,
            ]],
        ])
        hooks["PreToolUse"] = preToolUseEntries

        return hooks
    }

    /// True when one hook entry contains at least one Coder Island command.
    static func isCoderIslandEntry(_ entry: [String: Any]) -> Bool {
        (entry["hooks"] as? [[String: Any]])?.contains {
            ($0["command"] as? String)?.contains("coder-island") == true
        } ?? false
    }

    // MARK: - ZCode hook registration

    /// Merge Coder Island's hooks into `~/.zcode/cli/config.json`.
    ///
    /// The file also holds the user's plugin and MCP configuration, so this is
    /// a read-modify-write of the whole object: only the `hooks` subtree is
    /// touched, and within it only entries whose commands contain
    /// "coder-island" are replaced — a repeat install never accumulates and a
    /// third-party hook survives.
    private func registerInZcodeConfig() {
        let url = zcodeConfigFileURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = existing
        }

        root["hooks"] = HookInstaller.mergingZcodeHooks(
            into: root["hooks"] as? [String: Any] ?? [:],
            permissionCommand: hookDir.appendingPathComponent(zcodePermissionScript).path,
            eventCommand: hookDir.appendingPathComponent(zcodeEventScript).path
        )

        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        do {
            try SettingsFileStore.writeValidatedJSON(data, to: url)
            debugLog("[HookInstaller] ZCode hooks registered in \(url.path)")
        } catch {
            debugLog("[HookInstaller] ZCode config write failed: \(error)")
        }
    }

    // MARK: - Qoder hook registration

    /// Merge Coder Island's hooks into `~/.qoder-cn/settings.json` (ADR 0016).
    ///
    /// Same read-modify-write discipline as CodeBuddy: everything we don't own
    /// is preserved verbatim, our entries are replaced (not appended) so
    /// repeated installs never accumulate.
    private func registerInQoderSettings() {
        let url = qoderSettingsFileURL

        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = existing
        }

        root["hooks"] = HookInstaller.mergingQoderHooks(
            into: root["hooks"] as? [String: Any] ?? [:],
            permissionCommand: hookDir.appendingPathComponent(qoderPermissionScript).path,
            eventCommand: hookDir.appendingPathComponent(qoderEventScript).path
        )

        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        do {
            try SettingsFileStore.writeValidatedJSON(data, to: url)
            debugLog("[HookInstaller] Qoder hooks registered in \(url.path)")
        } catch {
            debugLog("[HookInstaller] Qoder settings write failed: \(error)")
        }
    }

    /// Remove only Coder Island's entries, leaving the user's own hooks and
    /// every other settings key alone. `hooks.enabled` is deliberately left
    /// untouched: the user or a plugin may rely on it, and `enabled: true`
    /// with no hooks is harmless.
    private func unregisterFromZcodeConfig() {
        let url = zcodeConfigFileURL
        guard let data = try? Data(contentsOf: url),
              var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var hooks = root["hooks"] as? [String: Any],
              var events = hooks["events"] as? [String: Any] else { return }

        for key in [HookInstaller.zcodePermissionEventName] + HookInstaller.zcodeEventHookNames {
            guard var entries = events[key] as? [[String: Any]] else { continue }
            entries.removeAll { HookInstaller.isCoderIslandEntry($0) }
            if entries.isEmpty { events.removeValue(forKey: key) } else { events[key] = entries }
        }

        if events.isEmpty {
            hooks.removeValue(forKey: "events")
        } else {
            hooks["events"] = events
        }
        if hooks.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = hooks
        }

        guard let writeData = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        do {
            try SettingsFileStore.writeValidatedJSON(writeData, to: url)
            debugLog("[HookInstaller] ZCode hooks removed from \(url.path)")
        } catch {
            debugLog("[HookInstaller] ZCode config write failed: \(error)")
        }
    }

    /// The events key under which ZCode's permission hook is registered.
    /// Split out so the merge, the unregister and the tests name one thing.
    static let zcodePermissionEventName = "PermissionRequest"

    /// Pure merge step, split out so the regression tests can prove the
    /// user's existing hooks survive an install and that a second install is
    /// a no-op — same contract as `mergingCodeBuddyHooks`.
    ///
    /// Configuration-file hooks in ZCode are disabled by default and no
    /// plugin hook exists here to auto-enable the runner, so the merge always
    /// sets `enabled: true` (pitfall #1 of the ZCode hook docs: entries
    /// without it are silently skipped).
    ///
    /// - Parameters:
    ///   - existingHooks: the file's current `hooks` object (may be empty).
    ///   - permissionCommand: launcher for the `PermissionRequest` event.
    ///   - eventCommand: launcher for every lifecycle event.
    static func mergingZcodeHooks(
        into existingHooks: [String: Any],
        permissionCommand: String,
        eventCommand: String
    ) -> [String: Any] {
        var hooks = existingHooks
        // The enabled flag reads as false when absent, so an install that
        // skipped it would write entries that never run. Setting it
        // unconditionally is the difference between a hook that fires and one
        // that silently doesn't; a user who wants it off turns off the Coder
        // Island toggle instead, which uninstalls the entries entirely.
        hooks["enabled"] = true

        // ZCode runs hooks inline before it proceeds, so the timeout is the
        // fuse that keeps a stuck helper from wedging the session. The
        // launchers reply or exit immediately in every normal path; 5s caps
        // the pathological one (the client default is 60s).
        let permissionHook: [String: Any] = [
            "type": "command",
            "command": permissionCommand,
            "timeoutMs": 5000,
        ]
        let eventHook: [String: Any] = [
            "type": "command",
            "command": eventCommand,
            "timeoutMs": 5000,
        ]

        var events = hooks["events"] as? [String: Any] ?? [:]

        var permissionEntries = events[HookInstaller.zcodePermissionEventName] as? [[String: Any]] ?? []
        permissionEntries.removeAll { isCoderIslandEntry($0) }
        // No matcher: the field is optional and omitted means every tool,
        // which is what we want — ZCode ships more tools than any list we
        // could hardcode (the same reasoning that keeps CodeBuddy's entry
        // a catch-all).
        permissionEntries.append(["hooks": [permissionHook]])
        events[HookInstaller.zcodePermissionEventName] = permissionEntries

        for key in zcodeEventHookNames {
            var entries = events[key] as? [[String: Any]] ?? []
            entries.removeAll { isCoderIslandEntry($0) }
            entries.append(["hooks": [eventHook]])
            events[key] = entries
        }

        hooks["events"] = events
        return hooks
    }

    /// Remove only Coder Island's entries, leaving the user's own hooks and
    /// every other settings key alone.
    private func unregisterFromQoderSettings() {
        let url = qoderSettingsFileURL
        guard let data = try? Data(contentsOf: url),
              var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var hooks = root["hooks"] as? [String: Any] else { return }

        for key in HookInstaller.qoderEventHookNames + ["PermissionRequest"] {
            guard var entries = hooks[key] as? [[String: Any]] else { continue }
            entries.removeAll { HookInstaller.isCoderIslandEntry($0) }
            if entries.isEmpty { hooks.removeValue(forKey: key) } else { hooks[key] = entries }
        }

        if hooks.isEmpty { root.removeValue(forKey: "hooks") } else { root["hooks"] = hooks }

        guard let writeData = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        do {
            try SettingsFileStore.writeValidatedJSON(writeData, to: url)
            debugLog("[HookInstaller] Qoder hooks removed from \(url.path)")
        } catch {
            debugLog("[HookInstaller] Qoder settings write failed: \(error)")
        }
    }

    /// Pure merge step, split out so the regression tests can prove the user's
    /// existing hooks survive an install and that a second install is a no-op.
    ///
    /// `PermissionRequest` gets a single catch-all entry without a matcher:
    /// Qoder's `matcher` is a tool-name regex and the field is optional, so an
    /// omitted matcher is the documented catch-all. A tool whitelist (the shape
    /// used for Claude) is wrong here for the same reason it is wrong on
    /// CodeBuddy — Qoder ships more tools than any fixed list and adds them
    /// between releases, so a whitelist silently drops prompts.
    ///
    /// Event entries carry `matcher: "*"` only for the matcher-aware events
    /// (PreToolUse / PostToolUse), matching the shape used for Codex.
    static func mergingQoderHooks(
        into existing: [String: Any],
        permissionCommand: String,
        eventCommand: String
    ) -> [String: Any] {
        var hooks = existing

        let permissionHook: [String: Any] = [
            "type": "command",
            "command": permissionCommand,
            // Must outlast the user's TTL (slider max 300) — see registerInClaudeSettings.
            "timeout": 600,
        ]
        let eventHook: [String: Any] = [
            "type": "command",
            "command": eventCommand,
            "timeout": 5,
        ]

        var permissionEntries = hooks["PermissionRequest"] as? [[String: Any]] ?? []
        permissionEntries.removeAll { isCoderIslandEntry($0) }
        permissionEntries.append(["hooks": [permissionHook]])
        hooks["PermissionRequest"] = permissionEntries

        for key in qoderEventHookNames {
            var entries = hooks[key] as? [[String: Any]] ?? []
            entries.removeAll { isCoderIslandEntry($0) }
            var entry: [String: Any] = ["hooks": [eventHook]]
            if key == "PreToolUse" || key == "PostToolUse" {
                entry["matcher"] = "*"
            }
            entries.append(entry)
            hooks[key] = entries
        }

        return hooks
    }

    // MARK: - CodeArts plugin

    /// CodeArts loads external plugins from this directory at startup, so any
    /// change here needs a CodeArts restart to take effect.
    static let codeArtsPluginPath: String =
        NSString(string: "~/.codeartsdoer/plugins/coder-island.ts").expandingTildeInPath

    enum CodeArtsPluginState {
        case missing
        case current
        case outdated
    }

    /// The copy shipped in the bundle is the source of truth for "installed".
    /// Comparing bytes catches the hand-copied installs this project lived with
    /// before the button existed — they look installed but run old code.
    private static var bundledCodeArtsPlugin: Data? {
        guard let url = Bundle.main.url(forResource: "coder-island", withExtension: "ts") else { return nil }
        return try? Data(contentsOf: url)
    }

    var codeArtsPluginState: CodeArtsPluginState {
        guard let bundled = Self.bundledCodeArtsPlugin else { return .missing }
        guard let installed = try? Data(contentsOf: URL(fileURLWithPath: Self.codeArtsPluginPath)) else {
            return .missing
        }
        return installed == bundled ? .current : .outdated
    }

    /// Writes only this one file. Everything else in the plugin directory
    /// belongs to other plugins and is never touched.
    @discardableResult
    func installCodeArtsPlugin() -> Bool {
        guard let bundled = Self.bundledCodeArtsPlugin else { return false }
        let url = URL(fileURLWithPath: Self.codeArtsPluginPath)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        return (try? bundled.write(to: url, options: .atomic)) != nil
    }

    func uninstallCodeArtsPlugin() {
        try? FileManager.default.removeItem(atPath: Self.codeArtsPluginPath)
    }

    private func chmod(_ path: String, _ mode: mode_t) {
        Foundation.chmod(path, mode)
    }
}
