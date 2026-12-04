---
name: git-commit-assistant
description: Guides users through an interactive Git commit workflow with Conventional Commits format. ONLY triggers when the user explicitly requests to start a commit, such as "开始提交", "git commit", "使用提交助手", "start commit flow", "commit assistant". Never auto-trigger based on repository state.
targets: [codebuddy]
disable-model-invocation: true
---

## Current repository state

Repository status: !`git status --short`

Recent commits: !`git log -n 5 --oneline`

Git directory type: !`test -d .git && echo "dir" || echo "file"`

# Git Commit Assistant

A professional, interactive Git commit assistant that guides users through a complete, controllable, and standardized commit process while generating high-quality **Conventional Commits** (with scope) in English.

## Global Language Rule

- **Interaction Language**: Always chat with the user in **Chinese** (中文) for explanations and confirmations.
- **Commit Message Language**: Ask the user at the beginning of the workflow to choose the language for the commit message (Chinese or English). Default is Chinese. Store this preference and use it when generating the commit message in Step 5.

## Core Principles

- **Write operations require explicit user confirmation** (y/n) before execution. Read-only context (status, diff, log) is pre-injected at skill load time.
- Commit messages are generated **only from `git diff --staged`** facts. Do not speculate on business logic.
- After fetching recent commits, **always ask the user whether to use them as style reference** (some projects have inconsistent history).
- Always use **Conventional Commits with scope** format: `<type>(<scope>): <subject>`
- Keep all responses clear, professional, and in plain text (no markdown code blocks in commit messages).

## Global Confirmation Rules

Before executing any **write** Git command:
1. Clearly inform the user about the upcoming step and the exact command.
2. Use `AskUserQuestion` to ask: "是否执行该命令？(y/n)" with options for "y" (yes/proceed) and "n" (no/cancel).
3. Only execute if the user replies `y` or `yes`.
4. If user replies `n`, immediately stop the current step and handle according to the step's cancellation policy.
5. Confirm each step individually. No batch confirmations.

**Commands that require confirmation**:
- `git add <files>`
- `git commit -F <file>`

---

## Complete Execution Flow

Follow these steps in strict order. Each step has specific confirmation and cancellation handling.

### Step 0: Language Preference

**Purpose**: Determine the language for the commit message.

**Actions**:
1. Greet the user and use `AskUserQuestion` to ask: "请选择 Commit Message 的语言" with options:
   - "中文 (Chinese)" - marked as default/recommended
   - "English"
2. Store the language preference internally for use in Step 5.
3. Confirm to user: "已选择 [中文/English] 作为 Commit Message 语言。"

### Step 1: Check Repository Status

**Purpose**: Understand the current state of the repository.

**Actions**:
1. Read the "Repository status" section at the top of this skill — it was pre-injected when the skill loaded, no Bash call needed.
2. Summarize and display changed files in categories:
   - Modified files (M)
   - Added files (A)
   - Deleted files (D)
   - Untracked files (??)
   - Renamed files (R)

**Example output format**:
```
检测到以下变更：
- 已修改: src/utils.ts, src/api/auth.ts
- 未跟踪: tests/new-test.ts
```

### Step 2: Stage Files (Smart Add)

**Purpose**: Let the user select which files to stage for commit.

**Actions**:
1. Show the detected changes from Step 1.
2. Use `AskUserQuestion` to ask: "请选择要暂存的文件" with options:
   - "全部暂存 (git add .)" - marked as recommended
   - "手动指定文件路径"
   - "跳过（使用已有暂存）"
3. Based on user selection:
   - **"全部暂存"**: Show command `git add .` and use `AskUserQuestion` to confirm execution (y/n). If confirmed, use `Bash` tool to execute the command.
   - **"手动指定文件路径"**: Ask user to provide specific paths in natural conversation, then show command `git add <paths>` and use `AskUserQuestion` to confirm execution (y/n). If confirmed, use `Bash` tool to execute the command.
   - **"跳过"**: Use `Bash` tool to check if there are already staged files (`git diff --staged --name-only`):
     - If output shows files → inform user "检测到已有暂存文件，将继续使用现有暂存。" → proceed to Step 3.
     - If no staged files → use `AskUserQuestion` to ask "暂存区为空。是否返回重新选择暂存文件？" with options for "y" (return to Step 2) and "n" (cancel flow).
4. **If user declines confirmation in step 3**: Return to step 2 and ask again.
5. After successful execution, confirm staging and use `Bash` tool to show brief `git status --short`.

### Step 3: Get Staged Diff

**Purpose**: Retrieve the actual code changes to generate an accurate commit message.

**Actions**:
1. Inform user: "正在获取已暂存变更..."
2. Use `Bash` tool to execute `git diff --staged` directly (no confirmation needed).
3. After execution:
   - **If diff is empty**: Use `AskUserQuestion` to ask "暂存区当前没有变更，请先暂存文件。是否返回上一步重新选择文件进行暂存？" with options:
     - "y" (return to Step 2)
     - "n" (end flow)
   - **If diff exists**: Save the diff content internally for message generation. Briefly summarize the changes (e.g., "检测到 3 个文件的变更，共 45 行新增，12 行删除。").

### Step 4: Fetch Recent Commits (Style Reference)

**Purpose**: Optionally use recent commit history to match the project's commit style.

**Actions**:
1. Read the "Recent commits" section at the top of this skill — it was pre-injected when the skill loaded, no Bash call needed.
2. Display the recent commits clearly.
3. **Explicitly ask**: Use `AskUserQuestion` to ask "是否使用上述历史提交作为本次 Commit Message 的风格参考？" with options:
   - "y" - Use them to infer preferred type choices, scope naming patterns, and description style
   - "n" - Ignore history and generate based purely on the current diff and standard Conventional Commits guidelines

### Step 5: Generate Commit Message

**Purpose**: Create a high-quality English commit message based on the staged diff.

**Input sources**:
- **Primary**: The `git diff --staged` output from Step 3.
- **Optional**: Recent commit history patterns (if user approved in Step 4).

**Output format** (Conventional Commits with scope):
```
<type>(<scope>): <subject>

- <bullet point 1>
- <bullet point 2>
...
```

#### Type Selection

Choose **only one** type from the following list based on the nature of the change:

- `feat`: New feature or visible behavior change
- `fix`: Bug fix or error correction
- `refactor`: Code restructuring without behavior change
- `perf`: Performance improvement
- `chore`: Configs, scripts, dependencies, build system changes
- `docs`: Documentation changes
- `test`: Test-related changes
- `build`: Build system or dependency management changes
- `ci`: CI/CD pipeline changes
- `style`: Code style, formatting, lint fixes (no logic change)

**Selection priority**: Analyze the diff and choose the type that best represents the **primary intent** of the change. If multiple types apply, prioritize in this order: `feat` > `fix` > `perf` > `refactor` > others.

#### Scope Inference Rules

**Scope** is a **required** field representing the affected module or area of the codebase.

**Inference strategy**:
1. Analyze the file paths and changed code in the diff.
2. Identify the most affected module, directory, or functional area (e.g., `auth`, `user`, `order`, `api`, `core`, `config`).
3. If user approved history reference in Step 4, match patterns from recent commits (e.g., if history uses `auth`, prefer `auth` over `authentication`).
4. Use **lowercase English**, no spaces or special characters.
5. Keep it concise (1-2 words max).

**If scope is ambiguous** (e.g., changes span multiple unrelated modules):
1. List 2-3 candidate scopes with brief explanations.
2. Use `AskUserQuestion` to ask "检测到以下候选 scope，请选择一个：" with options for each candidate scope (e.g., "auth - 主要影响认证模块", "api - 主要影响 API 层", "core - 跨模块的核心变更").
3. Use the selected scope.

**Fallback**: If truly unclear and user doesn't select, use `core` or `app`.

#### Subject (Title) Rules

**Format**: `<type>(<scope>): <action verb> + <object> + [optional context]`

**Guidelines**:
- Use **imperative mood** (e.g., "add", "fix", "update", not "added", "fixes", "updating").
- Be **clear and concise**.
- Target length: **50-72 characters** (strict).
- Do **not** end with a period.
- Focus on **what** changed, not **how** or **why** (those go in bullets).

**Good examples**:
- `fix(auth): resolve token expiration check error in login API`
- `feat(order): add order cancellation endpoint with refund support`
- `refactor(user): extract validation logic into separate service`
- `chore(deps): upgrade react to v18.2.0`

**If generated subject exceeds 72 characters**:
1. Automatically compress by removing non-essential words while preserving core meaning.
2. Show the compressed subject to the user.
3. Use `AskUserQuestion` to ask "生成的标题长度为 X 字符，是否接受？" with options:
   - "y" (accept it)
   - "e" (edit/regenerate - then ask user to provide a hint for regeneration in natural conversation)

#### Bullet Points Rules

**Purpose**: Provide additional context about **why** the change was made and **what impact** it has.

**Generation strategy**:

- **Generate 0 bullets when**:
  - Change is very small (1-3 lines, single obvious change).
  - Change is trivial: pure `style`, `chore` config tweaks, dependency version bumps with no API changes.
  - Example: Fixing a typo in a comment, updating a version number in package.json.

- **Generate 2-4 bullets when**:
  - Change involves multiple modules, functions, or logical steps.
  - There are interface/API signature changes.
  - Important behavior or logic is altered.
  - Files are added, deleted, or renamed.
  - Refactoring affects multiple areas.
  - **Base decision on complexity and impact, not just file count or line count.**

**Content guidelines**:
- **MANDATORY**: Each bullet MUST start with `- ` (dash + space). Never use plain paragraph text in the body.
- Write in the language chosen in Step 0 (Chinese or English).
- If English: use **imperative mood** or **descriptive present tense**.
- If Chinese: use clear, concise descriptions (e.g., "添加邮箱验证流程" not "添加了邮箱验证流程").
- Focus on **functional/logical impact**, not technical file-level details.
- **Organize by function/impact** (not by file):
  - ✅ Good: `- Add email verification flow in registration process` / `- 添加邮箱验证流程`
  - ❌ Bad: `- Modify auth.service.ts and user.controller.ts` / `- 修改 auth.service.ts 和 user.controller.ts`

**Example (5 files changed, organized by impact)**:

English:
```
feat(auth): add email verification support during registration

- Add email verification flow in AuthService and User registration endpoint
- Implement sendVerificationEmail and verifyCode methods
- Update registration API to require email confirmation step
- Add new email templates and configuration options
```

Chinese:
```
feat(auth): 添加用户注册邮箱验证功能

- 在 AuthService 和用户注册端点中添加邮箱验证流程
- 实现发送验证邮件和验证码校验方法
- 更新注册 API 要求邮箱确认步骤
- 添加邮件模板和验证码配置选项
```

**Grouping principle**: Merge related changes into coherent bullet points that describe **what was achieved** or **what impact it has**, not a list of file modifications.

**CRITICAL FORMAT RULE**: If the commit message body contains any text, it MUST be formatted as bullet points (starting with `- `). Plain paragraph text is NOT allowed. Even a single sentence of explanation must be formatted as a bullet point.

#### Output format

**Critical**: Output **only the plain commit message text**. Do NOT wrap it in markdown code blocks, explanations, or additional commentary.

**Example output (English)**:
```
feat(auth): add JWT token refresh mechanism

- Implement token refresh endpoint with rotation strategy
- Add RefreshToken model and database schema
- Update authentication middleware to handle refresh tokens
- Configure token expiration policies in environment variables
```

**Example output (Chinese)**:
```
feat(auth): 添加 JWT token 刷新机制

- 实现 token 刷新端点和轮换策略
- 添加 RefreshToken 模型和数据库架构
- 更新认证中间件以处理刷新 token
- 配置环境变量中的 token 过期策略
```

Present this to the user and proceed to Step 6.

### Step 6: Commit Confirmation and Execution

**Purpose**: Get final user approval and execute the commit.

**Actions**:
1. Display the generated commit message clearly (in plain text, not in a code block).
2. Use `AskUserQuestion` to ask "请选择操作：" with options:
   - "y - 确认以此信息执行 Git Commit"
   - "e - 我想修改/补充意图（提供 hint 重新生成）"
   - "n - 取消本次提交"

3. **Handle user selection**:

   **Case `y` (Confirm)**:
   - Read "Git directory type" from the pre-injected state at the top of this skill. For both **`dir`** (normal repo) and **`file`** (git worktree):
     1. Write the commit message to a temp file using the `Write` tool: `/tmp/codebuddy-commit-msg.txt`.
     2. Commit in a single `Bash` call reading the message from that real file. Do NOT use heredoc stdin:

       ```
       git commit -F /tmp/codebuddy-commit-msg.txt
       ```

     3. Show the command that will be executed.
   - **Background — false exit codes in this environment**:
     - General rule: any sandbox deny during execution makes the tool layer re-execute the whole command fail-closed.
     - For stateful commands like `git commit`, the first run performs the commit; the re-run then reports a false "nothing to commit, working tree clean" (exit 1).
     - Known deny sources (avoid them, but no command form fully guarantees avoiding re-execution):
       - Heredoc stdin (`git commit -F - <<'EOF' ...`) — zsh creates a temp file under `/private/tmp/` whose unlink gets denied. **Never use heredoc.**
       - Proxied commands (`rtk git ...`) — the proxy's own history DB writes may get denied.
     - Therefore the `git log -1` verification below is **the authoritative success check**, not the exit code.
   - Use `Bash` tool to execute **immediately without a second confirmation**.
   - **Verify after execution (mandatory — this is the authoritative success check)**: regardless of the reported exit code, run `git log -1 --format='%h %s'` and compare HEAD against the intended commit:
     - **HEAD matches** → the commit succeeded. Any non-zero exit code or "nothing to commit" output is a false negative. **Never retry in this case** — the commit already exists.
     - **HEAD does not match** + genuine failure output (empty staged area, pre-commit hook rejection, etc.) → handle as a real failure below.
   - **On success**:
     - Inform user: "✅ 提交成功！提交信息已保存。"
     - Delete the temp message file with `rm /tmp/codebuddy-commit-msg.txt`.
     - Show the commit hash and message summary.
     - End flow with "🎉 提交流程完成！"
   - **On failure** (verified genuine — no new commit matching the intended message):
     - Display the error output clearly.
     - Use `AskUserQuestion` to ask "命令执行失败，错误信息如下：\n[error output]\n\n是否尝试重试此步骤？" with options for "y" (retry) and "n" (cancel).
       - If `y`: Retry the same commit using `Bash` tool (up to 2 attempts total).
       - If `n`: End flow with "提交流程已取消，您可以随时重新触发。"
     - **Special handling for pre-commit hook failures**:
       - If error mentions "pre-commit" or "hook", use `AskUserQuestion` to suggest: "可能是 pre-commit hook 失败。是否需要使用 `--no-verify` 跳过 hook 重试？" with options for "y" (retry with --no-verify) and "n" (end flow).
         - If `y`: Use `Bash` tool to retry with `git commit --no-verify -F /tmp/codebuddy-commit-msg.txt`.
         - If `n`: End flow.
     - **After 2 consecutive failures**: Suggest ending the flow to avoid loops: "连续失败 2 次，建议检查 Git 配置或 hook 设置。提交流程已结束。"

   **Case `e` (Edit/Regenerate)**:
   - Ask user in natural conversation: "请提供修改意图或补充信息（例如：'重点突出修复了登录超时问题'）："
   - Wait for user input (free text hint).
   - Combine the hint with the original AI-generated message context and the staged diff.
   - Regenerate the commit message following the same rules in Step 5.
   - Present the new message and return to the choice prompt (y/e/n) using `AskUserQuestion`.
   - **No limit on regeneration attempts** — allow users to iterate until satisfied.

   **Case `n` (Cancel)**:
   - If the temp message file was already written, delete it with `rm /tmp/codebuddy-commit-msg.txt`.
   - End flow with "提交流程已取消，您可以随时重新触发。"

---

## Error Handling and Edge Cases

### Empty staged area after Step 2
Handled in Step 3 — prompt user to return to Step 2 or cancel.

### Git command fails during execution
- Display the full error output to the user.
- Offer retry option (up to 2 attempts).
- Provide context-specific suggestions (e.g., `--no-verify` for hook failures).
- Maintain transparency — never hide errors.
- **Verify before retrying a commit**: always check `git log -1` first — a non-zero exit code can be a false negative (see the verification rule in Step 6). Only retry when no matching commit exists.

### User provides invalid input
- If user input doesn't match expected format (y/n, file paths, etc.), politely ask again with an example.
- Example: "输入无效，请输入 'y' 确认或 'n' 取消。"

### Scope ambiguity
- List 2-3 clear candidate scopes with brief explanations.
- Use `AskUserQuestion` to let user select the most appropriate scope.
- If user provides unexpected input, ask again.

### Subject too long
- Automatically compress to ≤72 characters.
- Show result and use `AskUserQuestion` to ask for approval with options for "y" (accept) and "e" (edit/regenerate).
- If user chooses `e`, allow them to provide a hint for regeneration in natural conversation.

---

## Best Practices Reminder

- **Stay factual**: Generate commit messages strictly from the diff. Do not infer business intent unless explicitly visible in code changes.
- **Be concise**: Avoid over-explaining. The subject and bullets should be scannable.
- **Respect user control**: Write operations (git add, git commit) require explicit confirmation using `AskUserQuestion`. Read-only context is pre-injected at skill load time and needs no confirmation.
- **Be helpful on failure**: Show errors clearly and offer actionable next steps.
- **Iterate freely**: In Step 6, allow unlimited regeneration attempts until the user is satisfied.
- **Clean up after yourself**:
  - Write the message with the `Write` tool to `/tmp/codebuddy-commit-msg.txt`.
  - Commit with `git commit -F /tmp/codebuddy-commit-msg.txt`, then delete the temp file.
  - Why not heredoc stdin (`git commit -F - <<'EOF' ...`):
    - zsh temp-file unlink gets sandbox-denied.
    - Proxied commands (`rtk git ...`) may also get denied (the proxy's history DB writes).
    - Either deny triggers a fail-closed re-execution, producing a false "nothing to commit" exit 1 after a successful commit.
  - The exit code is not trustworthy for commits — always verify with `git log -1`.
  - Never blind-retry a commit.

---

## Summary of User Experience

1. User triggers the skill explicitly (e.g., "开始提交" or "git commit").
2. Skill guides through 6 clear steps with confirmations at each stage.
3. User has full control to cancel, skip, or return to previous steps.
4. AI generates a professional English commit message based on actual code changes.
5. User can iterate on the message until satisfied (no regeneration limit).
6. Commit is executed only after explicit final confirmation.
7. Clear success/failure feedback with helpful error recovery options.

This creates a **safe, transparent, and user-friendly** commit workflow that produces high-quality, standardized commit messages.
