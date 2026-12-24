#!/usr/bin/env bash
# フックと CI のスクリプトの動作確認。
# 使い方: bash tests/run-hooks-test.sh   （jq 不要。Git Bash でも動く。ネットワークに出ない）
# gstack には触らない（一時 HOME・偽の git / setup / gstack-config で動かす）。

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOOKS="$ROOT/plugins/mitsuishi-dev/hooks"
export CLAUDE_PLUGIN_ROOT="$ROOT/plugins/mitsuishi-dev"
OLD_VAR="MITSUISHI_ALLOW""_PLANNER_EDIT"   # 2.1 までの停止の変数（撤去済み。効かないことを確かめる）
unset MITSUISHI_HOOKS_OFF "$OLD_VAR" GSTACK_DIR MITSUISHI_GSTACK_TIMEOUT GIT_DIR GIT_WORK_TREE

PASS=0; FAIL=0; SKIP=0
ok()   { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
ng()   { FAIL=$((FAIL + 1)); printf 'NG   %s\n' "$1"; [ -n "$2" ] && printf '     %s\n' "$2"; }
skip() { SKIP=$((SKIP + 1)); printf 'skip %s（%s）\n' "$1" "$2"; }
t()    { if eval "$2"; then ok "$1"; else ng "$1" "$3"; fi; }

# JSON の文字列に埋め込む（\ と " を逃がす）
jstr() { local s="$1"; s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; printf '%s' "$s"; }
now() { date +%s; }

IS_WIN=0
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) IS_WIN=1 ;; esac

TMP=$(mktemp -d 2>/dev/null || { d="${TMPDIR:-/tmp}/mhooks.$$"; mkdir -p "$d"; echo "$d"; })
trap 'rm -rf "$TMP" 2>/dev/null' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
HLOG="$HOME/.claude/mitsuishi-dev/hooks.log"
# 社内の決まりは既定で無効。既存のテストは session_id "t" で宣言した（/mitsuishi-dev:workflow の印がある）状態で確かめる
FULLD="$HOME/.claude/mitsuishi-dev/full"
mkdir -p "$FULLD"; : >"$FULLD/t"

REAL_GIT=$(command -v git)
export REAL_GIT
REPO="$TMP/repo"; "$REAL_GIT" init -q "$REPO"
OUTSIDE="$TMP/outside"; mkdir -p "$OUTSIDE"
PIN=$(sed -n 's/.*"sha": *"\([0-9a-f]\{40\}\)".*/\1/p' "$CLAUDE_PLUGIN_ROOT/pins.json")

# check <名前> <フック> <期待 deny|allow> <入力 JSON> [環境変数=値 ...]  （出力は LAST_OUT）
check() {
  local name="$1" hook="$2" want="$3" input="$4"; shift 4
  local got
  LAST_OUT=$(printf '%s' "$input" | env "$@" bash "$HOOKS/$hook" 2>&1)
  if printf '%s' "$LAST_OUT" | grep -q '"permissionDecision":"deny"'; then got=deny; else got=allow; fi
  if [ "$got" = "$want" ]; then ok "$name"; else ng "$name（期待 $want、結果 $got）" "$LAST_OUT"; fi
}
reason() { printf '%s' "$LAST_OUT" | sed -n 's/.*"permissionDecisionReason":"\(.*\)"}}$/\1/p'; }
log_has() { grep -q "$1" "$HLOG" 2>/dev/null; }

SID='"session_id":"t","transcript_path":"/tmp/t.jsonl","hook_event_name":"PreToolUse"'
SUB='"agent_id":"a123","agent_type":"executor",'
TS=$(jstr "$REPO/src/a.ts")
W="{$SID,\"cwd\":\"$(jstr "$REPO")\",\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$TS\",\"content\":\"export const a = 1;\\n\"}}"

echo "── guard-planner-edit ──"
check "git の中の .ts Write は拒否" guard-planner-edit deny "$W"
R=$(reason)
t "拒否文は 3 行（識別子・止めたもの・利用者に相談）" \
  '[ "$(printf "%s" "$R" | grep -o "\\\\n" | wc -l | tr -d " ")" = 2 ] && printf "%s" "$R" | grep -q "^\[MITSUISHI-EDIT-001\]" && printf "%s" "$R" | grep -q "止めたもの: Write で .*a.ts（変更 1 行、メインが直せる上限は 2 行・300 バイト）" && printf "%s" "$R" | grep -q "自分で止めずに利用者に相談する" && printf "%s" "$R" | grep -q "フックに止められたとき"' "$R"
t "拒否文に止め方（環境変数）を書かない" '! printf "%s" "$R" | grep -q "MITSUISHI_HOOKS_OFF"' "$R"
t "拒否は hooks.log に 1 行（時刻・フック・識別子・ツール・対象）" \
  'tail -n 1 "$HLOG" | awk -F"\t" "NF==5 && \$2==\"planner-edit\" && \$3==\"MITSUISHI-EDIT-001\" && \$4==\"Write\"" | grep -q a.ts'
check "git の中の .md Write は許可" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$REPO/docs/plan.md")\",\"content\":\"# 計画\\n\\n本文\\n\"}}"
for f in VERSION CHANGELOG TODOS CHANGELOG.md TODOS.md TODOS.txt version.txt README.markdown; do
  check "文書（$f）は許可" guard-planner-edit allow \
    "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$REPO/$f")\",\"content\":\"a\\nb\\nc\\n\"}}"
done
for f in src/todos.ts src/changelog.js changelog-old.txt VERSION.json TODOS.ts versions.txt; do
  check "文書に見える名前のコード（$f）は拒否" guard-planner-edit deny \
    "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$REPO/$f")\",\"content\":\"a\\nb\\nc\\n\"}}"
done
check "2 行 Edit は許可" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$TS\",\"old_string\":\"a\\nb\",\"new_string\":\"a\\nc\\n\",\"replace_all\":false}}"
check "3 行 Edit は拒否" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$TS\",\"old_string\":\"a\\nb\",\"new_string\":\"a\\nb\\nc\",\"replace_all\":false}}"
t "3 行 Edit の拒否文に行数と上限" 'reason | grep -q "変更 3 行、メインが直せる上限は 2 行"'
check "replace_all の Edit は拒否" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$TS\",\"old_string\":\"a\",\"new_string\":\"b\",\"replace_all\":true}}"
check "サブエージェント内の Edit は許可" guard-planner-edit allow \
  "{$SID,$SUB\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$TS\",\"old_string\":\"a\\nb\\nc\\nd\",\"new_string\":\"x\\ny\\nz\\nw\"}}"
check "本文に agent_id の文字があっても拒否（なりすまし）" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$TS\",\"content\":\"{\\\"agent_id\\\": \\\"x\\\"}\"}}"
check "\\\" を含む 1 行 Edit は許可" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$TS\",\"old_string\":\"say(\\\"a\\\\n\\\")\",\"new_string\":\"say(\\\"b\\\\n\\\")\"}}"
# rep <文字列> <回数> : 繰り返してつなぐ（文字列に本物の改行を含めない）
rep() { [ "$2" -gt 0 ] && yes "$1" | head -n "$2" | tr -d '\n'; }
check "1 行 300 バイトの Edit は許可" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$TS\",\"old_string\":\"$(rep a 300)\",\"new_string\":\"$(rep b 300)\"}}"
check "1 行 301 バイトの Edit は拒否（2 行の例外は 300 バイトまで）" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$TS\",\"old_string\":\"a\",\"new_string\":\"$(rep b 301)\"}}"
t "バイト数の拒否文に上限" 'reason | grep -q "300 バイト"' "$(reason)"
check "\\u を含む 1 行 Edit はデコードしたバイト数で判定（100 文字の あ = 300 バイトは許可）" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$TS\",\"old_string\":\"a\",\"new_string\":\"$(rep 'あ' 100)\"}}"
check "\\u を含む 1 行 Edit（101 文字の あ = 303 バイト）は拒否" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$TS\",\"old_string\":\"a\",\"new_string\":\"$(rep 'あ' 101)\"}}"
check "MultiEdit 合計 302 バイト（各 151）は拒否" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"MultiEdit\",\"tool_input\":{\"file_path\":\"$TS\",\"edits\":[{\"old_string\":\"a\",\"new_string\":\"$(rep b 151)\"},{\"old_string\":\"c\",\"new_string\":\"$(rep d 151)\"}]}}"
check "MultiEdit 合計 2 行は許可" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"MultiEdit\",\"tool_input\":{\"file_path\":\"$TS\",\"edits\":[{\"old_string\":\"a\",\"new_string\":\"b\"},{\"old_string\":\"c\",\"new_string\":\"d\"}]}}"
check "MultiEdit 合計 3 行は拒否" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"MultiEdit\",\"tool_input\":{\"file_path\":\"$TS\",\"edits\":[{\"old_string\":\"a\\nb\",\"new_string\":\"b\"},{\"old_string\":\"c\",\"new_string\":\"d\"}]}}"
check "MultiEdit の replace_all は拒否" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"MultiEdit\",\"tool_input\":{\"file_path\":\"$TS\",\"edits\":[{\"old_string\":\"a\",\"new_string\":\"b\",\"replace_all\":true}]}}"
check "NotebookEdit は拒否" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"NotebookEdit\",\"tool_input\":{\"notebook_path\":\"$(jstr "$REPO/a.ipynb")\",\"new_source\":\"x\"}}"

# Claude の設定とエージェント定義（MITSUISHI-EDIT-002。git の内外・行数に関係なく止める）
E1() { printf '{%s,%s"cwd":"%s","tool_name":"Edit","tool_input":{"file_path":"%s","old_string":"a","new_string":"b"}}' "$SID" "$2" "$(jstr "${3:-$OUTSIDE}")" "$(jstr "$1")"; }
check "git の中の .claude/settings.json の 1 行 Edit は拒否" guard-planner-edit deny "$(E1 "$REPO/.claude/settings.json")"
t "設定の拒否文は MITSUISHI-EDIT-002 で 3 行" 'reason | grep -q "^\[MITSUISHI-EDIT-002\]" && [ "$(reason | grep -o "\\\\n" | wc -l | tr -d " ")" = 2 ] && ! reason | grep -q MITSUISHI_HOOKS_OFF' "$(reason)"
t "設定の拒否は hooks.log に 1 行" 'tail -n 1 "$HLOG" | grep -q "planner-edit	MITSUISHI-EDIT-002	Edit"'
check "git の外の .claude/settings.local.json も拒否" guard-planner-edit deny "$(E1 "$OUTSIDE/.claude/settings.local.json")"
check "~/.claude/settings.json も拒否" guard-planner-edit deny "$(E1 "$HOME/.claude/settings.json")"
check "相対パス .claude/settings.json（cwd は git の外）も拒否" guard-planner-edit deny "$(E1 ".claude/settings.json")"
check "大文字の .Claude/Settings.JSON も拒否" guard-planner-edit deny "$(E1 "$OUTSIDE/.Claude/Settings.JSON")"
check ".claude/agents/ の下の .md も拒否" guard-planner-edit deny "$(E1 "$OUTSIDE/.claude/agents/foo.md")"
mkdir -p "$OUTSIDE/myplugin/.claude-plugin"
check "プラグインの agents/ の下（.claude-plugin がある）も拒否" guard-planner-edit deny "$(E1 "$OUTSIDE/myplugin/agents/x.md")"
check "~/.claude/plugins/ の下のプラグインの agents/ も拒否" guard-planner-edit deny "$(E1 "$HOME/.claude/plugins/cache/m/p/1.0.0/agents/x.md")"
check "プラグインでない docs/agents/ の .md は許可" guard-planner-edit allow "$(E1 "$OUTSIDE/docs/agents/x.md")"
check ".claude/ の settings 以外の JSON（git の外）は許可" guard-planner-edit allow "$(E1 "$OUTSIDE/.claude/launch.json")"
check ".claude ではない claude/settings.json（git の外）は許可" guard-planner-edit allow "$(E1 "$OUTSIDE/claude/settings.json")"
check "サブエージェント内の .claude/settings.json の編集は許可" guard-planner-edit allow "$(E1 "$REPO/.claude/settings.json" "$SUB")"
if command -v cygpath >/dev/null 2>&1; then
  check "Windows 形式（\\ 区切り）の .claude\\settings.json も拒否" guard-planner-edit deny "$(E1 "$(cygpath -w "$OUTSIDE")\\.claude\\settings.json")"
fi
# 判定の前にパスを正規化する（// ・/./・..・末尾のドットと空白・: 以降の代替データストリーム・大文字小文字）
check ".claude/./agents/x.md も拒否" guard-planner-edit deny "$(E1 "$OUTSIDE/.claude/./agents/x.md")"
t "正規化して止めたものは MITSUISHI-EDIT-002" 'reason | grep -q "^\[MITSUISHI-EDIT-002\]"' "$(reason)"
check ".claude//agents/x.md も拒否" guard-planner-edit deny "$(E1 "$OUTSIDE/.claude//agents/x.md")"
check ".claude/agentsX/../agents/x.md も拒否（.. をつぶす）" guard-planner-edit deny "$(E1 "$OUTSIDE/.claude/agentsX/../agents/x.md")"
check "大文字の .CLAUDE/AGENTS/x.md も拒否" guard-planner-edit deny "$(E1 "$OUTSIDE/.CLAUDE/AGENTS/x.md")"
check "末尾にドットのある settings.json. も拒否" guard-planner-edit deny "$(E1 "$OUTSIDE/.claude/settings.json.")"
check "末尾に空白のある settings.json␣ も拒否" guard-planner-edit deny "$(E1 "$OUTSIDE/.claude/settings.json ")"
check "代替データストリームの settings.json::\$DATA も拒否" guard-planner-edit deny "$(E1 "$OUTSIDE/.claude/settings.json::\$DATA")"
check "git の .git/hooks/pre-commit も拒否（git の中）" guard-planner-edit deny "$(E1 "$REPO/.git/hooks/pre-commit")"
t ".git の下は MITSUISHI-EDIT-002" 'reason | grep -q "^\[MITSUISHI-EDIT-002\]"' "$(reason)"
check ".git/config も拒否（git の外の .git）" guard-planner-edit deny "$(E1 "$OUTSIDE/x/.git/config")"
check "~/.claude/plugins/ の下の hooks.json も拒否" guard-planner-edit deny "$(E1 "$HOME/.claude/plugins/cache/m/p/1.0.0/hooks/hooks.json")"
check "~/.claude/plugins/ の下の .md も拒否（文書の例外より先）" guard-planner-edit deny "$(E1 "$HOME/.claude/plugins/cache/m/p/1.0.0/skills/s/SKILL.md")"
check ".mcp.json も拒否" guard-planner-edit deny "$(E1 "$OUTSIDE/proj/.mcp.json")"
check "~/.claude.json も拒否" guard-planner-edit deny "$(E1 "$HOME/.claude.json")"
check "相対パス ../.claude.json（cwd から解決）も拒否" guard-planner-edit deny "$(E1 "../.claude.json" "" "$OUTSIDE/sub")"
check ".gitignore は許可（git の外）" guard-planner-edit allow "$(E1 "$OUTSIDE/.gitignore")"
check "mcp.json（先頭のドットなし）は許可（git の外）" guard-planner-edit allow "$(E1 "$OUTSIDE/mcp.json")"
PSELF="$TMP/plugin-self"; cp -R "$CLAUDE_PLUGIN_ROOT" "$PSELF"
check "このプラグイン自身のフォルダの下（hooks/lib/common.sh）も拒否" guard-planner-edit deny "$(E1 "$PSELF/hooks/lib/common.sh")" CLAUDE_PLUGIN_ROOT="$PSELF"
check "このプラグイン自身のフォルダの下の文書（MODELS.md）も拒否" guard-planner-edit deny "$(E1 "$PSELF/MODELS.md")" CLAUDE_PLUGIN_ROOT="$PSELF"
check "このプラグイン自身のフォルダを .. で指しても拒否" guard-planner-edit deny "$(E1 "$PSELF/x/../pins.json")" CLAUDE_PLUGIN_ROOT="$PSELF"
check "プラグインのフォルダの隣（名前の前方一致）は許可" guard-planner-edit allow "$(E1 "${PSELF}2/a.ts")" CLAUDE_PLUGIN_ROOT="$PSELF"
if command -v cygpath >/dev/null 2>&1; then
  check "このプラグイン自身のフォルダ（C:\\ 形式・大文字）も拒否" guard-planner-edit deny "$(E1 "$(cygpath -w "$PSELF" | tr 'a-z' 'A-Z')\\HOOKS\\guard-subagent")" CLAUDE_PLUGIN_ROOT="$PSELF"
fi
LONGP="$OUTSIDE/$(rep a 4200)/x.ts"
check "切り詰められたパス（4096 文字超）は止める（git の外でも）" guard-planner-edit deny "$(E1 "$LONGP")"
t "切り詰めたパスは MITSUISHI-EDIT-002" 'reason | grep -q "^\[MITSUISHI-EDIT-002\]"' "$(reason | head -c 300)"

# 計画の作業用ファイル（.gstack/tmp/ の下）は EDIT-001 で止めない
WF() { printf '{%s,"cwd":"%s","tool_name":"Write","tool_input":{"file_path":"%s","content":"a\\nb\\nc\\n"}}' "$SID" "$(jstr "$REPO")" "$(jstr "$1")"; }
for f in .gstack/tmp/gate.json app/.gstack/tmp/autoplan/tasks-1.jsonl .gstack/tmp/mock.html; do
  check "$f の Write は許可（絶対パス）" guard-planner-edit allow "$(WF "$REPO/$f")"
  check "$f の Write は許可（相対パス）" guard-planner-edit allow "$(WF "$f")"
done
for f in .gstack/tmp/../../src/a.ts .gstack/plans/a.json .gstack/tmp x.gstack/tmp/a.ts .gstack/tmpx/a.ts gstack/tmp/a.ts; do
  check "$f の Write は拒否" guard-planner-edit deny "$(WF "$REPO/$f")"
  t "  識別子は EDIT-001" 'reason | grep -q "^\[MITSUISHI-EDIT-001\]"' "$(reason)"
done
check ".gstack/tmp の下の .claude/settings.json は拒否" guard-planner-edit deny "$(WF "$REPO/.gstack/tmp/.claude/settings.json")"
t "  識別子は EDIT-002" 'reason | grep -q "^\[MITSUISHI-EDIT-002\]"' "$(reason)"
check ".gstack/tmp の下でも切り詰めたパスは拒否" guard-planner-edit deny "$(WF "$REPO/.gstack/tmp/$(rep a 4200).ts")"

# git の判定
check "git の外（CSV の Write）は許可" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$OUTSIDE/data.csv")\",\"content\":\"a,b\\n1,2\\n3,4\\n\"}}"
check "git の外の存在しない深いパスは許可" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$OUTSIDE/a/b/c/d/e/f/g.ts")\",\"content\":\"x\\ny\\nz\"}}"
DEEP="$REPO"; for i in $(seq 1 20); do DEEP="$DEEP/d$i"; done
check "git の中の存在しない深いパス（20 段）は拒否" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$DEEP/a.ts")\",\"content\":\"x\"}}"
DEEP="$REPO"; for i in $(seq 1 70); do DEEP="$DEEP/d$i"; done
check "65 段より深い存在しないパスは上限で打ち切って許可" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$DEEP/a.ts")\",\"content\":\"x\"}}"
t "上限の打ち切りは hooks.log に失敗として 1 行" 'tail -n 1 "$HLOG" | grep -q "MITSUISHI-FAIL-GIT"'
check "相対パスは入力の cwd から判定（git の中は拒否）" guard-planner-edit deny \
  "{$SID,\"cwd\":\"$(jstr "$REPO")\",\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"src/a.ts\",\"content\":\"x\"}}"
check "相対パスで cwd が git の外なら許可" guard-planner-edit allow \
  "{$SID,\"cwd\":\"$(jstr "$OUTSIDE")\",\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"src/a.ts\",\"content\":\"x\"}}"
check "UNC 形式（存在しないサーバ）は許可" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"\\\\\\\\nonexistent.invalid\\\\share\\\\a.ts\",\"content\":\"x\"}}"
if command -v cygpath >/dev/null 2>&1; then
  WREPO=$(cygpath -w "$REPO")
  check "Windows 形式（C:\\...）の git の中は拒否" guard-planner-edit deny \
    "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$WREPO\\src\\a.ts")\",\"content\":\"x\"}}"
  check "Windows 形式の git の外は許可" guard-planner-edit allow \
    "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$(cygpath -w "$OUTSIDE")\\a.ts")\",\"content\":\"x\"}}"
  check "Windows 形式・/ 区切り（C:/...）の git の中は拒否" guard-planner-edit deny \
    "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$(cygpath -m "$REPO")/src/a.ts")\",\"content\":\"x\"}}"
else
  skip "Windows 形式のパス" "cygpath が無い（Windows 以外）"
fi
mkdir -p "$REPO/日本語フォルダ"
check "日本語パスの .ts（git の中）は拒否" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$REPO/日本語フォルダ/計算.ts")\",\"content\":\"x\"}}"
check "日本語パスの .md は許可" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$REPO/日本語フォルダ/計画.md")\",\"content\":\"x\\ny\\nz\"}}"
check "\\u を含むパス（git の中）は拒否" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$REPO")/src/\\u30c6\\u30b9\\u30c8.ts\",\"content\":\"\\u0041\\nB\\nC\"}}"
check "\\u を含む 2 行 Edit は許可（行数を誤らない）" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$TS\",\"old_string\":\"\\u3042\\n\\u3044\",\"new_string\":\"\\u3046\\\\n\\u3048\\n\"}}"
check "制御文字を含むパスも拒否" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$REPO")/src/a\\nb\\u0001c.ts\",\"content\":\"x\"}}"
t "拒否文のパスから改行・制御文字を落とす" '! reason | grep -q "a\\\\nb" && [ "$(reason | grep -o "\\\\n" | wc -l | tr -d " ")" = 2 ]' "$(reason)"
BIG=$(head -c 1000000 /dev/zero | tr '\0' 'a')
S0=$(now)
check "1MB の Write も読めて拒否" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$TS\",\"content\":\"$BIG\"}}"
t "1MB の入力を 10 秒以内に判定" '[ $(( $(now) - S0 )) -le 10 ]' "$(( $(now) - S0 )) 秒"
unset BIG
# 入力全体を一括で読む（gawk は RS = "^$"。ほかの awk は 1 行ずつ）。改行の多い入力（整形した JSON・CRLF）も同じに読む
t "json-flatten.awk は gawk で入力を一括で読む（RS = \"^\$\"）" 'grep -q "if (\"version\" in PROCINFO) { RS = \"^\\$\"" "$HOOKS/lib/json-flatten.awk"'
PRETTY=$(printf '{\r\n  "session_id": "t",\r\n  "tool_name": "Write",\r\n  "tool_input": {\r\n    "file_path": "%s",\r\n    "content": "a\\nb\\nc"\r\n  }\r\n}\r\n' "$TS")
check "整形した JSON（CRLF・複数行）も読めて拒否（3 行）" guard-planner-edit deny "$PRETTY"
t "整形した JSON の行数を正しく数える" 'reason | grep -q "変更 3 行"' "$(reason)"
if awk --version 2>/dev/null | grep -q "GNU Awk"; then
  A1=$(printf '%s' "$PRETTY" | LC_ALL=C awk -f "$HOOKS/lib/json-flatten.awk")
  A2=$(printf '%s' "$PRETTY" | LC_ALL=C awk --posix -f "$HOOKS/lib/json-flatten.awk" 2>/dev/null)
  t "gawk の一括読みと POSIX の 1 行ずつで同じ結果" '[ -n "$A1" ] && [ "$A1" = "$A2" ]' "$A1 / $A2"
fi
# 大きな文字列の速い経路（\\ と \" と \n が混ざっても行数を誤らない）
BIG=$(rep 'ab\\\\c\"d\n' 120000)
S0=$(now)
check "1MB・12 万行の Write も読めて拒否" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$TS\",\"content\":\"$BIG\"}}"
t "12 万行の行数を正しく数え、10 秒以内" 'reason | grep -q "変更 120000 行" && [ $(( $(now) - S0 )) -le 10 ]' "$(reason | head -c 300) $(( $(now) - S0 )) 秒"
BIG=$(rep 'x\\\\' 70000)
check "末尾が \\\\ の大きな文字列も閉じ引用符を見つける（1 行）" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$TS\",\"content\":\"$BIG\",\"x\":\"y\"}}"
t "末尾が \\\\ の大きな文字列は 1 行" 'reason | grep -q "変更 1 行"' "$(reason | head -c 300)"
unset BIG
# パスは切り詰めない（512 文字目で .md に見える位置があっても全体で判定）
P512="$REPO/"; P512="$P512$(rep a $(( 509 - ${#P512} ))).md"
check "512 文字で切ると .md に見えるパスも、全体（.ts）で判定して拒否" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$P512/x.ts")\",\"content\":\"x\"}}"
PLONG="$REPO/"; PLONG="$PLONG$(rep a $(( 4093 - ${#PLONG} ))).md"
check "切り詰めたパス（4096 文字超）は文書の例外に入れない" guard-planner-edit deny \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$(jstr "$PLONG/$(rep b 200).ts")\",\"content\":\"x\"}}"
check "文字列の中の生の改行（不正な JSON）は読めないとして許可" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$TS\",\"content\":\"a
b\"}}"
t "生の改行は hooks.log に FAIL-JSON" 'tail -n 1 "$HLOG" | grep -q "MITSUISHI-FAIL-JSON"'
check "文字列の中の生のタブ（不正な JSON）は読めないとして許可" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$TS\",\"content\":\"a$(printf '\t')b\"}}"
check "生の制御文字（0x01）は読めないとして許可" guard-planner-edit allow \
  "{$SID,\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$TS\",\"content\":\"a$(printf '\001')b\"}}"
if command -v cygpath >/dev/null 2>&1; then
  OUT=$(printf '%s' "$W" | bash "$(cygpath -w "$HOOKS/guard-planner-edit")" 2>&1)
  t "Windows 形式のパス（C:\\...）で起動しても lib を読んで拒否" 'printf "%s" "$OUT" | grep -q MITSUISHI-EDIT-001' "$OUT"
fi
check "壊れた JSON は許可" guard-planner-edit allow '{"tool_name": "Wri'
t "壊れた JSON は hooks.log に失敗として 1 行" 'tail -n 1 "$HLOG" | grep -q "MITSUISHI-FAIL-JSON"'

# git の判定の失敗
FAKEDUB="$TMP/fake-dubious"; mkdir -p "$FAKEDUB"
cat >"$FAKEDUB/git" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$(dirname "$0")/calls"
echo "fatal: detected dubious ownership in repository at '/x'" >&2
exit 128
EOF
chmod +x "$FAKEDUB/git"
check "rev-parse が失敗（dubious ownership 相当）なら許可" guard-planner-edit allow "$W" PATH="$FAKEDUB:$PATH"
t "その失敗は hooks.log に 1 行（ガードが黙って無効にならない）" 'tail -n 1 "$HLOG" | grep -q "MITSUISHI-FAIL-GIT.*dubious ownership"'
t "git に safe.directory='*' を渡す" 'grep -q "^-c safe.directory=\* -C .* rev-parse --is-inside-work-tree" "$FAKEDUB/calls"' "$(cat "$FAKEDUB/calls" 2>/dev/null)"

# git が無い PATH
NOGIT="$TMP/nogit-bin"; mkdir -p "$NOGIT"
if [ "$IS_WIN" = 1 ]; then
  NOGIT_PATH="/usr/bin"
else
  for f in /usr/local/bin/* /usr/bin/* /bin/*; do
    n="${f##*/}"; [ "$n" = git ] && continue
    [ -e "$NOGIT/$n" ] || ln -s "$f" "$NOGIT/$n" 2>/dev/null
  done
  NOGIT_PATH="$NOGIT"
fi
if PATH="$NOGIT_PATH" command -v git >/dev/null 2>&1; then
  skip "git が無いとき" "git を外した PATH を作れない"
else
  check "git が無いときは許可" guard-planner-edit allow "$W" PATH="$NOGIT_PATH"
  t "git が無いことは hooks.log に 1 行" 'tail -n 1 "$HLOG" | grep -q "MITSUISHI-FAIL-GIT.*git が無い"'
fi

# lib を読めない
mkdir -p "$TMP/nolib/hooks"; cp "$HOOKS/guard-planner-edit" "$HOOKS/guard-subagent" "$TMP/nolib/hooks/"
OUT=$(printf '%s' "$W" | bash "$TMP/nolib/hooks/guard-planner-edit" 2>&1)
t "lib を読めないときは許可" '! printf "%s" "$OUT" | grep -q deny'
t "lib を読めないことは hooks.log に 1 行" 'tail -n 1 "$HLOG" | grep -q "planner-edit	MITSUISHI-FAIL-LIB"'

# 停止
check "MITSUISHI_HOOKS_OFF=1 で全部止まる" guard-planner-edit allow "$W" MITSUISHI_HOOKS_OFF=1
check "MITSUISHI_HOOKS_OFF=all で全部止まる" guard-planner-edit allow "$W" MITSUISHI_HOOKS_OFF=all
check "MITSUISHI_HOOKS_OFF=planner-edit でこのフックが止まる" guard-planner-edit allow "$W" MITSUISHI_HOOKS_OFF=planner-edit
check "MITSUISHI_HOOKS_OFF=' Subagent , Planner-Edit '（空白・大文字）を正規化" guard-planner-edit allow "$W" "MITSUISHI_HOOKS_OFF= Subagent , Planner-Edit "
check "MITSUISHI_HOOKS_OFF=subagent では編集ガードは動く" guard-planner-edit deny "$W" MITSUISHI_HOOKS_OFF=subagent
check "MITSUISHI_HOOKS_OFF=session-start,subagent では編集ガードは動く" guard-planner-edit deny "$W" MITSUISHI_HOOKS_OFF=session-start,subagent
check "MITSUISHI_HOOKS_OFF の未知の値は全部止める" guard-planner-edit allow "$W" MITSUISHI_HOOKS_OFF=yes
check "MITSUISHI_HOOKS_OFF の値に * があっても展開しない（未知として全部止める）" guard-planner-edit allow "$W" "MITSUISHI_HOOKS_OFF=*"
check "MITSUISHI_HOOKS_OFF が空なら動く" guard-planner-edit deny "$W" MITSUISHI_HOOKS_OFF=
for v in 0 false no off none ' OFF ' False; do
  check "MITSUISHI_HOOKS_OFF='$v' は「止めない」" guard-planner-edit deny "$W" "MITSUISHI_HOOKS_OFF=$v"
done
check "MITSUISHI_HOOKS_OFF=none,planner-edit はこのフックを止める" guard-planner-edit allow "$W" MITSUISHI_HOOKS_OFF=none,planner-edit
check "2.1 までの停止の変数（…_ALLOW_PLANNER_EDIT=1）ではもう止まらない" guard-planner-edit deny "$W" "$OLD_VAR=1"

echo "── guard-subagent ──"
A() { printf '{%s,%s"tool_name":"%s","tool_input":{"description":"d","prompt":"p","subagent_type":"%s"%s}}' "$SID" "$1" "$2" "$3" "${4:+,\"model\":\"$4\"}"; }
check "サブエージェント内の Agent は拒否" guard-subagent deny "$(A "$SUB" Agent executor)"
t "再委託の拒否文に識別子・呼んだ側・subagent_type・model" \
  'reason | grep -q "^\[MITSUISHI-AGENT-001\]" && reason | grep -q "呼んだ側 executor → subagent_type executor（model 指定なし）" && [ "$(reason | grep -o "\\\\n" | wc -l | tr -d " ")" = 2 ]' "$(reason)"
check "メインから executor に model=fable は拒否" guard-subagent deny "$(A "" Agent executor fable)"
t "最上位の拒否文に識別子・subagent_type・model・当たった別名" \
  'reason | grep -q "^\[MITSUISHI-AGENT-002\]" && reason | grep -q "subagent_type executor に model fable（MODELS.md の 別名 fable に当たる）" && reason | grep -q "自分で止めずに利用者に相談する" && ! reason | grep -q "MITSUISHI_HOOKS_OFF"' "$(reason)"
t "拒否は hooks.log に 1 行" 'tail -n 1 "$HLOG" | grep -q "subagent	MITSUISHI-AGENT-002	Agent	executor model=fable"'
check "ui-executor に model=fable は拒否" guard-subagent deny "$(A "" Agent ui-executor fable)"
check "mitsuishi-dev:executor に model=best は拒否" guard-subagent deny "$(A "" Agent mitsuishi-dev:executor best)"
check "executor に model=BEST（大文字）は拒否" guard-subagent deny "$(A "" Agent executor BEST)"
check "executor に正式名 claude-fable-5 は拒否（前方一致）" guard-subagent deny "$(A "" Agent executor claude-fable-5)"
t "前方一致の拒否文に当たった前方一致" 'reason | grep -q "前方一致 claude-fable-"' "$(reason)"
check "executor に正式名 Claude-Fable-5-20261101（大文字）は拒否" guard-subagent deny "$(A "" Task executor Claude-Fable-5-20261101)"
check "advisor に model=fable は許可" guard-subagent allow "$(A "" Agent advisor fable)"
check "mitsuishi-dev:advisor（Task）に model=fable は許可" guard-subagent allow "$(A "" Task mitsuishi-dev:advisor fable)"
check "advisor に正式名 claude-fable-5 は許可" guard-subagent allow "$(A "" Agent advisor claude-fable-5)"
check "executor に model=sonnet は許可" guard-subagent allow "$(A "" Agent executor sonnet)"
check "executor に claude-opus-5-5 は許可" guard-subagent allow "$(A "" Agent executor claude-opus-5-5)"
check "宣言あり: model を省いた executor は拒否（AGENT-003）" guard-subagent deny "$(A "" Agent executor)"
t "AGENT-003 の拒否文に識別子" 'reason | grep -q "^\[MITSUISHI-AGENT-003\]" && reason | grep -q "subagent_type executor（model 指定なし）"' "$(reason)"
check "宣言あり: model を省いた mitsuishi-dev:executor は拒否" guard-subagent deny "$(A "" Agent mitsuishi-dev:executor)"
check "宣言あり: model を省いた ui-executor は拒否" guard-subagent deny "$(A "" Task ui-executor)"
check "宣言あり: model を省いた mitsuishi-dev:ui-executor は拒否" guard-subagent deny "$(A "" Agent mitsuishi-dev:ui-executor)"
t "AGENT-003 は名前空間つき・ui-executor でも識別子つき" 'reason | grep -q "^\[MITSUISHI-AGENT-003\]"' "$(reason)"
check "宣言あり: model が空白だけの executor は拒否" guard-subagent deny "$(A "" Agent executor " ")"
for m in sonnet opus haiku; do check "宣言あり: executor に model=$m は許可" guard-subagent allow "$(A "" Agent executor $m)"; done
check "宣言あり: ui-executor に model=sonnet は許可" guard-subagent allow "$(A "" Agent ui-executor sonnet)"
for ty in outside-voice mitsuishi-dev:outside-voice advisor general-purpose; do
  check "宣言あり: $ty を model なしで起こしても許可（AGENT-003 は executor 系だけ）" guard-subagent allow "$(A "" Agent $ty)"
done
check "宣言あり: サブエージェント内は model なしでも AGENT-001 で拒否" guard-subagent deny "$(A "$SUB" Agent executor)"
t "サブエージェント内の拒否は AGENT-001（003 ではない）" 'reason | grep -q "^\[MITSUISHI-AGENT-001\]"' "$(reason)"
AT() { printf '{"session_id":"%s","tool_name":"Agent","tool_input":{"description":"d","prompt":"p","subagent_type":"%s"}}' "$1" "$2"; }
check "宣言なし: model を省いた executor は許可（今までどおり）" guard-subagent allow "$(AT nodecl executor)"
check "既定が有効（印なし）: model を省いた executor は拒否" guard-subagent deny "$(AT nodecl executor)" MITSUISHI_DEFAULT=full
mkdir -p "$HOME/.claude/mitsuishi-dev/light"; : >"$HOME/.claude/mitsuishi-dev/light/lt1"
check "既定が有効でも light の印があれば executor の model 省略は許可" guard-subagent allow "$(AT lt1 executor)" MITSUISHI_DEFAULT=full
rm -f "$HOME/.claude/mitsuishi-dev/light/lt1"
check "プロンプトに model=fable の文字があっても許可" guard-subagent allow \
  "{$SID,\"tool_name\":\"Agent\",\"tool_input\":{\"description\":\"d\",\"prompt\":\"\\\"model\\\":\\\"fable\\\"\",\"subagent_type\":\"general-purpose\"}}"
check "MITSUISHI_HOOKS_OFF=subagent で止まる（再委託も通す）" guard-subagent allow "$(A "$SUB" Agent executor)" MITSUISHI_HOOKS_OFF=subagent
check "MITSUISHI_HOOKS_OFF=planner-edit では動く" guard-subagent deny "$(A "" Agent executor fable)" MITSUISHI_HOOKS_OFF=planner-edit
check "MITSUISHI_HOOKS_OFF の未知の値で止まる" guard-subagent allow "$(A "" Agent executor fable)" MITSUISHI_HOOKS_OFF=bogus
check "MITSUISHI_HOOKS_OFF=off では動く" guard-subagent deny "$(A "" Agent executor fable)" MITSUISHI_HOOKS_OFF=off
check "名前空間が違う other:advisor に model=fable は拒否（advisor として通すのは 2 つだけ）" guard-subagent deny "$(A "" Agent other:advisor fable)"
check "my-advisor に model=fable は拒否" guard-subagent deny "$(A "" Agent my-advisor fable)"
# model を省いたときは定義の frontmatter の model を照合する
AC() { printf '{%s,"cwd":"%s","tool_name":"Agent","tool_input":{"description":"d","prompt":"p","subagent_type":"%s"}}' "$SID" "$(jstr "$1")" "$2"; }
PROJ="$OUTSIDE/proj"; mkdir -p "$PROJ/.claude/agents" "$HOME/.claude/agents"
printf -- '---\nname: custom\nmodel: fable\n---\n本文 model: opus\n' >"$PROJ/.claude/agents/custom.md"
printf -- '---\r\nname: quoted\r\nmodel: "Best"\r\n---\r\n' >"$PROJ/.claude/agents/quoted.md"
printf -- '---\nname: plain\nmodel: sonnet\n---\n' >"$PROJ/.claude/agents/plain.md"
printf -- '---\nname: nomodel\n---\nmodel: fable\n' >"$PROJ/.claude/agents/nomodel.md"
printf -- '---\nname: userdef\nmodel: claude-fable-5\n---\n' >"$HOME/.claude/agents/userdef.md"
printf -- '---\nname: evil\nmodel: fable\n---\n' >"$PROJ/evil.md"
check "model 省略・プロジェクトの定義が fable は拒否" guard-subagent deny "$(AC "$PROJ" custom)"
t "定義から当てた拒否文に「定義」と model" 'reason | grep -q "^\[MITSUISHI-AGENT-002\]" && reason | grep -q "定義" && reason | grep -q "fable"' "$(reason)"
check "model 省略・名前空間つき（proj:custom）はそのプラグインの定義だけを探す（無いので許可）" guard-subagent allow "$(AC "$PROJ" proj:custom)"
# 定義は frontmatter の name: で探す（ファイル名・サブフォルダ・~/.claude/plugins/ の下の各プラグイン）
printf -- '---\nname: shadow\nmodel: fable\n---\n' >"$PROJ/.claude/agents/renamed-file.md"
check "model 省略・ファイル名と name が違う定義も name で見つけて拒否" guard-subagent deny "$(AC "$PROJ" shadow)"
printf -- '---\nname: other-name\nmodel: fable\n---\n' >"$PROJ/.claude/agents/decoy.md"
check "model 省略・ファイル名だけ一致して name が違う定義は使わない（許可）" guard-subagent allow "$(AC "$PROJ" decoy)"
mkdir -p "$HOME/.claude/agents/team/deep" "$PROJ/.claude/agents/sub"
printf -- '---\nname: deepuser\nmodel: best\n---\n' >"$HOME/.claude/agents/team/deep/deepuser.md"
check "model 省略・~/.claude/agents のサブフォルダの定義も拒否" guard-subagent deny "$(AC "$PROJ" deepuser)"
printf -- '---\nname: subproj\nmodel: claude-fable-5\n---\n' >"$PROJ/.claude/agents/sub/subproj.md"
check "model 省略・プロジェクトの .claude/agents のサブフォルダの定義も拒否" guard-subagent deny "$(AC "$PROJ" subproj)"
printf -- '---\nname: commented # 名前\nmodel: fable  # c\n---\n' >"$PROJ/.claude/agents/commented.md"
check "model 省略・定義の model: fable  # c（YAML のコメント）も拒否" guard-subagent deny "$(AC "$PROJ" commented)"
printf -- "---\nname: 'sq'\nmodel: 'fable' # x\n---\n" >"$PROJ/.claude/agents/sq.md"
check "model 省略・name と model が単引用符でコメントつきでも拒否" guard-subagent deny "$(AC "$PROJ" sq)"
OP="$HOME/.claude/plugins/cache/mk/otherplug/1.2.0"; mkdir -p "$OP/.claude-plugin" "$OP/agents/x"
printf '{ "name": "otherplug", "version": "1.2.0" }\n' >"$OP/.claude-plugin/plugin.json"
printf -- '---\nname: strong\nmodel: fable\n---\n' >"$OP/agents/x/strong-agent.md"
check "model 省略・名前空間つき otherplug:strong は ~/.claude/plugins/ の下のそのプラグインの定義で拒否" guard-subagent deny "$(AC "$PROJ" otherplug:strong)"
check "model 省略・名前空間が違う wrongns:strong は別のプラグインの定義を使わない（許可）" guard-subagent allow "$(AC "$PROJ" wrongns:strong)"
check "model 省略・名前空間なしの strong は ~/.claude/plugins/ の下の定義も探して拒否" guard-subagent deny "$(AC "$PROJ" strong)"
check "model 省略・定義の model が引用符・大文字・CRLF でも拒否" guard-subagent deny "$(AC "$PROJ" quoted)"
check "model 省略・~/.claude/agents の定義が正式名でも拒否" guard-subagent deny "$(AC "$PROJ" userdef)"
check "model 省略・定義の model が sonnet は許可" guard-subagent allow "$(AC "$PROJ" plain)"
check "model 省略・frontmatter に model が無い（本文にだけある）は許可" guard-subagent allow "$(AC "$PROJ" nomodel)"
check "model 省略・定義が無い名前は許可" guard-subagent allow "$(AC "$PROJ" nothing-here)"
check "model 省略・subagent_type に ../ があっても定義を探さない（許可）" guard-subagent allow "$(AC "$PROJ" ../../evil)"
check "model 省略・advisor（定義は fable）は許可" guard-subagent allow "$(AC "$PROJ" advisor)"
check "model 省略・mitsuishi-dev:executor は宣言ありなら AGENT-003 で拒否（定義の model の照合は未宣言で確かめる）" guard-subagent deny "$(AC "$PROJ" mitsuishi-dev:executor)"
check "model 省略・未宣言の mitsuishi-dev:executor（プラグインの定義は opus）は許可" guard-subagent allow "$(printf '{"session_id":"nodecl","cwd":"%s","tool_name":"Agent","tool_input":{"description":"d","prompt":"p","subagent_type":"mitsuishi-dev:executor"}}' "$(jstr "$PROJ")")"
PCP="$TMP/plugin-agents"; cp -R "$CLAUDE_PLUGIN_ROOT" "$PCP"
printf -- '---\nname: topper\nmodel: best\n---\n' >"$PCP/agents/topper.md"
OUT=$(AC "$PROJ" mitsuishi-dev:topper | env CLAUDE_PLUGIN_ROOT="$PCP" bash "$PCP/hooks/guard-subagent" 2>&1)
t "model 省略・このプラグインの agents/ の定義が best は拒否" 'printf "%s" "$OUT" | grep -q "MITSUISHI-AGENT-002"' "$OUT"
# UTF-8 の BOM 付きの定義（Windows のメモ帳などで保存したもの）も読む
printf '\357\273\277---\r\nname: bomdef\r\nmodel: fable\r\n---\r\n' >"$PROJ/.claude/agents/bomdef.md"
check "model 省略・BOM 付きの定義が fable は拒否" guard-subagent deny "$(AC "$PROJ" bomdef)"
# cwd がサブフォルダでも、git のルートまで上ってプロジェクトの .claude/agents を探す
GPROJ="$TMP/gproj"; "$REAL_GIT" init -q "$GPROJ"; mkdir -p "$GPROJ/.claude/agents" "$GPROJ/src/deep"
printf -- '---\nname: rootdef\nmodel: fable\n---\n' >"$GPROJ/.claude/agents/rootdef.md"
check "model 省略・cwd が git のサブフォルダでもルートの定義で拒否" guard-subagent deny "$(AC "$GPROJ/src/deep" rootdef)"
mkdir -p "$OUTSIDE/nogit/.claude/agents" "$OUTSIDE/nogit/sub"
printf -- '---\nname: nogitdef\nmodel: fable\n---\n' >"$OUTSIDE/nogit/.claude/agents/nogitdef.md"
check "model 省略・git の外では cwd より上を探さない（許可）" guard-subagent allow "$(AC "$OUTSIDE/nogit/sub" nogitdef)"
check "壊れた JSON は許可" guard-subagent allow '{"tool_name":'
OUT=$(A "" Agent executor fable | bash "$TMP/nolib/hooks/guard-subagent" 2>&1)
t "lib を読めないときは許可し hooks.log に 1 行" '! printf "%s" "$OUT" | grep -q deny && tail -n 1 "$HLOG" | grep -q "subagent	MITSUISHI-FAIL-LIB"'

echo "── guard-bash ──"
# BX <agent_type（空ならメイン）> <コマンド> : Bash の入力 JSON
BX() {
  local sub=""
  [ -n "$1" ] && sub="\"agent_id\":\"a1\",\"agent_type\":\"$1\","
  printf '{%s%s,"tool_name":"Bash","tool_input":{"command":"%s","description":"d"}}' "$sub" "$SID" "$(jstr "$2")"
}
for c in 'git status' 'git diff --stat' 'git log --oneline -5' 'git show HEAD' 'grep -rn "foo" src' 'sed -n 1,40p src/a.ts' \
         'npm test --prefix server -- src/a.test.ts' 'npx tsc --noEmit -p client' 'npx eslint src/a.ts src/b.ts' 'node scripts/verify.mjs server' \
         'grep -nE "a|b" src/a.ts' "grep -n 'x && y; z' src/a.ts" 'grep -n "a\\|b" src/a.ts' 'npm test --prefix server 2>&1' \
         'echo "\$HOME"' "grep -n '\$(x)' a.ts" 'git log --format="%h %s"'; do
  check "実行役の許可する形: $c" guard-bash allow "$(BX executor "$c")"
done
for c in 'npm test --prefix server | grep FAIL' 'npm test && npx tsc --noEmit' 'cd server; npm test' 'npm test || echo NG' \
         'echo $(git rev-parse HEAD)' 'echo "$(date)"' 'echo `date`' 'cat <<EOF' 'grep x <<<"$v"' \
         'sed -i s/a/b/ a.ts' 'sed -Ei "s/a/b/" a.ts' 'sed --in-place s/a/b/ a.ts' 'sed -n 1p a.ts -i' 'git diff "x" | head'; do
  check "実行役の止める形: $c" guard-bash deny "$(BX executor "$c")"
done
check "改行で 2 本つないだコマンドは拒否" guard-bash deny \
  "{\"agent_id\":\"a1\",\"agent_type\":\"executor\",$SID,\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git status\\ngit diff\"}}"
t "改行の拒否文に行数" 'reason | grep -q "改行（2 行）"' "$(reason)"
check "4096 文字を超えるコマンドは拒否" guard-bash deny "$(BX executor "grep -n $(printf 'a%.0s' $(seq 1 4200)) x")"
check "ui-executor も対象" guard-bash deny "$(BX ui-executor 'npm test | grep x')"
check "mitsuishi-dev:executor（名前空間つき）も対象" guard-bash deny "$(BX mitsuishi-dev:executor 'npm test | grep x')"
check "mitsuishi-dev:ui-executor（名前空間つき）も対象" guard-bash deny "$(BX mitsuishi-dev:ui-executor 'a && b')"
# BM <session_id> <コマンド> [<最上位に足す JSON>] : 改行も JSON に埋め込める Bash の入力（既定はメイン）
BM() {
  local s; s="$(jstr "$2")"; s="${s//$'\n'/\\n}"
  printf '{"session_id":"%s",%s"tool_name":"Bash","tool_input":{"command":"%s","description":"d"}}' "$1" "$3" "$s"
}
NL=$'\n'
check "宣言していないセッションのメインの Bash は止めない" guard-bash allow "$(BM nodecl 'npm test | grep x')"
check "ほかのサブエージェント（Explore）は止めない" guard-bash allow "$(BX Explore 'npm test | grep x')"
# 宣言したセッションのメイン（MITSUISHI-BASH-002）: cd に続きをつないだ形・繰り返し・sed -i だけ
MAIN_NG=('cd app && npm test' 'cd app; npm test' "cd app${NL}npm test" 'cd "a b" 2>/dev/null && ls' 'cd $(git rev-parse --show-toplevel) && ls' \
         'cd "$(dirname "$0")" && ls' 'git status && cd app && ls' "git status${NL}cd app && ls" 'true || cd app && ls' 'true | cd app && ls' '(cd app && ls)' \
         "cd app && \\${NL}  ls" "git status && \\${NL}  cd app && ls" "cd app && cat <<'EOF'${NL}x${NL}EOF" 'cd app && cat .gstack/tmp/a.json' "# don't${NL}cd app && ls" \
         'for f in a b; do echo $f; done' "for f in a b${NL}do${NL}echo \$f${NL}done" 'ls | while read -r f; do echo "$f"; done' 'until test -e x; do sleep 1; done' \
         'for ((i=0;i<3;i++)); do echo $i; done' 'for f in $(ls); do echo $f; done' 'git status; for f in a; do echo $f; done' \
         'sed -i s/a/b/ a.ts' "sed -Ei 's/a/b/' a.ts" 'sed -i.bak s/a/b/ a.ts' 'sed --in-place s/a/b/ a.ts' "sed 's/a;b/c/' -i a.ts" 'git status && sed -i s/a/b/ a.ts')
for c in "${MAIN_NG[@]}"; do
  check "宣言ありのメインは拒否: ${c//$NL/⏎}" guard-bash deny "$(BM t "$c")"
  t "  識別子は BASH-002" 'reason | grep -q "^\[MITSUISHI-BASH-002\]"' "$(reason)"
  check "宣言なしのメインは許可: ${c//$NL/⏎}" guard-bash allow "$(BM nodecl "$c")"
done
for c in 'cd app' 'cd "a b"' 'cd app;' "cd app${NL}" 'cd app | cat' '(cd app)' 'npm test | grep x' 'npm test && npx tsc --noEmit' 'npm test; echo $?' 'echo $(git rev-parse HEAD)' \
         'D=$(cd app && pwd)' 'echo "$(cd app && pwd)"' "git status${NL}git diff" 'echo cd app && ls' 'git commit -m "cd app && ls; for f in a; do x; done"' "git commit -m 'x; cd app && ls'" \
         "git commit -m \"題${NL}${NL}cd app && ls${NL}for f in a; do x; done${NL}sed -i x\"" "cat <<'EOF'${NL}cd app && ls${NL}for f in a; do x; done${NL}sed -i s/a/b/ x${NL}EOF" \
         "git commit -m \"\$(cat <<'EOF'${NL}don't cd${NL}cd app && ls${NL}for f in a; do x; done${NL}EOF${NL})\"" "git status # cd app && ls" "# for x${NL}git status" \
         'grep -n "sed -i" x' "grep -n 'sed -i' x; ls" 'echo sed -i' 'sed -n 1,40p a.ts | grep -i x' "sed 's/ -i / x /' a.ts" 'sed -n -f script.sed a.ts' 'echo for a; echo do b' 'grep -rn for src; ls' \
         'cdk deploy && ls' "if test -d app; then${NL}cd app${NL}fi" 'cd ~/.claude/skills/gstack && ls' 'for f in a b; do gstack-config get $f; done' 'cd app && ~/.claude/skills/gstack/bin/gstack-slug'; do
  check "宣言ありのメインでも許可: ${c//$NL/⏎}" guard-bash allow "$(BM t "$c")"
done
check "宣言ありでも Explore は cd の連結を止めない" guard-bash allow "$(BX Explore 'cd app && ls')"
check "既定が有効（印なし）: メインの cd の連結は拒否" guard-bash deny "$(BM nodecl 'cd app && ls')" MITSUISHI_DEFAULT=full
check "宣言ありでも実行役は拒否（cd の連結）" guard-bash deny "$(BX executor 'cd app && ls')"
t "実行役は BASH-001 のまま" 'reason | grep -q "^\[MITSUISHI-BASH-001\]"' "$(reason)"
check "実行役は gstack を含む連結も拒否" guard-bash deny "$(BX executor 'cd app && gstack-slug')"
check "メインは長さだけでは止めない（4096 文字超）" guard-bash allow "$(BM t "echo $(rep a 4200)")"
S0=$(now)
check "メインの 4096 文字超でも読めた範囲の cd の連結は拒否" guard-bash deny "$(BM t "cd app && echo $(rep a 4200)")"
check "メインの 4096 文字超で、読めた範囲に無ければ許可" guard-bash allow "$(BM t "echo $(rep 'for ' 1100); cd app && ls")"
t "長いコマンドの判定は 2 本で 5 秒以内" '[ $(( $(now) - S0 )) -le 5 ]' "$(( $(now) - S0 )) 秒"
check "MITSUISHI_HOOKS_OFF=bash でメインの分も止まる" guard-bash allow "$(BM t 'cd app && ls')" MITSUISHI_HOOKS_OFF=bash
check "メインの拒否文" guard-bash deny "$(BM t "cd app${NL}npm test")"
R=$(reason)
t "メインの拒否文は 3 行・直し方・止めたもの・止め方を書かない" \
  '[ "$(printf "%s" "$R" | grep -o "\\\\n" | wc -l | tr -d " ")" = 2 ] && printf "%s" "$R" | grep -q "git -C <dir>" && printf "%s" "$R" | grep -q "npm --prefix <dir>" && printf "%s" "$R" | grep -q "cd <dir> だけを 1 本で打ち、次の 1 本で本体を打つ（単独の cd は通る）" && printf "%s" "$R" | grep -q "止めたもの: メインの Bash で cd app npm test（.*bash -c などで包んで回避しないこと" && ! printf "%s" "$R" | grep -q MITSUISHI_HOOKS_OFF' "$R"
t "メインの拒否は hooks.log に 1 行" 'tail -n 1 "$HLOG" | awk -F"\t" "NF==5 && \$2==\"bash\" && \$3==\"MITSUISHI-BASH-002\" && \$4==\"Bash\"" | grep -q "cd app npm test"'
check "宣言していないセッションでも実行役は止める" guard-bash deny \
  "{\"agent_id\":\"a1\",\"agent_type\":\"executor\",\"session_id\":\"nodecl\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"a && b\"}}"
check "Bash 以外のツールは見ない" guard-bash allow \
  "{\"agent_id\":\"a1\",\"agent_type\":\"executor\",$SID,\"tool_name\":\"PowerShell\",\"tool_input\":{\"command\":\"a | b\"}}"
check "実行役の止める形（パイプ）" guard-bash deny "$(BX executor 'npm test --prefix server | grep -c FAIL')"
R=$(reason)
t "拒否文は 3 行・識別子・直し方・止めたもの・打ってよい形" \
  '[ "$(printf "%s" "$R" | grep -o "\\\\n" | wc -l | tr -d " ")" = 2 ] && printf "%s" "$R" | grep -q "^\[MITSUISHI-BASH-001\]" && printf "%s" "$R" | grep -q "1 本ずつ打つか" && printf "%s" "$R" | grep -q "node scripts/verify.mjs" && printf "%s" "$R" | grep -q "止めたもの: executor の Bash で npm test --prefix server | grep -c FAIL（|（パイプ） を含む）" && printf "%s" "$R" | grep -q "打ってよい形: git status" && ! printf "%s" "$R" | grep -q MITSUISHI_HOOKS_OFF' "$R"
t "拒否は hooks.log に 1 行" 'tail -n 1 "$HLOG" | awk -F"\t" "NF==5 && \$2==\"bash\" && \$3==\"MITSUISHI-BASH-001\" && \$4==\"Bash\"" | grep -q "grep -c FAIL"'
check "壊れた JSON は許可" guard-bash allow '{"tool_name":'
check "MITSUISHI_HOOKS_OFF=bash で止まる" guard-bash allow "$(BX executor 'a && b')" MITSUISHI_HOOKS_OFF=bash
check "MITSUISHI_HOOKS_OFF=1 で止まる" guard-bash allow "$(BX executor 'a && b')" MITSUISHI_HOOKS_OFF=1
check "MITSUISHI_HOOKS_OFF=subagent,planner-edit,session-start,skill-reminder では動く" guard-bash deny "$(BX executor 'a && b')" MITSUISHI_HOOKS_OFF=subagent,planner-edit,session-start,skill-reminder
check "MITSUISHI_HOOKS_OFF=bash では編集ガードは動く" guard-planner-edit deny "$W" MITSUISHI_HOOKS_OFF=bash
check "MITSUISHI_HOOKS_OFF=bash では再委託のガードは動く" guard-subagent deny "$(A "$SUB" Agent executor)" MITSUISHI_HOOKS_OFF=bash

echo "── skill-reminder ──"
# SK <スキル名> [<最上位に足す JSON>] : PreToolUse（Skill）の入力。UP <プロンプト> : UserPromptSubmit の入力
SK() { printf '{"session_id":"t","hook_event_name":"PreToolUse",%s"cwd":"%s","tool_name":"Skill","tool_input":{"skill":"%s","args":"x"}}' "$2" "$(jstr "$OUTSIDE")" "$(jstr "$1")"; }
UP() { printf '{"session_id":"t","hook_event_name":"UserPromptSubmit","cwd":"%s","prompt":"%s"}' "$(jstr "$OUTSIDE")" "$1"; }
# sr <入力 JSON> [環境変数=値 ...] : skill-reminder を走らせて SR_OUT・SR_RC に
sr() { local in="$1"; shift; SR_OUT=$(printf '%s' "$in" | env "$@" bash "$HOOKS/skill-reminder" 2>&1); SR_RC=$?; }
# sr_ctx <イベント> <含む文字列> : 1 行の JSON で、hookEventName と additionalContext が合い、止めていない
sr_ctx() {
  [ "$SR_RC" = 0 ] && [ "$(printf '%s\n' "$SR_OUT" | wc -l | tr -d ' ')" = 1 ] \
    && printf '%s' "$SR_OUT" | grep -q "^{\"hookSpecificOutput\":{\"hookEventName\":\"$1\",\"additionalContext\":\"[^\"]*$2[^\"]*\"}}$" \
    && ! printf '%s' "$SR_OUT" | grep -q permissionDecision
}
sr_none() { [ "$SR_RC" = 0 ] && [ -z "$SR_OUT" ]; }
RV="業務面の声は mitsuishi-dev:outside-voice、2 つ目の声は組み込みの /code-review を必ず回す"
CS="公式プラグイン claude-security のスキャン（claude-security スキル）を添える"
AP="外部レビューの段は mitsuishi-dev:outside-voice。画面があるプランは /plan-design-review を省かない。実装は mitsuishi-dev:executor（画面は mitsuishi-dev:ui-executor）"
QA="見つけた不具合の修正は実行役（画面は mitsuishi-dev:ui-executor）に回す"
for s in review gstack:review /review /gstack:review " Review "; do
  sr "$(SK "$s")"; t "Skill「$s」は /review の決まりを添える" 'sr_ctx PreToolUse "社内の決まり: $RV"' "$SR_OUT"
done
for s in cso gstack:cso /cso; do
  sr "$(SK "$s")"; t "Skill「$s」は claude-security を添える決まり" 'sr_ctx PreToolUse "$CS"' "$SR_OUT"
done
for s in autoplan gstack:autoplan /autoplan; do
  sr "$(SK "$s")"; t "Skill「$s」は /autoplan の決まり" 'sr_ctx PreToolUse "$AP"' "$SR_OUT"
done
for s in qa design-review gstack:qa /gstack:design-review; do
  sr "$(SK "$s")"; t "Skill「$s」は修正を実行役に回す決まり" 'sr_ctx PreToolUse "$QA"' "$SR_OUT"
done
for s in gstack-upgrade gstack:gstack-upgrade /gstack-upgrade GSTACK-UPGRADE; do
  check "Skill「$s」は拒否（MITSUISHI-SKILL-001）" skill-reminder deny "$(SK "$s")"
  t "Skill「$s」の拒否文は 3 行・識別子・固定の版" 'reason | grep -q "^\[MITSUISHI-SKILL-001\] 社内の決まりで gstack は固定の版を使う。更新はプラグインが自動で行う。" && [ "$(reason | grep -o "\\\\n" | wc -l | tr -d " ")" = 2 ] && ! reason | grep -q MITSUISHI_HOOKS_OFF' "$(reason)"
done
t "gstack-upgrade の拒否は hooks.log に 1 行" 'tail -n 1 "$HLOG" | grep -q "skill-reminder	MITSUISHI-SKILL-001	Skill	gstack-upgrade"'
sr "$(SK review "$SUB")"; t "実行役の中でも同じ決まりを添える" 'sr_ctx PreToolUse "$RV"' "$SR_OUT"
check "実行役の中でも gstack-upgrade は拒否" skill-reminder deny "$(SK gstack-upgrade "$SUB")"
for s in qa-only plan-design-review reviewx review2 code-review ship mitsuishi-dev:workflow "" ":"; do
  sr "$(SK "$s")"; t "対象外の Skill「$s」は何も出さない" 'sr_none' "$SR_OUT"
done
sr '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"/review"}}'
t "Skill 以外のツールは何も出さない" 'sr_none' "$SR_OUT"
sr '{"session_id":"t","tool_name":"Skill","tool_input":{"skill":"cso"}}'
t "hook_event_name が無くても tool_name があれば PreToolUse として扱う" 'sr_ctx PreToolUse "$CS"' "$SR_OUT"
for bad in '{"tool_name":' '' 'not json' '{"hook_event_name":"PreToolUse","tool_name":"Skill","tool_input":{"skill":"rev
iew"}}' '[1,2]'; do
  sr "$bad"; t "壊れた入力（${bad:0:20}…）は何も出さず exit 0" 'sr_none' "$SR_OUT"
done
sr '{"hook_event_name":"SessionStart","cwd":"/tmp"}'
t "ほかのイベントは何も出さない" 'sr_none' "$SR_OUT"
sr "$(SK review)" MITSUISHI_HOOKS_OFF=skill-reminder; t "MITSUISHI_HOOKS_OFF=skill-reminder で止まる" 'sr_none' "$SR_OUT"
sr "$(SK gstack-upgrade)" MITSUISHI_HOOKS_OFF=1; t "MITSUISHI_HOOKS_OFF=1 で gstack-upgrade も止めない" 'sr_none' "$SR_OUT"
sr "$(SK review)" MITSUISHI_HOOKS_OFF=planner-edit,subagent,session-start; t "ほかのフックだけ止めたときは動く" 'sr_ctx PreToolUse "$RV"' "$SR_OUT"
check "MITSUISHI_HOOKS_OFF=skill-reminder では編集ガードは動く" guard-planner-edit deny "$W" MITSUISHI_HOOKS_OFF=skill-reminder
check "MITSUISHI_HOOKS_OFF=skill-reminder では再委託のガードは動く" guard-subagent deny "$(A "$SUB" Agent executor)" MITSUISHI_HOOKS_OFF=skill-reminder
# jq も awk も無い PATH でも止めない（JSON を読めないとして何も出さない）
mkdir -p "$TMP/emptybin"
SR_OUT=$(printf '%s' "$(SK gstack-upgrade)" | PATH="$TMP/emptybin" "$BASH" "$HOOKS/skill-reminder" 2>&1); SR_RC=$?
t "awk の無い PATH では何も出さず exit 0（gstack-upgrade も止めない）" 'sr_none' "$SR_OUT"
cp "$HOOKS/skill-reminder" "$TMP/nolib/hooks/"
sr_nolib=$(printf '%s' "$(SK gstack-upgrade)" | bash "$TMP/nolib/hooks/skill-reminder" 2>&1); SR_RC=$?
t "lib を読めないときは何も出さず hooks.log に 1 行" '[ "$SR_RC" = 0 ] && [ -z "$sr_nolib" ] && tail -n 1 "$HLOG" | grep -q "skill-reminder	MITSUISHI-FAIL-LIB"' "$sr_nolib"

# UserPromptSubmit: 先頭（前後の空白を除く）の語がスラッシュコマンドのときだけ
for p in "/review" "/review 差分を見て" "  /review  " '\n\t/review\n' "/gstack:review" "/REVIEW"; do
  sr "$(UP "$p")"; t "プロンプト「$p」は /review の決まり" 'sr_ctx UserPromptSubmit "$RV"' "$SR_OUT"
done
sr "$(UP "/cso 認証")"; t "プロンプト /cso は claude-security の決まり" 'sr_ctx UserPromptSubmit "$CS"' "$SR_OUT"
sr "$(UP "/autoplan")"; t "プロンプト /autoplan の決まり" 'sr_ctx UserPromptSubmit "$AP"' "$SR_OUT"
sr "$(UP "/qa http://localhost:3000")"; t "プロンプト /qa の決まり" 'sr_ctx UserPromptSubmit "$QA"' "$SR_OUT"
sr "$(UP "/design-review")"; t "プロンプト /design-review の決まり" 'sr_ctx UserPromptSubmit "$QA"' "$SR_OUT"
t "/design-review にはデザインのスキル 2 つ（design プラグイン・web-typography）を添える" 'sr_ctx UserPromptSubmit "design-critique・accessibility-review" && sr_ctx UserPromptSubmit "web-typography"' "$SR_OUT"
sr "$(UP "/qa")"; t "/qa にはデザインのスキルを添えない" 'sr_ctx UserPromptSubmit "$QA" && ! printf "%s" "$SR_OUT" | grep -q web-typography' "$SR_OUT"
sr "$(UP "/autoplan")"; t "/autoplan のデザインの段に design-critique と web-typography" 'sr_ctx UserPromptSubmit "design:design-critique と web-typography"' "$SR_OUT"
sr "$(UP '/qa　全角の空白')"; t "プロンプトの語は全角の空白（\\u3000 の形）の前で切る" 'sr_ctx UserPromptSubmit "$QA"' "$SR_OUT"
sr "$(UP '/qa　全角の空白')"; t "プロンプトの語は全角の空白（生の文字）の前で切る" 'sr_ctx UserPromptSubmit "$QA"' "$SR_OUT"
sr "$(UP '/qa\\x')"; t "プロンプトの語は \\ の前で切る" 'sr_ctx UserPromptSubmit "$QA"' "$SR_OUT"
sr "$(UP '﻿/review')"; t "プロンプトの先頭の BOM（\\ufeff の形）を除いて判定" 'sr_ctx UserPromptSubmit "$RV"' "$SR_OUT"
sr "$(printf '{"session_id":"t","hook_event_name":"UserPromptSubmit","prompt":"\xef\xbb\xbf/review"}')"
t "プロンプトの先頭の BOM（生のバイト）を除いて判定" 'sr_ctx UserPromptSubmit "$RV"' "$SR_OUT"
sr "$(UP "/gstack-upgrade")"
t "プロンプト /gstack-upgrade は止めず「実行しない」決まりを添える" 'sr_ctx UserPromptSubmit "社内の決まり: /gstack-upgrade は実行しない。gstack は固定の版を使い、更新はプラグインが自動で行う（MITSUISHI-SKILL-001）。"' "$SR_OUT"
for p in "review して" "差分を /review して" "/reviewx" "/qa-only" "/plan-design-review" "/" "" "   " "/code-review"; do
  sr "$(UP "$p")"; t "プロンプト「$p」は何も出さない" 'sr_none' "$SR_OUT"
done
sr "$(UP "/review")" MITSUISHI_HOOKS_OFF=all; t "MITSUISHI_HOOKS_OFF=all ではプロンプトにも何も出さない" 'sr_none' "$SR_OUT"
sr "$(UP "$(rep a 5000)")"; t "長いプロンプトでも何も出さず exit 0" 'sr_none' "$SR_OUT"
sr "$(UP "/review $(rep a 5000)")"; t "長いプロンプトでも先頭のコマンドを見る" 'sr_ctx UserPromptSubmit "$RV"' "$SR_OUT"
if command -v node >/dev/null 2>&1; then
  sr "$(UP "/autoplan")"
  t "UserPromptSubmit の出力は JSON として読める" 'printf "%s" "$SR_OUT" | node -e "let s=\"\";process.stdin.on(\"data\",d=>s+=d).on(\"end\",()=>{const j=JSON.parse(s).hookSpecificOutput;process.exit(j.hookEventName===\"UserPromptSubmit\"&&j.additionalContext.startsWith(\"社内の決まり: \")?0:1)})"' "$SR_OUT"
  check "（gstack-upgrade の拒否）" skill-reminder deny "$(SK gstack-upgrade)"
  t "PreToolUse の拒否の出力は JSON として読める" 'printf "%s" "$LAST_OUT" | node -e "let s=\"\";process.stdin.on(\"data\",d=>s+=d).on(\"end\",()=>{const j=JSON.parse(s).hookSpecificOutput;process.exit(j.hookEventName===\"PreToolUse\"&&j.permissionDecision===\"deny\"?0:1)})"' "$LAST_OUT"
fi

echo "── 社内の決まりの宣言（既定は無効・/mitsuishi-dev:workflow で有効・/light で戻す） ──"
# 入力（session_id を変える）: WD = git の中の .ts の Write／ED2 = .claude/settings.json の Edit／SKS = Skill／UPS = プロンプト／AS = Agent
WD()  { printf '{"session_id":"%s","hook_event_name":"PreToolUse","cwd":"%s","tool_name":"Write","tool_input":{"file_path":"%s","content":"export const a = 1;\\n"}}' "$1" "$(jstr "$REPO")" "$TS"; }
ED2() { printf '{"session_id":"%s","hook_event_name":"PreToolUse","cwd":"%s","tool_name":"Edit","tool_input":{"file_path":"%s","old_string":"a","new_string":"b"}}' "$1" "$(jstr "$OUTSIDE")" "$(jstr "$OUTSIDE/.claude/settings.json")"; }
SKS() { printf '{"session_id":"%s","hook_event_name":"PreToolUse","cwd":"%s","tool_name":"Skill","tool_input":{"skill":"%s"}}' "$2" "$(jstr "$OUTSIDE")" "$1"; }
UPS() { printf '{"session_id":"%s","hook_event_name":"UserPromptSubmit","cwd":"%s","prompt":"%s"}' "$2" "$(jstr "$OUTSIDE")" "$1"; }
AS()  { printf '{"session_id":"%s",%s"tool_name":"Agent","tool_input":{"description":"d","prompt":"p","subagent_type":"executor"%s}}' "$1" "$2" "${3:+,\"model\":\"$3\"}"; }
# sr_sw <含む文字列> <systemMessage> : 1 行の JSON で、UserPromptSubmit の additionalContext と systemMessage が合い、止めていない
sr_sw() {
  [ "$SR_RC" = 0 ] && [ "$(printf '%s\n' "$SR_OUT" | wc -l | tr -d ' ')" = 1 ] \
    && printf '%s' "$SR_OUT" | grep -q "^{\"hookSpecificOutput\":{\"hookEventName\":\"UserPromptSubmit\",\"additionalContext\":\"[^\"]*$1[^\"]*\"},\"systemMessage\":\"$2\"}$" \
    && ! printf '%s' "$SR_OUT" | grep -q permissionDecision
}
SYS_ON="社内の決まり: 有効（/mitsuishi-dev:light で戻す）"; SYS_OFF="社内の決まり: 無効に戻した"
LEAD="このセッションは社内の決まりで進める。依頼の作業は /autoplan → 実行役で実装 → /review →（/cso）→ /qa →（/design-review）を聞かずに最後まで回す。戻すには /mitsuishi-dev:light。"

# 既定（印なし）: EDIT-001 と段の決まりの文は効かない。常に効く 4 つは止まる
check "既定: git の中の .ts の Write は許可（EDIT-001 は効かない）" guard-planner-edit allow "$(WD d1)"
check "既定でも Claude の設定の Edit は拒否（EDIT-002）" guard-planner-edit deny "$(ED2 d1)"
t "既定の拒否も MITSUISHI-EDIT-002" 'reason | grep -q "^\[MITSUISHI-EDIT-002\]"' "$(reason)"
sr "$(SKS review d1)"; t "既定: Skill review は段の決まりの文を出さない" 'sr_none' "$SR_OUT"
sr "$(UPS /review d1)"; t "既定: プロンプト /review も文を出さない" 'sr_none' "$SR_OUT"
check "既定でも Skill gstack-upgrade は拒否（SKILL-001）" skill-reminder deny "$(SKS gstack-upgrade d1)"
sr "$(UPS /gstack-upgrade d1)"; t "既定でもプロンプト /gstack-upgrade には「実行しない」の文" 'sr_ctx UserPromptSubmit "MITSUISHI-SKILL-001"' "$SR_OUT"
check "既定でも実行役からの再委託は拒否（AGENT-001）" guard-subagent deny "$(AS d1 "$SUB")"
t "再委託の拒否は MITSUISHI-AGENT-001" 'reason | grep -q "^\[MITSUISHI-AGENT-001\]"' "$(reason)"
check "既定でも executor に model=fable は拒否（AGENT-002）" guard-subagent deny "$(AS d1 "" fable)"
check "session_id が無い入力も既定（EDIT-001 は効かない）" guard-planner-edit allow \
  "{\"tool_name\":\"Write\",\"cwd\":\"$(jstr "$REPO")\",\"tool_input\":{\"file_path\":\"$TS\",\"content\":\"x\\n\"}}"

# 宣言で入る
for p in "/mitsuishi-dev:workflow" "/workflow" "/WORKFLOW" "  /workflow ログイン画面を直して" "/mitsuishi-dev:workflow　全角の空白"; do
  rm -f "$FULLD/w1"
  sr "$(UPS "$p" w1)"
  t "プロンプト「$p」で宣言（印を置き、フルで回す旨・案内・MODELS.md を添え、画面に 1 行）" \
    '[ -f "$FULLD/w1" ] && sr_sw "$LEAD" "$SYS_ON" && printf "%s" "$SR_OUT" | grep -q "フックの状態ファイルを作る・消す操作で決まりを外さない" && printf "%s" "$SR_OUT" | grep -q "TOP_ALIASES" && printf "%s" "$SR_OUT" | grep -q "</mitsuishi-dev>\"},\"systemMessage\""' "$SR_OUT"
  t "プロンプト「$p」の宣言では SKILL.md の本文を添えない（スキルとして読み込まれるため）" '! printf "%s" "$SR_OUT" | grep -q "社内標準 開発ワークフロー"' "$SR_OUT"
done
t "宣言の注入文に止め方（環境変数）を書かない" '! printf "%s" "$SR_OUT" | grep -q MITSUISHI_HOOKS_OFF'
if command -v node >/dev/null 2>&1; then
  t "宣言の注入文は JSON として読め、先頭がフルで回す旨・制御文字なし" \
    'printf "%s" "$SR_OUT" | node -e "let s=\"\";process.stdin.on(\"data\",d=>s+=d).on(\"end\",()=>{const c=JSON.parse(s).hookSpecificOutput.additionalContext;process.exit(JSON.parse(s).systemMessage===process.argv[2]&&c.startsWith(\"<mitsuishi-dev>\\n\"+process.argv[1])&&!/[\\u0000-\\u0008\\u000b-\\u001f\\u007f]/.test(c)?0:1)})" "$LEAD" "$SYS_ON"' "$SR_OUT"
fi
check "宣言後: git の中の .ts の Write は拒否（EDIT-001）" guard-planner-edit deny "$(WD w1)"
t "宣言後の拒否は MITSUISHI-EDIT-001" 'reason | grep -q "^\[MITSUISHI-EDIT-001\]"' "$(reason)"
sr "$(SKS review w1)"; t "宣言後: Skill review は段の決まりの文を出す" 'sr_ctx PreToolUse "$RV"' "$SR_OUT"
sr "$(UPS /qa w1)"; t "宣言後: プロンプト /qa も文を出す" 'sr_ctx UserPromptSubmit "$QA"' "$SR_OUT"
check "宣言後: 実行役の中の Write は許可" guard-planner-edit allow \
  "{\"session_id\":\"w1\",$SUB\"tool_name\":\"Write\",\"cwd\":\"$(jstr "$REPO")\",\"tool_input\":{\"file_path\":\"$TS\",\"content\":\"a\\nb\\nc\\n\"}}"
check "別の session_id には効かない（EDIT-001 は効かない）" guard-planner-edit allow "$(WD d2)"
sr "$(SKS review d2)"; t "別の session_id には段の決まりの文を出さない" 'sr_none' "$SR_OUT"

# 宣言にならないもの（先頭のコマンドだけで判定する）
for p in "workflow で進めて" "/workflows" "/other:workflow" "/mitsuishi-dev:workflow2" "軽量モードで" "/full" "社内の決まりで /workflow"; do
  sr "$(UPS "$p" n1)"; t "プロンプト「$p」では宣言しない" 'sr_none && [ ! -e "$FULLD/n1" ]' "$SR_OUT"
done
sr "$(UPS /workflow n2)" MITSUISHI_HOOKS_OFF=skill-reminder
t "MITSUISHI_HOOKS_OFF=skill-reminder では宣言しない" 'sr_none && [ ! -e "$FULLD/n2" ]' "$SR_OUT"

# /light で戻す
for p in "/mitsuishi-dev:light" "/light" " /LIGHT ありがとう"; do
  : >"$FULLD/w1"
  sr "$(UPS "$p" w1)"
  t "プロンプト「$p」で戻す（印を消し 1 行で知らせ、画面にも 1 行）" '[ ! -e "$FULLD/w1" ] && sr_sw "社内の決まり（mitsuishi-dev）を外した。" "$SYS_OFF"' "$SR_OUT"
done
check "戻した後: .ts の Write は許可" guard-planner-edit allow "$(WD w1)"
sr "$(SKS review w1)"; t "戻した後: 段の決まりの文を出さない" 'sr_none' "$SR_OUT"
sr "$(UPS /light w9)"; t "宣言していないセッションの /light も 1 行で知らせるだけ" 'sr_sw "を外した。" "$SYS_OFF" && [ ! -e "$FULLD/w9" ] && [ ! -e "$HOME/.claude/mitsuishi-dev/light/w9" ]' "$SR_OUT"

# 壊れた・危険な session_id では何もしない（ログに 1 行）
mkdir -p "$HOME/.claude/mitsuishi-dev"; : >"$HOME/.claude/mitsuishi-dev/x"; : >"$FULLD/a"
L129=$(rep a 129)
for sid in "../x" "a/b" "a b" "" "$L129" '\\u002e\\u002e' "a.b" ".."; do
  sr "$(UPS /mitsuishi-dev:workflow "$sid")"
  t "危険な session_id「${sid:0:20}」では宣言しない（ログに 1 行）" \
    'sr_none && tail -n 1 "$HLOG" | grep -q "skill-reminder	MITSUISHI-FAIL-SID" && [ -z "$(ls -A "$FULLD" | grep -vx t | grep -vx a)" ]' "$SR_OUT $(ls -A "$FULLD")"
done
check "session_id ../x は ~/.claude/mitsuishi-dev/x があっても既定（EDIT-001 は効かない）" guard-planner-edit allow "$(WD ../x)"
sr "$(SKS review ../x)"; t "session_id ../x では段の決まりの文を出さない" 'sr_none' "$SR_OUT"
check "session_id a/b（full/a がある）も既定" guard-planner-edit allow "$(WD a/b)"
rm -f "$FULLD/a" "$HOME/.claude/mitsuishi-dev/x"
L128=$(rep a 128)
sr "$(UPS /workflow "$L128")"; t "128 文字の session_id は宣言できる" '[ -f "$FULLD/$L128" ] && sr_sw "$LEAD" "$SYS_ON"' "$SR_OUT"
rm -f "$FULLD/$L128"

# 印を置くときに 30 日を超えた古い印を片付ける
: >"$FULLD/old1"; : >"$FULLD/new1"
if touch -d '31 days ago' "$FULLD/old1" 2>/dev/null && touch -d '29 days ago' "$FULLD/new1" 2>/dev/null; then
  sr "$(UPS /workflow w2)"
  t "宣言のときに 30 日を超えた印を消し、30 日以内の印は残す" '[ ! -e "$FULLD/old1" ] && [ -e "$FULLD/new1" ] && [ -e "$FULLD/w2" ] && [ -e "$FULLD/t" ]' "$(ls -A "$FULLD")"
else
  skip "古い印の片付け" "touch -d が使えない"
fi
rm -f "$FULLD/old1" "$FULLD/new1" "$FULLD/w2" "$FULLD/w1"

# 管理者の既定の反転（MITSUISHI_DEFAULT=full: 印が無くても有効。/light で light/<id> を置いて外す）
LIGHTD="$HOME/.claude/mitsuishi-dev/light"
check "既定が有効: 印の無いセッションの .ts の Write は拒否（EDIT-001）" guard-planner-edit deny "$(WD f1)" MITSUISHI_DEFAULT=full
check "MITSUISHI_DEFAULT=' Full '（空白・大文字）も既定が有効" guard-planner-edit deny "$(WD f1)" "MITSUISHI_DEFAULT= Full "
sr "$(SKS review f1)" MITSUISHI_DEFAULT=full; t "既定が有効: 段の決まりの文を出す" 'sr_ctx PreToolUse "$RV"' "$SR_OUT"
for v in yes 1 on fullx ""; do
  check "MITSUISHI_DEFAULT='$v' は既定で無効のまま" guard-planner-edit allow "$(WD f1)" "MITSUISHI_DEFAULT=$v"
done
sr "$(UPS /mitsuishi-dev:light f1)" MITSUISHI_DEFAULT=full
t "既定が有効: /light で light/<id> を置き、画面に 1 行" '[ -f "$LIGHTD/f1" ] && sr_sw "を外した。" "$SYS_OFF"' "$SR_OUT"
check "既定が有効でも、外したセッションの Write は許可" guard-planner-edit allow "$(WD f1)" MITSUISHI_DEFAULT=full
sr "$(SKS review f1)" MITSUISHI_DEFAULT=full; t "既定が有効でも、外したセッションには段の決まりの文を出さない" 'sr_none' "$SR_OUT"
check "既定が有効で外したセッションでも EDIT-002 は拒否" guard-planner-edit deny "$(ED2 f1)" MITSUISHI_DEFAULT=full
check "既定が有効: 別の session_id は有効のまま" guard-planner-edit deny "$(WD f2)" MITSUISHI_DEFAULT=full
sr "$(UPS /mitsuishi-dev:workflow f1)" MITSUISHI_DEFAULT=full
t "既定が有効: 宣言で light/<id> を消して戻す" '[ ! -e "$LIGHTD/f1" ] && sr_sw "$LEAD" "$SYS_ON"' "$SR_OUT"
check "既定が有効: 宣言し直した後は拒否" guard-planner-edit deny "$(WD f1)" MITSUISHI_DEFAULT=full
check "既定が有効: 危険な session_id では既定（有効）のまま" guard-planner-edit deny "$(WD ../x)" MITSUISHI_DEFAULT=full
: >"$LIGHTD/f3"
check "既定が無効なら light/<id> は見ない（宣言の印が無ければ許可）" guard-planner-edit allow "$(WD f3)"
rm -rf "$LIGHTD" "$FULLD/f1"

# スキル: workflow と light は利用者だけが呼ぶ。full は作らない
SKD="$CLAUDE_PLUGIN_ROOT/skills"
for s in workflow light; do
  t "スキル $s は disable-model-invocation: true" 'awk "NR==1{next} /^---/{exit} {print}" "$SKD/$s/SKILL.md" | tr -d "\r" | grep -qx "disable-model-invocation: true"'
done
t "skills/full は無い" '[ ! -e "$SKD/full" ]'
t "workflow の description に「必ずこのスキルに従うこと」が無い" '! grep -q "必ずこのスキルに従うこと" "$SKD/workflow/SKILL.md"'

echo "── gstack-bg: 足りない道具の状態行 ──"
# bgs <Windows か 0|1> <無いもの（空白区切り）> : gstack-bg.sh を読み、have と is_windows を差し替えて bg_status の BG_STATUS を BGS に
bgs() {
  BGS=$(HOME="$TMP/bgs-home" GSTACK_DIR="$TMP/bgs-home/gs" bash -c '
    . "$1/lib/gstack-bg.sh" || exit 1
    W="$2"; MISS=" $3 "
    is_windows() { [ "$W" = 1 ]; }
    have() { case "$MISS" in *" $1 "*) return 1 ;; esac; return 0; }
    bg_status; printf "%s" "$BG_STATUS"' _ "$HOOKS" "$1" "$2" 2>&1)
}
WG_GIT="winget install --id Git.Git -e --source winget"
WG_NODE="winget install --id OpenJS.NodeJS.LTS -e --source winget"
WG_BUN="winget install --id Oven-sh.Bun -e --source winget"
LEAD="PowerShell で次を実行し、アプリを完全に終了して開き直すよう利用者に伝える"
bgs 1 "node bun"
t "Windows・Node.js と Bun が無い: 2 つの winget を ; でつなぐ" \
  '[ "$BGS" = "【注意】gstack: 未導入または更新できない（Node.js と Bun が無い）。$LEAD: $WG_NODE; $WG_BUN" ]' "$BGS"
bgs 1 "bun"
t "Windows・Bun だけ無い: Bun の winget だけ" \
  '[ "$BGS" = "【注意】gstack: 未導入または更新できない（Bun が無い）。$LEAD: $WG_BUN" ]' "$BGS"
bgs 1 "git node bun"
t "Windows・Git も Node.js も Bun も無い: 編集ガード無効の行に 3 つの winget" \
  '[ "$BGS" = "【注意】編集ガード無効（git なし）。メインのコード編集を止められず、gstack も導入できない（Git と Node.js と Bun が無い）。$LEAD: $WG_GIT; $WG_NODE; $WG_BUN" ]' "$BGS"
bgs 1 "git"
t "Windows・Git だけ無い: Git の winget だけ（git なし の文言は残す）" \
  '[ "$BGS" = "【注意】編集ガード無効（git なし）。メインのコード編集を止められず、gstack も導入できない（Git が無い）。$LEAD: $WG_GIT" ]' "$BGS"
bgs 0 "bun"
t "Windows 以外・Bun が無い: winget を出さず README の手順" \
  '[ "$BGS" = "【注意】gstack: 未導入または更新できない（Bun が無い）。README の手順で入れて起動し直すよう利用者に伝える。" ]' "$BGS"
bgs 0 "node"
t "Windows 以外では Node.js が無くても足りないものに入れない" '! printf "%s" "$BGS" | grep -q "Node.js\|winget"' "$BGS"
bgs 0 "git bun"
t "Windows 以外・Git が無い: 今までの文（winget なし）" \
  '[ "$BGS" = "【注意】編集ガード無効（git なし）。メインのコード編集を止められず、gstack も導入できない。Git を入れて起動し直すよう利用者に伝える。" ]' "$BGS"

echo "── hooks.log の切り詰め ──"
mkdir -p "$(dirname "$HLOG")"; : >"$HLOG"
for i in $(seq 1 1500); do printf 'old %s\n' "$i"; done >>"$HLOG"
check "（切り詰めの前の拒否）" guard-subagent deny "$(A "" Agent executor fable)"
t "1500 行を超えたら最後の 1000 行に切り詰める" '[ "$(wc -l <"$HLOG" | tr -d " ")" = 1000 ] && tail -n 1 "$HLOG" | grep -q MITSUISHI-AGENT-002 && head -n 1 "$HLOG" | grep -qx "old 502"' "$(wc -l <"$HLOG")"

echo "── session-start（偽の gstack） ──"
# 偽の gstack の中身（checkout でこの中身が作業コピーに入る）
FAKE_SRC="$TMP/fake-src"; mkdir -p "$FAKE_SRC/bin"
cat >"$FAKE_SRC/setup" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$FAKE_LOG/setup.calls"
echo "SETUP-OUTPUT-BODY"
if [ -n "$FAKE_SETUP_GRANDCHILD" ]; then sleep 6171 & echo $! >"$FAKE_LOG/grandchild.pid"; fi
[ -n "$FAKE_SETUP_SLEEP" ] && sleep "$FAKE_SETUP_SLEEP"
[ -n "$FAKE_SETUP_FAIL" ] && exit 1
exit 0
EOF
cat >"$FAKE_SRC/bin/gstack-config" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$FAKE_LOG/config.calls"
case "$1" in
  get) v=$(grep "^$2=" "$FAKE_LOG/cfg" 2>/dev/null | tail -1); echo "${v#*=}" ;;
  set) echo "$2=$3" >>"$FAKE_LOG/cfg" ;;
esac
EOF
chmod +x "$FAKE_SRC/setup" "$FAKE_SRC/bin/gstack-config"
# 偽の git（gstack の操作だけ真似る。git の判定 -c safe.directory=... は本物へ）と偽の bun
FAKEBIN="$TMP/fakebin"; mkdir -p "$FAKEBIN"
cat >"$FAKEBIN/git" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "-c" ] && exec "$REAL_GIT" "$@"
echo "$*" >>"$FAKE_LOG/git.calls"
D=""; [ "$1" = "-C" ] && { D="$2"; shift 2; }
case "$1" in
  init) shift; [ "$1" = -q ] && shift; mkdir -p "$1/.git"; exit 0 ;;
  fetch) [ -n "$FAKE_GIT_FAIL" ] && { echo "fatal: 偽の fetch 失敗" >&2; exit 1; }; exit 0 ;;
  checkout) sha="${*: -1}"; cp -R "$FAKE_SRC/." "$D/" && echo "$sha" >"$D/.git/HEADSHA"; exit $? ;;
  rev-parse)
    case "$2" in
      HEAD) cat "$D/.git/HEADSHA" 2>/dev/null || exit 128 ;;
      --git-dir) [ -d "$D/.git" ] && echo .git || exit 128 ;;
      *) exit 128 ;;
    esac
    exit 0 ;;
esac
exit 0
EOF
printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKEBIN/bun"
printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKEBIN/node"
# 偽の mv（FAKE_MV_FAIL があれば状態ファイルの置き換えだけ失敗させる）
REAL_MV=$(command -v mv); export REAL_MV
cat >"$FAKEBIN/mv" <<'EOF'
#!/usr/bin/env bash
case "$*" in *state.tmp.*) [ -n "$FAKE_MV_FAIL" ] && { echo "$*" >>"$FAKE_LOG/mv.calls"; echo "mv: 偽の失敗" >&2; exit 1; } ;; esac
exec "$REAL_MV" "$@"
EOF
# 偽の setsid（呼ばれたことを記録して、そのまま実行する）は別のフォルダに置き、使うテストだけ PATH に足す
FAKESID="$TMP/fakesid"; mkdir -p "$FAKESID"
printf '#!/usr/bin/env bash\necho "$*" >>"$FAKE_LOG/setsid.calls"\nexec "$@"\n' >"$FAKESID/setsid"
chmod +x "$FAKEBIN/git" "$FAKEBIN/bun" "$FAKEBIN/node" "$FAKEBIN/mv" "$FAKESID/setsid"
export FAKE_SRC

N=0
# fresh: 新しい一時 HOME と偽の gstack の置き場（既定は GSTACK_DIR=$HOME/gs）
fresh() {
  N=$((N + 1))
  SH="$TMP/s$N"; mkdir -p "$SH"
  export FAKE_LOG="$SH/fake"; mkdir -p "$FAKE_LOG"
  printf 'telemetry=off\n' >"$FAKE_LOG/cfg"
  GD="$SH/gs"; SD="$SH/.claude/mitsuishi-dev"
  mkdir -p "$SD/full"; : >"$SD/full/t"   # 宣言した状態（既定の注入は別に確かめる）
}
# ss [環境変数=値 ...] : session-start を走らせて SS_OUT に。cwd は SS_CWD（既定は git の中）
ss() {
  SS_OUT=$(printf '{"session_id":"t","hook_event_name":"SessionStart","cwd":"%s"}' "$(jstr "${SS_CWD:-$REPO}")" \
    | env HOME="$SH" PATH="$FAKEBIN:$PATH" GSTACK_DIR="$GD" "$@" bash "$HOOKS/session-start" 2>&1)
}
bgrun() { env HOME="$SH" PATH="$FAKEBIN:$PATH" GSTACK_DIR="$GD" "$@" bash "$HOOKS/lib/gstack-bg.sh" run; }
# wait_for <条件> : 最大 30 秒（CI や負荷の高い PC でも揺れないように）、0.2 秒ごとに見る
wait_for() { local i=0; while [ $i -lt 150 ]; do eval "$1" && return 0; sleep 0.2; i=$((i + 1)); done; return 1; }
bg_done() { [ -f "$SD/state" ] && [ ! -d "$SD/gstack.lock" ] && grep -q "^last_attempt=[1-9]" "$SD/state"; }
st() { sed -n "s/^$1=//p" "$SD/state" 2>/dev/null; }
calls() { cat "$FAKE_LOG/$1.calls" 2>/dev/null; }
ctx_has() { printf '%s' "$SS_OUT" | grep -q -- "$1"; }
# sysmsg: SS_OUT を JSON.parse して最上位の systemMessage を出す（無ければ空。JSON が壊れていれば PARSE-ERROR）
sysmsg() {
  printf '%s' "$SS_OUT" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const j=JSON.parse(s);process.stdout.write(j.systemMessage||"")}catch(e){process.stdout.write("PARSE-ERROR")}})'
}
HAS_NODE=0; command -v node >/dev/null 2>&1 && HAS_NODE=1

# 初回
fresh
S0=$(now)
ss FAKE_SETUP_SLEEP=8
EL=$(( $(now) - S0 ))
t "初回: setup が 8 秒かかっても session-start は待たない（6 秒未満）" '[ "$EL" -lt 6 ]' "$EL 秒"
t "初回: JSON の形（SessionStart と additionalContext）" \
  'ctx_has "\"hookEventName\": \"SessionStart\"" && ctx_has "\"additionalContext\": \"<mitsuishi-dev>"'
t "初回: 生の改行が文字列の中に無い（1 行の JSON 文字列）" \
  '[ "$(printf "%s\n" "$SS_OUT" | grep -c additionalContext)" = 1 ] && printf "%s" "$SS_OUT" | grep additionalContext | grep -q "</mitsuishi-dev>\"$"'
t "初回: 案内 3 行（役目・止められたら利用者に相談・README の URL）" \
  'ctx_has "このプラグイン（mitsuishi-dev）は" && ctx_has "自分で止めずに利用者に相談する" && ctx_has "説明: https://github.com/"'
t "初回: 注入文に止め方（環境変数）を書かない" '! ctx_has "MITSUISHI_HOOKS_OFF"' "$SS_OUT"
t "初回: ルール・MODELS.md を注入" 'ctx_has "社内標準 開発ワークフロー" && ctx_has "TOP_ALIASES" && ctx_has "TOP_PREFIXES"'
t "初回: 状態は「導入中」" 'ctx_has "gstack: 導入中"' "$SS_OUT"
t "初回（導入中）: 利用者向けの 1 行（systemMessage）は出さない" '! ctx_has "systemMessage"' "$SS_OUT"
if command -v node >/dev/null 2>&1; then
  t "初回: node で JSON.parse できる" \
    'printf "%s" "$SS_OUT" | node -e "let s=\"\";process.stdin.on(\"data\",d=>s+=d).on(\"end\",()=>{const j=JSON.parse(s);process.exit(j.hookSpecificOutput.additionalContext.includes(\"TOP_ALIASES\")?0:1)})"'
else
  skip "node で JSON.parse" "node が無い"
fi
t "初回: 裏の導入が 15 秒以内に終わり状態ファイルに書かれる" 'wait_for bg_done && [ "$(st last_success)" -gt 0 ] && [ "$(st fail_count)" = 0 ]' "$(cat "$SD/state" 2>/dev/null)"
t "初回: pins.json の sha を fetch して checkout" \
  'calls git | grep -q "fetch -q --depth 1 https://github.com/garrytan/gstack.git $PIN" && calls git | grep -q "checkout -q --detach $PIN" && [ "$(st head)" = "$PIN" ]' "$(calls git)"
t "初回: setup -q --no-plan-tune-hooks を 1 回" '[ "$(calls setup)" = "-q --no-plan-tune-hooks" ]' "$(calls setup)"
t "初回: 設定は違う 2 つだけ set（auto_upgrade=false・codex_reviews=disabled）、同じ telemetry は書かない" \
  'calls config | grep -qx "set auto_upgrade false" && calls config | grep -qx "set codex_reviews disabled" && ! calls config | grep -q "^set telemetry"' "$(calls config)"
t "初回: gstack の出力本文はログだけ（注入文に出さない）" 'grep -q SETUP-OUTPUT-BODY "$SD/gstack.log" && ! ctx_has SETUP-OUTPUT-BODY'
t "gstack-upgrade を呼ばない（コードに無い）" '! grep -v "^[[:space:]]*#" "$HOOKS/session-start" "$HOOKS/lib/gstack-bg.sh" | grep -q "gstack-upgrade"'

# 2 回目（印が新しい）
: >"$FAKE_LOG/git.calls"; : >"$FAKE_LOG/setup.calls"
ss
t "2 回目: 状態は「導入済」と最終更新日" 'ctx_has "gstack: 導入済（最終更新 [0-9]\{4\}-[0-9][0-9]-[0-9][0-9]）。"' "$SS_OUT"
sleep 1
t "2 回目: 印が新しいときは更新しない（fetch・setup を呼ばない）" '! calls git | grep -q fetch && [ -z "$(calls setup)" ]' "$(calls git)"

# 印が未来
printf 'last_success=%s\nhead=%s\nfail_count=0\nlast_attempt=%s\n' $(( $(now) + 999999 )) "$PIN" $(( $(now) + 999999 )) >"$SD/state"
: >"$FAKE_LOG/git.calls"
ss
# 待ち条件: bg_done を見た後に st を読むまでの間に、裏の処理がロックを取って途中の状態（last_success=0）を書くことがある。
# 完了の印は last_success が 0 より大きく今以下で、読んだ後もロックが無いこと
t "印が未来: 古いとみなして裏で更新する" 'wait_for "bg_done && _s=\$(st last_success) && [ \"\$_s\" -gt 0 ] && [ \"\$_s\" -le \"\$(now)\" ] && [ ! -d \"\$SD/gstack.lock\" ]" && calls git | grep -q fetch' "$(cat "$SD/state")"

# 状態ファイルが壊れている
printf 'garbage\n\001\002last_success=abc\nhead=xyz\n' >"$SD/state"
: >"$FAKE_LOG/git.calls"
ss
t "状態ファイルが壊れている: 古いとみなして裏で更新し、書き直す" 'wait_for bg_done && calls git | grep -q fetch && [ "$(st head)" = "$PIN" ]' "$(cat "$SD/state")"

# HEAD 不一致（前回は未完了）
printf 'last_success=%s\nhead=%s\nfail_count=0\nlast_attempt=%s\n' "$(now)" "1111111111111111111111111111111111111111" "$(now)" >"$SD/state"
: >"$FAKE_LOG/git.calls"
ss
t "HEAD 不一致: 前回は未完了とみなして裏で更新する" 'wait_for "bg_done && [ \"\$(st head)\" = \"$PIN\" ]" && calls git | grep -q fetch' "$(cat "$SD/state")"

# 今の HEAD はキャッシュする（状態の判定で git rev-parse HEAD は 1 回まで）
: >"$FAKE_LOG/git.calls"
ss
t "状態の判定で git rev-parse HEAD は 1 回まで" '[ "$(calls git | grep -c "rev-parse HEAD")" -le 1 ] && ctx_has "gstack: 導入済"' "$(calls git)"

# 固定が上がった（今の HEAD が pins.json と違う）なら、前回の成功が新しくてもすぐ走らせる
OLDSHA=2222222222222222222222222222222222222222
echo "$OLDSHA" >"$GD/.git/HEADSHA"
printf 'last_success=%s\nhead=%s\nfail_count=0\nlast_attempt=%s\n' "$(now)" "$OLDSHA" "$(now)" >"$SD/state"
: >"$FAKE_LOG/git.calls"; : >"$FAKE_LOG/setup.calls"
ss
t "固定が上がった: 成功から 24 時間未満でもすぐ fetch・setup する" 'wait_for "bg_done && [ \"\$(st head)\" = \"$PIN\" ]" && calls git | grep -q fetch && [ -n "$(calls setup)" ]' "$(cat "$SD/state"; calls git)"
t "固定が上がった: 自分で入れた版ではないので上書きの知らせは出さない" '[ ! -e "$SD/gstack-overwrote" ]'

# HEAD が固定と同じなら、24 時間ごとに設定をそろえるだけ（fetch・setup はしない）
printf 'last_success=%s\nhead=%s\nfail_count=0\nlast_attempt=%s\n' $(( $(now) - 90000 )) "$PIN" $(( $(now) - 90000 )) >"$SD/state"
: >"$FAKE_LOG/git.calls"; : >"$FAKE_LOG/setup.calls"; : >"$FAKE_LOG/config.calls"
ss
t "24 時間たった・HEAD は固定と同じ: 設定をそろえるだけ" \
  'wait_for "bg_done && [ \"\$(st last_success)\" -gt $(( $(now) - 100 )) ]" && ! calls git | grep -q fetch && ! calls git | grep -q checkout && [ -z "$(calls setup)" ] && calls config | grep -q "^get auto_upgrade"' "$(cat "$SD/state"; calls git; calls config)"

# 利用者が自分で入れた gstack（HEAD が固定と違い、状態にも無い）を上書きした日は一度だけ知らせる
fresh
mkdir -p "$GD/.git"; echo 3333333333333333333333333333333333333333 >"$GD/.git/HEADSHA"
bgrun
t "自分で入れた gstack を固定の版に上書きした" '[ "$(st head)" = "$PIN" ] && [ -e "$SD/gstack-overwrote" ]' "$(cat "$SD/state"; ls "$SD")"
ss
t "上書きした日は状態の 1 行で知らせる（--depth 1 で浅い取得になったことも）" 'ctx_has "固定の版に置き換えた" && ctx_has "3333333" && ctx_has "depth 1" && ctx_has "shallow"' "$SS_OUT"
ss
t "上書きの知らせは一度だけ" '! ctx_has "固定の版に置き換えた"' "$SS_OUT"
t "導入済（正常）: 利用者向けの 1 行（systemMessage）は出さない" 'ctx_has "gstack: 導入済" && ! ctx_has "systemMessage"' "$SS_OUT"

# 失敗
fresh
ss FAKE_GIT_FAIL=1
t "失敗: 連続失敗回数が 1 になる" 'wait_for "bg_done && [ \"\$(st fail_count)\" = 1 ]"' "$(cat "$SD/state" 2>/dev/null)"
t "失敗: ログに手で直す手順" 'grep -q "手で直す: cd .* git fetch --depth 1 .* ./setup -q --no-plan-tune-hooks" "$SD/gstack.log"'
t "失敗: 手で直す手順に index.lock の片付けと git stash -u" 'grep "手で直す:" "$SD/gstack.log" | grep -q "rm -f .git/index.lock" && grep "手で直す:" "$SD/gstack.log" | grep -q "git stash -u"' "$(grep "手で直す:" "$SD/gstack.log")"
: >"$FAKE_LOG/git.calls"
ss
sleep 1
t "失敗から 1 時間未満は何もしない" '! calls git | grep -q fetch && ctx_has "未導入（前回の導入に失敗"' "$SS_OUT"
if [ "$HAS_NODE" = 1 ]; then
  t "前回の導入に失敗: 利用者向けの 1 行（systemMessage）にログのパス、JSON は正しいまま" \
    'M=$(sysmsg); [[ $M == "gstack の導入・更新に失敗しています。ログ: "*gstack.log ]] && [ "$(printf "%s\n" "$M" | wc -l | tr -d " ")" = 1 ]' "$(sysmsg)"
else
  skip "前回の導入に失敗: systemMessage" "node が無い"
fi
printf 'last_success=0\nhead=\nfail_count=1\nlast_attempt=%s\n' $(( $(now) - 3700 )) >"$SD/state"
ss
t "失敗から 1 時間たてば再試行して成功で 0 に戻す" 'wait_for "bg_done && [ \"\$(st fail_count)\" = 0 ]" && calls git | grep -q fetch' "$(cat "$SD/state")"
printf 'last_success=0\nhead=\nfail_count=3\nlast_attempt=%s\n' "$(now)" >"$SD/state"
ss
t "3 回続けて失敗: 状態行にログのパスと手で直す手順" \
  'ctx_has "【注意】gstack の更新に 3 回続けて失敗" && ctx_has "gstack.log" && ctx_has "./setup -q --no-plan-tune-hooks"' "$SS_OUT"
if [ "$HAS_NODE" = 1 ]; then
  t "3 回続けて失敗: 利用者向けの 1 行（systemMessage）にログのパス、JSON は正しいまま" \
    'M=$(sysmsg); [[ $M == "gstack の導入・更新に失敗しています。ログ: "*gstack.log ]]' "$(sysmsg)"
else
  skip "3 回続けて失敗: systemMessage" "node が無い"
fi

# ロック（持ち主の PID が生きていれば古くない。死んでいれば古い。生きていても打ち切り時間 + 300 秒を過ぎれば古い）
sleep 600 >/dev/null 2>&1 & LIVE=$!
sleep 0 & DEAD=$!; wait "$DEAD" 2>/dev/null
fresh
mkdir -p "$SD/gstack.lock"; printf '%s %s\n' "$LIVE" "$(now)" >"$SD/gstack.lock/info"
ss
sleep 1
t "新しいロック（持ち主が生きている）があれば走らせず「導入中」" 'ctx_has "gstack: 導入中（裏で作業中" && [ -z "$(calls git)" ]' "$SS_OUT"
printf '%s %s\n' "$LIVE" $(( $(now) - 700 )) >"$SD/gstack.lock/info"
ss
sleep 1
t "打ち切り時間が書かれていないロックは 900 + 300 秒まで新しいとみなす（700 秒前は走らせない）" 'ctx_has "gstack: 導入中（裏で作業中" && [ -z "$(calls git)" ]' "$SS_OUT"
printf '%s %s 300\n' "$LIVE" $(( $(now) - 700 )) >"$SD/gstack.lock/info"
ss
t "打ち切り 300 秒のロックは、持ち主が生きていても 600 秒より古ければ取り直して走らせる" 'wait_for bg_done && calls setup | grep -q no-plan-tune-hooks' "$(cat "$SD/gstack.log" 2>/dev/null)"
fresh
mkdir -p "$SD/gstack.lock"; printf '99999 %s\n' $(( $(now) - 1300 )) >"$SD/gstack.lock/info"
ss
t "打ち切り時間が書かれていないロックも 1200 秒より古ければ取り直す" 'wait_for bg_done && calls setup | grep -q no-plan-tune-hooks' "$(cat "$SD/gstack.log" 2>/dev/null)"
fresh
mkdir -p "$SD/gstack.lock"; printf '%s %s 300\n' "$DEAD" "$(now)" >"$SD/gstack.lock/info"
ss
t "持ち主の PID が死んでいるロックは、時刻が新しくても取り直して走らせる" 'wait_for bg_done && calls setup | grep -q no-plan-tune-hooks' "$(cat "$SD/gstack.log" 2>/dev/null)"
t "状態はロックを取った後に読み直す（cmd_run で state_read は lock_take より後）" \
  'awk "/^cmd_run\\(\\) \\{/{f=1} f&&/state_read/&&!s{s=NR} f&&/lock_take/&&!l{l=NR} f&&/^}/{exit} END{exit !(l&&s&&l<s)}" "$HOOKS/lib/gstack-bg.sh"'
kill "$LIVE" 2>/dev/null
# 裏の処理は setsid があれば別のセッションで起動する
fresh
ss PATH="$FAKESID:$FAKEBIN:$PATH"
t "setsid があれば裏の処理を setsid で起動する" 'wait_for bg_done && grep -q "gstack-bg.sh run" "$FAKE_LOG/setsid.calls"' "$(cat "$FAKE_LOG/setsid.calls" 2>/dev/null)"
# 状態ファイルの書き込み（mv）に失敗したら数回やり直してログに残す
fresh
bgrun FAKE_MV_FAIL=1
t "状態ファイルの mv の失敗は 5 回やり直してログに残す" '[ "$(grep -c . "$FAKE_LOG/mv.calls" 2>/dev/null)" -ge 5 ] && grep -q "状態ファイルを書けない" "$SD/gstack.log"' "$(cat "$FAKE_LOG/mv.calls" 2>/dev/null; tail -n 3 "$SD/gstack.log")"
# .git の古いロックの片付けは、ロックを確かに持っているときだけ
fresh
mkdir -p "$GD/.git"; touch -d "@$(( $(now) - 7200 ))" "$GD/.git/index.lock"
( export HOME="$SH" GSTACK_DIR="$GD"; . "$HOOKS/lib/gstack-bg.sh"; BG_TIMEOUT=300; clean_git_locks )
t "ロックを持っていなければ .git の古いロックを片付けない" '[ -e "$GD/.git/index.lock" ]'

fresh
bgrun FAKE_SETUP_SLEEP=2 & P1=$!
bgrun FAKE_SETUP_SLEEP=2 & P2=$!
bgrun FAKE_SETUP_SLEEP=2 & P3=$!
wait $P1 $P2 $P3
t "同時に 3 本起動してもロックで 1 本だけ（setup 1 回）" '[ "$(calls setup | wc -l | tr -d " ")" = 1 ] && [ ! -d "$SD/gstack.lock" ]' "$(calls setup)"
fresh
mkdir -p "$SD/gstack.lock"; printf '99999 %s\n' $(( $(now) - 5000 )) >"$SD/gstack.lock/info"
bgrun FAKE_SETUP_SLEEP=2 & P1=$!
bgrun FAKE_SETUP_SLEEP=2 & P2=$!
bgrun FAKE_SETUP_SLEEP=2 & P3=$!
bgrun FAKE_SETUP_SLEEP=2 & P4=$!
wait $P1 $P2 $P3 $P4
t "古いロックを同時に 4 本が取り直しても 1 本だけ（setup 1 回）" '[ "$(calls setup | wc -l | tr -d " ")" = 1 ] && [ ! -d "$SD/gstack.lock" ] && ! ls -d "$SD"/gstack.lock.* >/dev/null 2>&1' "$(calls setup; ls -a "$SD")"

# 打ち切り時間（初回の導入 900 秒・更新 300 秒）はロックに書く
fresh
bgrun FAKE_SETUP_SLEEP=3 & P1=$!
wait_for '[ -f "$SD/gstack.lock/info" ]'
t "初回の導入の打ち切りは 900 秒" '[ "$(awk "{print \$3}" "$SD/gstack.lock/info" 2>/dev/null)" = 900 ]' "$(cat "$SD/gstack.lock/info" 2>/dev/null)"
wait $P1
echo 4444444444444444444444444444444444444444 >"$GD/.git/HEADSHA"
bgrun FAKE_SETUP_SLEEP=3 & P1=$!
wait_for '[ -f "$SD/gstack.lock/info" ]'
t "更新の打ち切りは 300 秒" '[ "$(awk "{print \$3}" "$SD/gstack.lock/info" 2>/dev/null)" = 300 ]' "$(cat "$SD/gstack.lock/info" 2>/dev/null)"
wait $P1
t "待機ループの間隔は 1 秒（0.5 秒の sleep を使わない）" '! grep -q "sleep 0\.5" "$HOOKS/lib/gstack-bg.sh"'

# gstack の .git に残った古い *.lock を作業の前に片付ける（新しいものは残す）
touch -d "@$(( $(now) - 7200 ))" "$GD/.git/index.lock"
mkdir -p "$GD/.git/refs"; touch "$GD/.git/refs/new.lock"
echo 5555555555555555555555555555555555555555 >"$GD/.git/HEADSHA"
bgrun
t "古い .git/index.lock を片付け、新しい *.lock は残す" '[ ! -e "$GD/.git/index.lock" ] && [ -e "$GD/.git/refs/new.lock" ] && grep -q "古いロック" "$SD/gstack.log"' "$(ls -la "$GD/.git" "$GD/.git/refs"; tail -n 5 "$SD/gstack.log")"

# 打ち切り
fresh
S0=$(now)
bgrun MITSUISHI_GSTACK_TIMEOUT=2 FAKE_SETUP_SLEEP=30 FAKE_SETUP_GRANDCHILD=1
EL=$(( $(now) - S0 ))
t "打ち切り: 2 秒の打ち切りで 10 秒以内に戻る" '[ "$EL" -lt 10 ]' "$EL 秒"
t "打ち切り: 失敗として数え、ログに残す" '[ "$(st fail_count)" = 1 ] && grep -q "打ち切り" "$SD/gstack.log"' "$(cat "$SD/state")"
GC=$(cat "$FAKE_LOG/grandchild.pid" 2>/dev/null)
sleep 1
t "打ち切り: 偽 setup の孫プロセス（PID を記録）が残らない" '[ -n "$GC" ] && ! kill -0 "$GC" 2>/dev/null' "孫 PID=${GC:-記録なし}"
[ -n "$GC" ] && kill -9 "$GC" 2>/dev/null
# 打ち切り時間の環境変数が正の整数でなければ既定に戻す
for v in abc 0 -5 '3 4'; do
  fresh
  bgrun "MITSUISHI_GSTACK_TIMEOUT=$v" FAKE_SETUP_SLEEP=2 & P1=$!
  wait_for '[ -f "$SD/gstack.lock/info" ]'
  t "MITSUISHI_GSTACK_TIMEOUT=$v は既定の 900 秒に戻す" '[ "$(awk "{print \$3}" "$SD/gstack.lock/info" 2>/dev/null)" = 900 ]' "$(cat "$SD/gstack.lock/info" 2>/dev/null)"
  wait $P1
  t "MITSUISHI_GSTACK_TIMEOUT=$v でも導入は成功する" '[ "$(st fail_count)" = 0 ] && [ "$(st last_success)" -gt 0 ]' "$(cat "$SD/state" 2>/dev/null; tail -n 3 "$SD/gstack.log" 2>/dev/null)"
done

# 作業コピーの扱い
fresh
mkdir -p "$SH/.claude/skills/gstack"; echo keep >"$SH/.claude/skills/gstack/junk"
env HOME="$SH" PATH="$FAKEBIN:$PATH" bash "$HOOKS/lib/gstack-bg.sh" run
t "既定の場所で .git を読めないときは日時つきの名前に退避して入れ直す" \
  'ls -d "$SH/.claude/skills/gstack.bak-"* >/dev/null 2>&1 && grep -q keep "$SH"/.claude/skills/gstack.bak-*/junk && [ -e "$SH/.claude/skills/gstack/.git" ] && [ "$(st fail_count)" = 0 ]' "$(ls -a "$SH/.claude/skills" 2>&1)"
fresh
mkdir -p "$GD"; echo keep >"$GD/junk"
bgrun
t "既定でない場所の異常は消さず・退避せず、失敗として数える" \
  '[ -f "$GD/junk" ] && [ ! -e "$GD/.git" ] && ! ls -d "$GD".bak-* >/dev/null 2>&1 && [ "$(st fail_count)" = 1 ] && grep -q "git の作業コピーではない" "$SD/gstack.log"'

# git の外・git が無い・停止
fresh
SS_CWD="$OUTSIDE" ss
sleep 1
t "git のリポジトリの外で始めても gstack の導入を裏で始める（BG_ACTION=run 相当）" 'ctx_has "gstack: 導入中（裏で導入を始めた" && ! ctx_has "リポジトリの外" && wait_for bg_done && [ "$(st fail_count)" = 0 ] && [ -n "$(calls git)" ]' "$SS_OUT"
if PATH="$NOGIT_PATH" command -v git >/dev/null 2>&1; then
  skip "git が無いときの状態行" "git を外した PATH を作れない"
else
  SS_OUT=$(printf '{"cwd":"%s"}' "$(jstr "$REPO")" | env HOME="$SH" PATH="$NOGIT_PATH" bash "$HOOKS/session-start" 2>&1)
  t "git が無い: 状態行は「編集ガード無効（git なし）」" 'ctx_has "編集ガード無効（git なし）"' "$SS_OUT"
  t "git が無い: 利用者向けの 1 行（systemMessage）で Git を入れるよう伝える" 'ctx_has "\"systemMessage\": \"Git が見つからない"' "$SS_OUT"
  SS_OUT=$(printf '{"session_id":"t","source":"compact","cwd":"%s"}' "$(jstr "$REPO")" | env HOME="$SH" PATH="$NOGIT_PATH" bash "$HOOKS/session-start" 2>&1)
  t "compact で有効のままかつ git が無い: systemMessage は 2 行を改行でつなぐ" \
    'ctx_has "\"systemMessage\": \"社内の決まり: 有効（/mitsuishi-dev:light で戻す）\\\\nGit が見つからない"' "$SS_OUT"
fi
ss MITSUISHI_HOOKS_OFF=session-start
t "MITSUISHI_HOOKS_OFF=session-start: 何も出さない" '[ -z "$SS_OUT" ]' "$SS_OUT"
ss MITSUISHI_HOOKS_OFF=1
t "MITSUISHI_HOOKS_OFF=1: 何も出さない" '[ -z "$SS_OUT" ]'
SS_CWD="$OUTSIDE" ss MITSUISHI_HOOKS_OFF=planner-edit
t "MITSUISHI_HOOKS_OFF=planner-edit: session-start は動く" 'ctx_has "<mitsuishi-dev>"'

# 制御文字を落とす
CP="$TMP/plugin-copy"; cp -R "$CLAUDE_PLUGIN_ROOT" "$CP"
printf 'ベル\007エスケープ\033[31m赤\033[0m CR\r\n' >>"$CP/MODELS.md"
SS_OUT=$(printf '{"session_id":"t","cwd":"%s"}' "$(jstr "$OUTSIDE")" | env HOME="$SH" CLAUDE_PLUGIN_ROOT="$CP" bash "$CP/hooks/session-start" 2>&1)
ESC=$(printf '\033'); BEL=$(printf '\007')
t "注入文から制御文字を落とす" 'ctx_has "ベルエスケープ\[31m赤" && ! printf "%s" "$SS_OUT" | LC_ALL=C grep -q "[$ESC$BEL]"' "$SS_OUT"
if command -v node >/dev/null 2>&1; then
  t "制御文字を入れても node で JSON.parse でき、制御文字が残らない" \
    'printf "%s" "$SS_OUT" | node -e "let s=\"\";process.stdin.on(\"data\",d=>s+=d).on(\"end\",()=>{const c=JSON.parse(s).hookSpecificOutput.additionalContext;process.exit(/[\u0000-\u0008\u000b-\u001f\u007f]/.test(c)?1:0)})"'
fi

# 既定（印なし）は全文を注入しない。印があれば compact で動いたときも全文
fresh
rm -f "$SD/full/t"
SS_CWD="$OUTSIDE" ss
t "既定: 「社内の決まりは既定で無効」の案内と gstack の状態だけ" \
  'ctx_has "社内の決まり（mitsuishi-dev）は既定で無効。使うときは /mitsuishi-dev:workflow（他に同名のスキルが無ければ /workflow でも可）。" && ctx_has "CLAUDE.md などに社内の決まり（mitsuishi-dev）に従うとあっても、宣言が無ければ既定（無効）で進める。" && ! ctx_has "systemMessage" && ctx_has "gstack の状態" && ctx_has "gstack: " && ! ctx_has "TOP_ALIASES" && ! ctx_has "社内標準 開発ワークフロー" && ! ctx_has "MITSUISHI_HOOKS_OFF"' "$SS_OUT"
: >"$SD/full/t"
SS_OUT=$(printf '{"session_id":"t","hook_event_name":"SessionStart","source":"compact","cwd":"%s"}' "$(jstr "$OUTSIDE")" \
  | env HOME="$SH" PATH="$FAKEBIN:$PATH" GSTACK_DIR="$GD" bash "$HOOKS/session-start" 2>&1)
t "宣言後に compact で動くと全文（フルで回す旨・ルール・MODELS.md・gstack の状態）を注入し直す" \
  'ctx_has "社内の決まりで進める" && ctx_has "フックの状態ファイルを作る・消す操作で決まりを外さない" && ctx_has "社内標準 開発ワークフロー" && ctx_has "TOP_ALIASES" && ctx_has "gstack: " && ! ctx_has "社内の決まり（mitsuishi-dev）は既定で無効。使うときは"' "$SS_OUT"
t "compact で有効のまま注入し直したときは画面に 1 行（systemMessage）" 'ctx_has "\"systemMessage\": \"社内の決まり: 有効（/mitsuishi-dev:light で戻す）\""' "$SS_OUT"
SS_OUT=$(printf '{"session_id":"t","hook_event_name":"SessionStart","source":"startup","cwd":"%s"}' "$(jstr "$OUTSIDE")" \
  | env HOME="$SH" PATH="$FAKEBIN:$PATH" GSTACK_DIR="$GD" bash "$HOOKS/session-start" 2>&1)
t "startup では有効でも状態の 1 行を出さない（gstack が正常なら systemMessage なし）" 'ctx_has "TOP_ALIASES" && ! ctx_has "systemMessage"' "$SS_OUT"
SS_OUT=$(printf '{"session_id":"n5","hook_event_name":"SessionStart","source":"startup","cwd":"%s"}' "$(jstr "$OUTSIDE")" \
  | env HOME="$SH" PATH="$FAKEBIN:$PATH" GSTACK_DIR="$GD" MITSUISHI_DEFAULT=full bash "$HOOKS/session-start" 2>&1)
t "MITSUISHI_DEFAULT=full: 印が無くても起動時に全文を注入" 'ctx_has "社内の決まりで進める" && ctx_has "社内標準 開発ワークフロー" && ctx_has "TOP_ALIASES"' "$SS_OUT"
mkdir -p "$SD/light"; : >"$SD/light/n5"
SS_OUT=$(printf '{"session_id":"n5","hook_event_name":"SessionStart","source":"compact","cwd":"%s"}' "$(jstr "$OUTSIDE")" \
  | env HOME="$SH" PATH="$FAKEBIN:$PATH" GSTACK_DIR="$GD" MITSUISHI_DEFAULT=full bash "$HOOKS/session-start" 2>&1)
t "MITSUISHI_DEFAULT=full で外したセッションは「外している」の案内だけ" 'ctx_has "このセッションでは社内の決まり（mitsuishi-dev）を外している。" && ! ctx_has "TOP_ALIASES" && ! ctx_has "systemMessage"' "$SS_OUT"
SS_OUT=$(printf '{"session_id":"other","hook_event_name":"SessionStart","source":"clear","cwd":"%s"}' "$(jstr "$OUTSIDE")" \
  | env HOME="$SH" PATH="$FAKEBIN:$PATH" GSTACK_DIR="$GD" bash "$HOOKS/session-start" 2>&1)
t "印の無い別の session_id（clear で変わった後）は既定の注入" 'ctx_has "既定で無効" && ! ctx_has "TOP_ALIASES"' "$SS_OUT"
SS_OUT=$(printf '{"session_id":"../full/t","hook_event_name":"SessionStart","cwd":"%s"}' "$(jstr "$OUTSIDE")" \
  | env HOME="$SH" PATH="$FAKEBIN:$PATH" GSTACK_DIR="$GD" bash "$HOOKS/session-start" 2>&1)
t "危険な session_id では既定の注入" 'ctx_has "既定で無効" && ! ctx_has "TOP_ALIASES"' "$SS_OUT"

echo "── 決まりの見直しの時期（session-start） ──"
NOTE="決まりの見直しの時期（"   # 全角の括弧まで（全文を注入するとワークフロー規則の節にも同じ語がある）
fresh
RL="$SD/review/last"; mkdir -p "$SD/review"
SS_CWD="$OUTSIDE" ss
t "見直し: 前回の記録が無ければ促す（まだ一度もない）" 'ctx_has "${NOTE}まだ一度もない）。今の依頼が一区切りしたら、.*/skills/workflow/review.md を読んでその手順で見直す。今の依頼の邪魔はしない。"' "$SS_OUT"
t "見直し: 指す手順のパスが実在する" 'p=$(printf "%s" "$SS_OUT" | sed -n "s/.*一区切りしたら、\(.*review\.md\) を読んで.*/\1/p"); [ -n "$p" ] && [ -f "$p" ] && [ -f "${p%review.md}scripts/review-facts.mjs" ]' "$SS_OUT"
rm -f "$SD/full/t"
SS_CWD="$OUTSIDE" ss
t "見直し: 宣言していないセッションでも促す" 'ctx_has "既定で無効" && ctx_has "${NOTE}まだ一度もない）"' "$SS_OUT"
date +%Y-%m-%d >"$RL"
SS_CWD="$OUTSIDE" ss
t "見直し: 今日回していれば出さない" 'ctx_has "<mitsuishi-dev>" && ! ctx_has "$NOTE"' "$SS_OUT"
if D6=$(date -d "-6 days" +%Y-%m-%d 2>/dev/null) && D7=$(date -d "-7 days" +%Y-%m-%d 2>/dev/null); then
  echo "$D6" >"$RL"; SS_CWD="$OUTSIDE" ss
  t "見直し: 6 日前なら出さない" '! ctx_has "$NOTE"' "$SS_OUT"
  echo "$D7" >"$RL"; SS_CWD="$OUTSIDE" ss
  t "見直し: 7 日前なら前回の日付つきで促す" 'ctx_has "${NOTE}前回: $D7）"' "$SS_OUT"
  : >"$SD/full/t"
  SS_CWD="$OUTSIDE" ss
  t "見直し: 宣言したセッションでも促す" 'ctx_has "TOP_ALIASES" && ctx_has "${NOTE}前回: $D7）"' "$SS_OUT"
else
  skip "見直しの 6 日前・7 日前" "date -d が使えない"
fi
rm -f "$RL"
# node の無い PATH（偽の node を除いた偽のコマンドと、node を除いた PATH）
NONODE_FAKE="$TMP/nonode-fake"; mkdir -p "$NONODE_FAKE"
cp "$FAKEBIN/git" "$FAKEBIN/bun" "$FAKEBIN/mv" "$NONODE_FAKE/"
if [ "$IS_WIN" = 1 ]; then
  NONODE_PATH="$NONODE_FAKE:/usr/bin"
else
  NONODE="$TMP/nonode-bin"; mkdir -p "$NONODE"
  for f in /usr/local/bin/* /usr/bin/* /bin/*; do
    n="${f##*/}"; case "$n" in node|nodejs) continue ;; esac
    [ -e "$NONODE/$n" ] || ln -s "$f" "$NONODE/$n" 2>/dev/null
  done
  NONODE_PATH="$NONODE_FAKE:$NONODE"
fi
if PATH="$NONODE_PATH" command -v node >/dev/null 2>&1; then
  skip "見直し: node が無いとき" "node を外した PATH を作れない"
else
  SS_OUT=$(printf '{"session_id":"t","cwd":"%s"}' "$(jstr "$OUTSIDE")" \
    | env HOME="$SH" PATH="$NONODE_PATH" GSTACK_DIR="$GD" bash "$HOOKS/session-start" 2>&1)
  t "見直し: node が PATH に無ければ出さない" 'ctx_has "<mitsuishi-dev>" && ! ctx_has "$NOTE"' "$SS_OUT"
fi

echo "── CI のスクリプト ──"
if command -v node >/dev/null 2>&1; then
  # 一時リポジトリに今の中身を写し、基準のコミットを作る
  CR="$TMP/ci-repo"; mkdir -p "$CR"
  (cd "$ROOT" && tar cf - --exclude=.git --exclude=.gstack .) | (cd "$CR" && tar xf -)
  (cd "$CR" && "$REAL_GIT" init -q && "$REAL_GIT" checkout -q -B main \
    && "$REAL_GIT" add -A && "$REAL_GIT" -c user.email=t@example.invalid -c user.name=t commit -q -m base)
  cv() { (cd "$CR" && node scripts/check-version.mjs "$@" 2>&1); }
  OUT=$(cv main); RC=$?
  t "版の検査: 変更なしは成功" '[ $RC = 0 ] && printf "%s" "$OUT" | grep -q "版の検査: 成功"' "$OUT"
  echo "# x" >>"$CR/plugins/mitsuishi-dev/hooks/session-start"
  OUT=$(cv main); RC=$?
  t "版の検査: plugins を変えて版を上げ忘れると失敗（ファイル・版・直し方を出す）" \
    '[ $RC != 0 ] && printf "%s" "$OUT" | grep -q "::error::.*hooks/session-start.*今の版 .*基準（main）の版 .*直し方"' "$OUT"
  V=$(sed -n 's/.*"version": "\([^"]*\)".*/\1/p' "$CR/plugins/mitsuishi-dev/.claude-plugin/plugin.json")
  NV=$(echo "$V" | awk -F. '{print $1"."$2"."$3+1}')
  sed -i.bak "s/\"version\": \"$V\"/\"version\": \"$NV\"/" "$CR/plugins/mitsuishi-dev/.claude-plugin/plugin.json"; rm -f "$CR"/plugins/mitsuishi-dev/.claude-plugin/plugin.json.bak
  OUT=$(cv main); RC=$?
  t "版の検査: 1 か所だけ上げると 3 か所の不一致で失敗" '[ $RC != 0 ] && printf "%s" "$OUT" | grep -q "3 か所で一致しない"' "$OUT"
  sed -i.bak "s/\"version\": \"$V\"/\"version\": \"$NV\"/" "$CR/.claude-plugin/marketplace.json"; rm -f "$CR/.claude-plugin/marketplace.json.bak"
  sed -i.bak "s/^- $V /- $NV (2026-01-01) テスト\n- $V /" "$CR/CHANGELOG.md"; rm -f "$CR/CHANGELOG.md.bak"
  OUT=$(cv main); RC=$?
  t "版の検査: 3 か所そろえて上げれば成功" '[ $RC = 0 ]' "$OUT"
  OUT=$(cv 0000000000000000000000000000000000000000); RC=$?
  t "版の検査: 基準が 0（新ブランチ）なら main と比べる" '[ $RC = 0 ] && printf "%s" "$OUT" | grep -q "基準 main"' "$OUT"
  sed -i.bak "s/\"version\": \"$NV\"/\"version\": \"$V\"/g" "$CR/.claude-plugin/marketplace.json" "$CR/plugins/mitsuishi-dev/.claude-plugin/plugin.json"
  sed -i.bak "s/^- $NV (2026-01-01) テスト/- 0.9.0 (2026-01-01) テスト/" "$CR/CHANGELOG.md"
  sed -i.bak "s/\"version\": \"$V\"/\"version\": \"0.9.0\"/g" "$CR/.claude-plugin/marketplace.json" "$CR/plugins/mitsuishi-dev/.claude-plugin/plugin.json"
  OUT=$(cv main); RC=$?
  t "版の検査: 版を下げると失敗（semver で比較）" '[ $RC != 0 ] && printf "%s" "$OUT" | grep -q "版が上がっていない"' "$OUT"
  sed -i.bak "s/\"version\": \"0.9.0\"/\"version\": \"$V-rc.1\"/g" "$CR/.claude-plugin/marketplace.json" "$CR/plugins/mitsuishi-dev/.claude-plugin/plugin.json"
  sed -i.bak "s/^- 0.9.0 /- $V-rc.1 /" "$CR/CHANGELOG.md"
  OUT=$(cv main); RC=$?
  t "版の検査: 同じ版の rc は小さいとみなして失敗" '[ $RC != 0 ]' "$OUT"
  (cd "$CR" && "$REAL_GIT" checkout -q -- . && "$REAL_GIT" clean -qfd)
  sed -i.bak '/^TOP_ALIASES:/d' "$CR/plugins/mitsuishi-dev/MODELS.md"
  OUT=$(cv main); RC=$?
  t "版の検査: MODELS.md に TOP_ALIASES の行が無いと失敗" '[ $RC != 0 ] && printf "%s" "$OUT" | grep -q "TOP_ALIASES"' "$OUT"
  (cd "$CR" && "$REAL_GIT" checkout -q -- . && "$REAL_GIT" clean -qfd)

  OUT=$(cd "$CR" && env -u FORBIDDEN_WORDS node scripts/check-forbidden.mjs 2>&1); RC=$?
  t "禁止語: 未設定なら飛ばして ::notice::" '[ $RC = 0 ] && printf "%s" "$OUT" | grep -q "::notice::"' "$OUT"
  echo "この行に ZzSecretWordZz がある" >"$CR/note.txt"
  OUT=$(cd "$CR" && FORBIDDEN_WORDS=$'foo-not-here\nzzsecretwordzz' node scripts/check-forbidden.mjs 2>&1); RC=$?
  t "禁止語: 当たれば失敗し、場所だけ出して語は出さない" '[ $RC != 0 ] && printf "%s" "$OUT" | grep -q "file=note.txt,line=1" && ! printf "%s" "$OUT" | grep -qi zzsecretwordzz' "$OUT"
  UW="zzup""streamzz"   # このファイル自体に当たらないよう分けて書く
  rm -f "$CR/note.txt"; echo "$UW" >"$CR/plugins/superpowers/note.txt"
  OUT=$(cd "$CR" && FORBIDDEN_WORDS="$UW" node scripts/check-forbidden.mjs 2>&1); RC=$?
  t "禁止語: 上流の写し（plugins/superpowers/）は見ない" '[ $RC = 0 ]' "$OUT"
  rm -f "$CR/note.txt" "$CR/plugins/superpowers/note.txt"

  OUT=$(cd "$CR" && HOME="$TMP/home" node scripts/check-json.mjs 2>&1); RC=$?
  t "JSON の検査と注入 JSON の parse が成功" '[ $RC = 0 ]' "$OUT"
  echo '{ "a": ' >"$CR/broken.json"
  OUT=$(cd "$CR" && HOME="$TMP/home" node scripts/check-json.mjs 2>&1); RC=$?
  t "JSON の構文の誤りで失敗" '[ $RC != 0 ] && printf "%s" "$OUT" | grep -q "broken.json"' "$OUT"
  rm -f "$CR/broken.json"

  # 上流の固定を上げる（ls-remote の代わりに BUMP_HEADS、superpowers の中身の取得の代わりに BUMP_SUPERPOWERS_SRC。ネットワークに出ない）
  GA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; SB=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  UP="$CR/upstream-pins.json"; SPD="$CR/plugins/superpowers"
  OLDS=$(sed -n 's/.*"sha": *"\([0-9a-f]\{40\}\)".*/\1/p' "$UP")
  SPV=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$SPD/.claude-plugin/plugin.json")
  MK="$CR/.claude-plugin/marketplace.json"; PJ="$CR/plugins/mitsuishi-dev/.claude-plugin/plugin.json"; PN="$CR/plugins/mitsuishi-dev/pins.json"
  # 偽の上流の中身 <フォルダ> <version>: 今の写しに無いファイルと .git を持ち、今の写しのファイルは持たない
  mksp() { rm -rf "$1"; mkdir -p "$1/.claude-plugin" "$1/.git" "$1/skills/new-skill"; printf '{"name":"superpowers","version":"%s"}\n' "$2" >"$1/.claude-plugin/plugin.json"; echo MIT >"$1/LICENSE"; echo new >"$1/skills/new-skill/SKILL.md"; echo x >"$1/.git/HEAD"; }
  NEWSP="$TMP/sp-new"; mksp "$NEWSP" 99.0.0
  SAMESP="$TMP/sp-same"; mksp "$SAMESP" "$SPV"
  OLDSP="$TMP/sp-old"; mksp "$OLDSP" 0.0.1
  NOLIC="$TMP/sp-nolic"; mksp "$NOLIC" 99.0.0; rm -f "$NOLIC/LICENSE"
  spold() { [ -f "$SPD/LICENSE" ] && [ -f "$SPD/skills/test-driven-development/SKILL.md" ] && [ ! -e "$SPD/skills/new-skill" ] && grep -q "\"sha\": \"$OLDS\"" "$UP"; }
  breset() { (cd "$CR" && "$REAL_GIT" checkout -q -- . && "$REAL_GIT" clean -qfd); : >"$TMP/gh-out"; }
  # bump <gstack の sha> <superpowers の sha> [環境変数=値 ...]（中身の既定は NEWSP。後の環境変数が勝つ）
  bump() { local g="$1" s="$2"; shift 2; OUT=$(cd "$CR" && env BUMP_HEADS="{\"gstack\":\"$g\",\"superpowers\":\"$s\"}" BUMP_SUPERPOWERS_SRC="$NEWSP" GITHUB_OUTPUT="$TMP/gh-out" "$@" node scripts/bump-upstream.mjs 2>&1); RC=$?; }
  ghout() { cat "$TMP/gh-out" 2>/dev/null; }
  t "上流の写し: marketplace.json の superpowers は相対パス・LICENSE がある・固定の sha は upstream-pins.json" \
    'grep -q "\"source\": \"./plugins/superpowers\"" "$MK" && [ -f "$ROOT/plugins/superpowers/LICENSE" ] && [ -n "$OLDS" ] && [ -n "$SPV" ]'
  breset
  bump "$GA" "$SB"
  t "上流の固定を上げる: pins.json・upstream-pins.json の sha・版の patch・CHANGELOG を書き換える" \
    '[ $RC = 0 ] && grep -q "$GA" "$PN" && grep -q "\"sha\": \"$SB\"" "$UP" && grep -q "\"version\": \"$NV\"" "$PJ" && head -n 6 "$CR/CHANGELOG.md" | grep -q "^- $NV .*上流の固定を上げる" && ghout | grep -q "^changed<<"' "$OUT"
  t "superpowers の上流の版が大きければ plugins/superpowers/ を丸ごと置き換える（消えたファイルも消し、.git は写さない）" \
    '[ -f "$SPD/skills/new-skill/SKILL.md" ] && [ ! -e "$SPD/skills/test-driven-development" ] && [ ! -e "$SPD/.git" ] && grep -q "99.0.0" "$SPD/.claude-plugin/plugin.json" && [ -f "$SPD/LICENSE" ]' "$(ls -a "$SPD")"
  t "PR の本文に上流ごとの compare のリンク" \
    'ghout | grep -q "https://github.com/garrytan/gstack/compare/$PIN\.\.\.$GA" && ghout | grep -q "https://github.com/obra/superpowers/compare/$OLDS\.\.\.$SB" && ghout | grep -q "superpowers の version: $SPV → 99.0.0"' "$(ghout)"
  OUT=$(cd "$CR" && node scripts/check-version.mjs main 2>&1); RC=$?
  t "上流の固定を上げた後も版の検査が成功" '[ $RC = 0 ]' "$OUT"
  bump "$GA" "$SB"
  t "上流の固定を上げる: 変わっていなければ何もしない" '[ $RC = 0 ] && printf "%s" "$OUT" | grep -q "変わっていない" && grep -q "\"version\": \"$NV\"" "$PJ" && ghout | grep -A1 "^changed<<" | grep -qx false' "$OUT"
  breset
  bump "$PIN" "$SB" BUMP_SUPERPOWERS_SRC="$SAMESP"
  t "superpowers だけ変わり version が同じ: 中身も sha も変えず changed=false" \
    '[ $RC = 0 ] && spold && grep -q "\"version\": \"$V\"" "$PJ" && ghout | grep -A1 "^changed<<" | grep -qx false && printf "%s" "$OUT" | grep -q "version が同じ"' "$OUT"
  breset
  bump "$PIN" "$SB" BUMP_SUPERPOWERS_SRC="$OLDSP"
  t "superpowers の上流の版が今の写しより小さい: 中身も sha も変えず changed=false" \
    '[ $RC = 0 ] && spold && ghout | grep -A1 "^changed<<" | grep -qx false && printf "%s" "$OUT" | grep -q "より小さい"' "$OUT"
  breset
  bump "$PIN" "$SB" 'BUMP_VERSIONS={"old":null,"new":"5.1.0"}'
  t "superpowers だけ変わり version を確かめられない: 中身も sha も変えず changed=false" \
    '[ $RC = 0 ] && spold && ghout | grep -A1 "^changed<<" | grep -qx false && printf "%s" "$OUT" | grep -q "確かめられない"' "$OUT"
  breset
  bump "$PIN" "$SB" BUMP_SUPERPOWERS_SRC= BUMP_OFFLINE=1
  t "superpowers だけ変わり BUMP_OFFLINE=1（中身を取得しない）: 中身も sha も変えない" \
    '[ $RC = 0 ] && spold && ghout | grep -A1 "^changed<<" | grep -qx false' "$OUT"
  breset
  bump "$PIN" "$SB"
  t "superpowers だけ変わり version が上がった: superpowers だけ置き換える" \
    '[ $RC = 0 ] && grep -q "\"sha\": \"$SB\"" "$UP" && [ -f "$SPD/skills/new-skill/SKILL.md" ] && grep -q "$PIN" "$PN" && grep -q "\"version\": \"$NV\"" "$PJ" && ! ghout | grep -q "garrytan/gstack/compare"' "$OUT"
  breset
  bump "$PIN" "$SB" 'BUMP_VERSIONS={"old":"5.0.0","new":"5.1.0"}'
  t "BUMP_VERSIONS で version の読み取りを差し替えられる" '[ $RC = 0 ] && ghout | grep -q "superpowers の version: 5.0.0 → 5.1.0"' "$(ghout)"
  breset
  bump "$PIN" "$SB" BUMP_SUPERPOWERS_SRC="$NOLIC"
  t "上流の中身に LICENSE が無ければ止める（書き換えない）" '[ $RC != 0 ] && printf "%s" "$OUT" | grep -q "LICENSE が無い" && spold && grep -q "\"version\": \"$V\"" "$PJ"' "$OUT"
  breset
  bump "$GA" "$OLDS"
  t "gstack だけ変わった: pins.json だけ書き換え、superpowers は見ない" \
    '[ $RC = 0 ] && grep -q "$GA" "$PN" && spold && ghout | grep -q "garrytan/gstack/compare" && ! ghout | grep -q "obra/superpowers/compare"' "$OUT"
  breset
  bump "$GA" "$SB" BUMP_SUPERPOWERS_SRC="$SAMESP"
  t "gstack が変わり superpowers は version が同じ: gstack だけ上げ、本文に superpowers を見送った理由" \
    '[ $RC = 0 ] && grep -q "$GA" "$PN" && spold && ghout | grep -q "superpowers.*見送った"' "$(ghout)"
  breset
  sed -i.bak "s/\"version\": \"$V\"/\"version\": \"$V-rc.1\"/" "$PJ" "$MK"; rm -f "$PJ.bak" "$MK.bak"
  bump "$GA" "$OLDS"
  t "版が厳密な semver（x.y.z）でなければ止める" '[ $RC != 0 ] && printf "%s" "$OUT" | grep -q "x.y.z" && grep -q "$PIN" "$PN"' "$OUT"
  breset
  sed -i.bak "s/\"version\": \"$V\"/\"version\":\"$V\"/" "$MK"; rm -f "$MK.bak"
  bump "$GA" "$OLDS"
  t "置き換えが値を変えなければ止める（書き換えない）" '[ $RC != 0 ] && printf "%s" "$OUT" | grep -q "置き換えられない" && grep -q "$PIN" "$PN"' "$OUT"
  breset

  # CI の定義（action は sha で固定・gitleaks は本体を直接・BUMP_TOKEN が無ければ失敗）
  WF="$ROOT/.github/workflows"
  t "workflow の action はすべてコミットの sha で固定し、タグをコメントに残す" \
    '[ -z "$(grep -h "uses:" "$WF"/*.yml | grep -vE "uses: [A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40} # v[0-9]")" ]' "$(grep -h "uses:" "$WF"/*.yml)"
  t "gitleaks は action を使わず v8.30.1 の本体をチェックサムで確かめて実行（ライセンスキー不要）" \
    '! grep -q "gitleaks-action" "$WF/ci.yml" && ! grep -q "GITLEAKS_LICENSE" "$WF/ci.yml" && grep -q "gitleaks_8.30.1_linux_x64.tar.gz" "$WF/ci.yml" && grep -q "sha256sum -c" "$WF/ci.yml"'
  t "上流の固定を上げる PR は BUMP_TOKEN だけで作り、無ければ失敗する" \
    '! grep -q "github.token" "$WF/bump-upstream.yml" && grep -q "token: \${{ secrets.BUMP_TOKEN }}" "$WF/bump-upstream.yml" && grep -q "exit 1" "$WF/bump-upstream.yml"'
  t "管理設定の env で CLAUDE_CODE_SUBAGENT_MODEL=opus（FORCE は使わない）" \
    'node -e "const j=require(process.argv[1]);process.exit(j.env&&j.env.CLAUDE_CODE_SUBAGENT_MODEL===\"opus\"&&!(\"CLAUDE_CODE_SUBAGENT_MODEL_FORCE\" in j.env)?0:1)" "$ROOT/admin/managed-settings.json"'

  # hooks.json の matcher と timeout
  t "hooks.json: SessionStart（startup|clear|compact・30 秒）・編集（10 秒）・Agent|Task（10 秒）・Bash（10 秒）・Skill と UserPromptSubmit（10 秒）" \
    'node -e "
      const h=require(process.argv[1]).hooks;
      const one=(ev,m,cmd,to)=>{const e=(h[ev]||[]).filter(x=>x.matcher===m);return e.length===1&&e[0].hooks.length===1&&e[0].hooks[0].command.includes(cmd)&&e[0].hooks[0].timeout===to&&e[0].hooks[0].shell===\"bash\";};
      process.exit(one(\"SessionStart\",\"startup|clear|compact\",\"hooks/session-start\",30)&&one(\"PreToolUse\",\"Edit|Write|MultiEdit|NotebookEdit\",\"hooks/guard-planner-edit\",10)&&one(\"PreToolUse\",\"Agent|Task\",\"hooks/guard-subagent\",10)&&one(\"PreToolUse\",\"Bash\",\"hooks/guard-bash\",10)&&one(\"PreToolUse\",\"Skill\",\"hooks/skill-reminder\",10)&&one(\"UserPromptSubmit\",undefined,\"hooks/skill-reminder\",10)&&Object.keys(h).length===3&&h.PreToolUse.length===4&&h.UserPromptSubmit.length===1?0:1)" "$CLAUDE_PLUGIN_ROOT/hooks/hooks.json"'
else
  skip "CI のスクリプト" "node が無い"
fi

echo "── エージェント定義 ──"
AGD="$CLAUDE_PLUGIN_ROOT/agents"
# fm <ファイル> : frontmatter（最初の --- と次の --- の間）
fm() { awk 'NR == 1 { if ($0 !~ /^---[[:space:]]*$/) exit; next } /^---[[:space:]]*$/ { exit } { print }' "$1" | tr -d '\r'; }
# fmlist <ファイル> <キー> : 1 行（a, b）と YAML の箇条書き（- a）の両方を 1 行 1 つに
fmlist() { fm "$1" | awk -v k="$2" '
  $0 ~ "^" k ":" { inl = 1; v = $0; sub("^" k ":[[:space:]]*", "", v); n = split(v, a, /[[:space:]]*,[[:space:]]*/); for (j = 1; j <= n; j++) if (a[j] != "") print a[j]; next }
  inl && /^[[:space:]]*-[[:space:]]/ { v = $0; sub(/^[[:space:]]*-[[:space:]]*/, "", v); print v; next }
  { inl = 0 }'; }
for a in executor ui-executor; do
  t "$a: disallowedTools に Agent（再委託しない）" 'fmlist "$AGD/$a.md" disallowedTools | grep -qx Agent' "$(fm "$AGD/$a.md")"
  t "$a: model は opus" 'fm "$AGD/$a.md" | grep -qx "model: opus"'
done
for a in advisor outside-voice; do
  t "$a: tools を持ち（省くと全部使える）、Edit・Write・Agent が無い" \
    '[ -n "$(fmlist "$AGD/$a.md" tools)" ] && ! fmlist "$AGD/$a.md" tools | grep -qxE "Edit|Write|Agent|Task|MultiEdit|NotebookEdit"' "$(fm "$AGD/$a.md")"
done
t "advisor: model は fable（最上位）" 'fm "$AGD/advisor.md" | grep -qx "model: fable"'
t "outside-voice: model は opus" 'fm "$AGD/outside-voice.md" | grep -qx "model: opus"'
t "ui-executor: skills に frontend-design" 'fmlist "$AGD/ui-executor.md" skills | grep -qE "^(frontend-design:)?frontend-design$"' "$(fm "$AGD/ui-executor.md")"

# 打ち切りのテストの残り（念のため）
for p in $(ps -ef 2>/dev/null | grep "sleep 6171" | grep -v grep | awk '{print $2}'); do kill -9 "$p" 2>/dev/null; done

printf '\n合計 %d 件: 成功 %d / 失敗 %d / 飛ばした %d\n' $((PASS + FAIL)) "$PASS" "$FAIL" "$SKIP"
[ "$FAIL" -eq 0 ]
