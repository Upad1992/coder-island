#!/bin/bash
#
# CodeArts 插件系统探针
#
# 目的：验证三件尚未定案的事（见 docs/codearts-investigation.md §5）
#   1. ~/.codeartsdoer/plugins/*.ts 是否真的被加载
#   2. permission.ask 的 input 字段与 output.status 取值域
#   3. 提问是否只有 question.asked 事件、没有可作答的钩子
#
# 探针是纯观察者：只往 /tmp/codearts-plugin-probe.log 追加日志，
# 不修改 output.status、不阻塞、不发起任何授权动作。
# 本脚本不会启动 codearts；跑会话是你自己的事。
#
# 用法：
#   scripts/probe-codearts.sh install [named|default]   # 写入探针插件，打印待办清单
#   scripts/probe-codearts.sh report     # 打印日志与统计
#   scripts/probe-codearts.sh uninstall  # 删除探针插件（保留日志）
#   scripts/probe-codearts.sh status     # 看目录状态与相关环境变量
#
set -euo pipefail

PLUGIN_DIR="${HOME}/.codeartsdoer/plugins"
LOG_FILE="/tmp/codearts-plugin-probe.log"
NONCE_FILE="/tmp/codearts-plugin-probe.nonce"

usage() {
  sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

die() { printf 'error: %s\n' "$1" >&2; exit 1; }

cmd_status() {
  printf 'plugin dir: %s\n' "$PLUGIN_DIR"
  if [ -d "$PLUGIN_DIR" ]; then
    printf 'exists: yes\n'
    ls -la "$PLUGIN_DIR" || true
  else
    printf 'exists: NO\n'
  fi
  printf '\n--- existing probe files\n'
  find "$PLUGIN_DIR" -maxdepth 1 -name 'ci-probe-*' -print 2>/dev/null || true
  printf '\n--- env (from this shell; codearts itself is started by its own wrapper)\n'
  printf 'SCENARIO=%s\nKERNEL_CONFIG_DIR=%s\nKERNEL_DATA_DIR=%s\nOPENCODE_CONFIG=%s\n' \
    "${SCENARIO:-<unset>}" "${KERNEL_CONFIG_DIR:-<unset>}" \
    "${KERNEL_DATA_DIR:-<unset>}" "${OPENCODE_CONFIG:-<unset>}"
  printf '\n--- cli binary\n'
  ls -l "${HOME}/.codeartsdoer/installers/bin/codearts" 2>/dev/null || printf 'not found\n'
}

cmd_install() {
  local nonce plugin_file existing style="${2:-default}"

  existing="$(find "$PLUGIN_DIR" -maxdepth 1 -name 'ci-probe-*' -print 2>/dev/null || true)"
  if [ -n "$existing" ]; then
    die "已有探针文件，先跑 uninstall：$existing"
  fi

  mkdir -p "$PLUGIN_DIR" || die "无法创建 $PLUGIN_DIR"
  [ -w "$PLUGIN_DIR" ] || die "$PLUGIN_DIR 不可写"

  nonce="$(date +%Y%m%d-%H%M%S)-$$-$((RANDOM))"
  plugin_file="$PLUGIN_DIR/ci-probe-$nonce.ts"

  # 全新日志，避免和上一次的残留行混淆；nonce 也会写进每一行
  : > "$LOG_FILE"
  printf '%s\n' "$nonce" > "$NONCE_FILE"

  cat > "$plugin_file" <<'PLUGIN_EOF'
// ci-probe — CodeArts 插件系统探针。纯观察者：只写日志，不改 output，不阻塞。
const PROBE_NONCE = "@@NONCE@@";
const PROBE_LOG = "/tmp/codearts-plugin-probe.log";
// 白名单事件记全量，其余只记事件名：message.part.delta 是流式的，全量打会写爆日志
const PROBE_FULL = [
  "permission.asked", "permission.replied", "question.asked",
  "question.replied", "question.rejected",
  "session.idle", "session.status", "session.error",
];
const PROBE_REPLY_REJECT = process.env.CI_PROBE_REPLY_REJECT === "1";
let PROBE_REPLIED = false;

function probeWrite(line) {
  try {
    require("node:fs").appendFileSync(
      PROBE_LOG,
      new Date().toISOString() + " " + PROBE_NONCE + " " + line + "\n"
    );
  } catch (error) {
    // 日志写不出来也绝不能抛：异常会被内核吞掉，我们就连证据都没了
  }
}

function probeSafe(value, depth) {
  if (depth > 6) return "[deep]";
  if (value === null || value === undefined) return value;
  const kind = typeof value;
  if (kind === "string") {
    return value.length > 1200
      ? value.slice(0, 1200) + "[+" + (value.length - 1200) + "]"
      : value;
  }
  if (kind === "number" || kind === "boolean") return value;
  if (kind === "bigint") return String(value);
  if (kind === "function") return "[fn]";
  if (Array.isArray(value)) {
    return value.slice(0, 40).map(function (item) {
      return probeSafe(item, depth + 1);
    });
  }
  if (value instanceof Error) {
    return {
      name: value.name,
      message: value.message,
      stack: String(value.stack).slice(0, 600),
    };
  }
  const out = {};
  let seen = 0;
  for (const key of Object.keys(value)) {
    seen += 1;
    if (seen > 40) {
      out["[more]"] = true;
      break;
    }
    try {
      out[key] = probeSafe(value[key], depth + 1);
    } catch (error) {
      out[key] = "[threw]";
    }
  }
  return out;
}

function probeRecord(tag, payload) {
  let text;
  try {
    text = JSON.stringify(probeSafe(payload, 0));
  } catch (error) {
    text = "[unstringifiable]";
  }
  if (text.length > 8000) text = text.slice(0, 8000) + "[truncated]";
  probeWrite(tag + " " + text);
}

// 顶层副作用：只要文件被 import 就会执行。没有这行 = 目录没生效或加载就崩了。
probeWrite(
  "eval pid=" + process.pid +
    " url=" + (typeof import.meta !== "undefined" && import.meta.url ? String(import.meta.url) : "[n/a]") +
    " scenario=" + process.env.SCENARIO +
    " kernel_config_dir=" + process.env.KERNEL_CONFIG_DIR +
    " kernel_data_dir=" + process.env.KERNEL_DATA_DIR +
    " replyRejectEnabled=" + PROBE_REPLY_REJECT
);

// 钩子工厂。ctx 是插件上下文，二进制里构造为
//   { client, project, worktree, directory, serverUrl, $ }
async function probeHooks(input) {
  probeWrite(
    "export-called keys=" + JSON.stringify(Object.keys(input || {})) +
      " hasClient=" + !!(input && input.client) +
      " directory=" + (input && input.directory) +
      " serverUrl=" + (input && input.serverUrl)
  );

  // 插件 ctx 里的 client 形状未知（.permission 取到 undefined），把原型链整个打出来
  try {
    const c = input && input.client;
    const p1 = c && Object.getPrototypeOf(c);
    const p2 = p1 && Object.getPrototypeOf(p1);
    probeRecord("client-introspect", {
      ctor: c && c.constructor && c.constructor.name,
      ownKeys: c ? Object.keys(c) : null,
      protoKeys: p1 ? Object.getOwnPropertyNames(p1) : null,
      proto2Keys: p2 ? Object.getOwnPropertyNames(p2) : null,
      permissionType: c ? typeof c.permission : "[no client]",
      questionType: c ? typeof c.question : "[no client]",
    });
  } catch (error) {
    probeWrite("client-introspect threw " + String(error).slice(0, 400));
  }

  // 传输层探针：对一个不存在的 permissionID 发一次回复。
  // 拿到 404 = HTTP 层是通的（这条 API 就可用）；ECONNREFUSED / TypeError = 传输不通。
  // 用假 ID，不可能改动任何权限状态，也不需要真实会话。
  try {
    const c = input && input.client;
    probeWrite(
      "api-probe method=" + (c ? typeof c.postSessionIdPermissionsPermissionId : "[no client]")
    );
    const resp = await c.postSessionIdPermissionsPermissionId({
      sessionID: "ses_probedoesnotexist",
      permissionID: "per_probedoesnotexist",
      response: "reject",
    });
    probeWrite("api-probe sent " + JSON.stringify(probeSafe(resp, 0)).slice(0, 500));
  } catch (error) {
    probeWrite("api-probe threw " + String(error).slice(0, 500));
  }

  const event = async (payload) => {
    try {
      const envelope = payload && payload.event ? payload.event : payload;
      const type = envelope && envelope.type;
      if (!type) {
        probeWrite("event-unknown keys=" + JSON.stringify(Object.keys(envelope || {})));
        return;
      }
      if (PROBE_FULL.indexOf(type) < 0) {
        probeWrite("event-summary " + type);
        return;
      }
      probeRecord("event " + type, envelope);

      // 可选写回验证：只用 reject。最坏结果是这次工具调用被拒，绝不会自动放行。
      // 这里**故意不靠 PROBE_REPLY_REJECT 提前短路**：环境变量没传进去时也要留一行，
      // 否则「什么都没发生」和「条件没满足」无法区分，白跑一次会话。
      if (type === "permission.asked") {
        const requestID = envelope.properties && envelope.properties.id;
        const sessionID = envelope.properties && envelope.properties.sessionID;
        if (!PROBE_REPLY_REJECT) {
          probeWrite("reply-reject disabled reason=CI_PROBE_REPLY_REJECT 未设置 requestID=" + requestID);
        } else if (!requestID) {
          probeWrite("reply-reject skipped: permission.asked 没有 id 字段");
        } else if (PROBE_REPLIED) {
          probeWrite("reply-reject skipped: 本进程已回过一次 requestID=" + requestID);
        } else {
          PROBE_REPLIED = true;
          try {
            const c = input.client;
            let via = "[none]";
            if (c && typeof c.postSessionIdPermissionsPermissionId === "function") {
              // 插件 ctx 里的 client 没有 permission 命名空间，但原型上有这个生成方法
              await c.postSessionIdPermissionsPermissionId({
                sessionID: sessionID,
                permissionID: requestID,
                response: "reject",
              });
              via = "sdk-postSessionIdPermissionsPermissionId";
            } else if (c && c.permission && typeof c.permission.reply === "function") {
              await c.permission.reply({ requestID: requestID, reply: "reject" });
              via = "sdk-permission";
            } else {
              const base = String(input.serverUrl || "http://localhost:4096/");
              const resp = await fetch(
                new URL("session/" + sessionID + "/permissions/" + requestID, base),
                {
                  method: "POST",
                  headers: { "Content-Type": "application/json" },
                  body: JSON.stringify({ response: "reject" }),
                }
              );
              via = "http " + resp.status;
            }
            probeWrite("reply-reject ok requestID=" + requestID + " via=" + via);
          } catch (error) {
            probeWrite("reply-reject failed requestID=" + requestID + " error=" + String(error).slice(0, 800));
          }
        }
      }
    } catch (error) {
      probeWrite("event-handler-threw " + String(error).slice(0, 500));
    }
  };

  return {
    event: event,

    "permission.ask": async (hookInput, hookOutput) => {
      probeRecord("permission.ask", {
        input: hookInput,
        outputDefault: hookOutput,
      });
      // 故意不改 output.status：保持 "ask"，让 TUI 正常弹窗，探针只记录
    },

    "tool.execute.before": async (hookInput) => {
      try {
        probeWrite("tool.before " + (hookInput && hookInput.tool));
      } catch (error) {
        /* 吞掉 */
      }
    },
  };
}

// 导出形式由 install 的第二个参数决定：
//   default -> export default { id:"ci-probe", async server(input){...} }  （二进制走这条）
//   named   -> export const CiProbe = async (input) => probeHooks(input)   （兜底）
@@EXPORT@@
PLUGIN_EOF

  # 导出形式：loader 是遍历所有 export 找 function，还是只认 default，
  # 静态看二进制还不能下定论，所以两种都留口子，一次不中就换另一种重跑。
  if [ "$style" = "named" ]; then
    export_line="export const CiProbe = async (input) => probeHooks(input);"
  else
    export_line='export default { id: "ci-probe", async server(input) { return probeHooks(input); } };'
  fi

  # heredoc 用引号包住，避免 TS 里的 ${} 被 shell 展开；占位符在这里注入
  sed -i '' "s|@@NONCE@@|${nonce}|" "$plugin_file"
  sed -i '' "s|@@EXPORT@@|${export_line}|" "$plugin_file"

  cat <<EOF

探针已安装：
  文件：$plugin_file
  nonce：$nonce
  日志：${LOG_FILE}（已清空，每行都带 nonce）

现在请你自己开一次 codearts 会话，建议在一个临时目录里跑，按顺序做：

  1. mkdir -p /tmp/ci-probe-repo && cd /tmp/ci-probe-repo
  2. 启动 codearts（正常交互式，不要用 -p / 不要嵌套 TUI）
  3. 随便问一句让它跑一轮          -> 看 session.idle / session.status
  4. 让它写个文件（edit/write）     -> 看 permission.ask 与 permission.asked，你在终端里正常允许
  5. 再让它写一次，这次点拒绝       -> 看 permission.replied 里的取值
  6. 让它问你一个问题              -> 看 question.asked / question.replied
  7. 退出

跑完执行：scripts/probe-codearts.sh report

可选第 8 步（写回验证，只在你想验通道时做）：
  带上环境变量重启一次：CI_PROBE_REPLY_REJECT=1 codearts
  然后触发一次权限请求，看日志里 reply-reject ok 还是 failed
  —— 只用 reject，不做任何自动放行

卸载：scripts/probe-codearts.sh uninstall
EOF
}

cmd_report() {
  local nonce=""
  [ -f "$NONCE_FILE" ] && nonce="$(head -1 "$NONCE_FILE")"

  if [ ! -s "$LOG_FILE" ]; then
    printf '日志为空：%s\n' "$LOG_FILE"
    printf '说明探针文件没有被加载。对照 §5 判据：这是「目录不对」或「加载即崩」。\n'
    printf '下一步：确认 ~/.codeartsdoer/plugins/ 下确有文件，且 codearts 是在该目录或其项目目录下启动的。\n'
    exit 1
  fi

  printf '=== 本次 run nonce: %s\n\n' "${nonce:-<未知，用 install 重建>}"

  printf '=== 统计（标签 -> 次数）\n'
  # 去掉时间戳与 nonce，只留标签
  sed -E 's/^[0-9T:.\-]+Z [^ ]+ //' "$LOG_FILE" \
    | awk '{ if ($1 == "event") print $1" "$2; else print $1 }' \
    | sort | uniq -c | sort -rn
  printf '\n'

  printf '=== 全部日志（%s 行）\n' "$(wc -l < "$LOG_FILE" | tr -d ' ')"
  cat "$LOG_FILE"
}

cmd_uninstall() {
  local found
  found="$(find "$PLUGIN_DIR" -maxdepth 1 -name 'ci-probe-*' -print 2>/dev/null || true)"
  if [ -z "$found" ]; then
    printf '没有探针文件\n'
  else
    printf '%s\n' "$found" | while IFS= read -r path; do
      rm -f "$path"
      printf 'removed: %s\n' "$path"
    done
  fi
  rm -f "$NONCE_FILE"
  printf '\n日志保留在：%s（这是证据，需要时再删）\n' "$LOG_FILE"
}

case "${1:-}" in
  install)   cmd_install "$@" ;;
  report)    cmd_report ;;
  uninstall) cmd_uninstall ;;
  status)    cmd_status ;;
  *)         usage; exit 1 ;;
esac
