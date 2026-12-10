#!/usr/bin/env bash
# Claude Code の PreToolUse (Bash) / PostToolUseFailure (Bash) フック。
# SessionStart の hook が書く環境ファイル (~/.claude/session-env/<session_id>/*.sh) に
# NUL が混じると、Claude Code はそれを Bash の起動引数に入れようとして
# 「must be a string without null bytes」で失敗し、そのセッションの Bash が全く動かなくなる。
# 追記の競合で、追記 1 回分がゼロ埋めになることがある。
#
# - NUL を含むファイルがあれば、NUL を除き、同じ `export` 行の重複を最後の 1 行に
#   まとめ (後勝ちの意味は変わらない)、一時ファイル経由で置き換える。
#   NUL が無ければ何もしない。
# - PreToolUse: Claude Code は環境ファイルを最初の Bash の直前 (PreToolUse の後) に
#   読んでプロセス内に覚え、その後にファイルが変わっても Bash ごとには読み直さない。
#   ここで直せば、その Bash から動く。直したときは systemMessage で知らせる。
# - PostToolUseFailure: 失敗した Bash のたびにファイルを確かめて直す。エラーが NUL に
#   よるもの (PreToolUse より前に読まれていた場合など) なら、覚えた内容は直しても
#   変わらず、同じプロセスでは再試行しても失敗するので、Claude Code を終了して
#   `claude --resume` で再開するよう additionalContext で伝える。
#
# 失敗しても Claude を止めない (常に exit 0)。
set -uo pipefail

type jq >/dev/null 2>&1 || exit 0

input="$(cat)"
# Bash のたびに動くので、NUL が無いとき (ふだん) は jq を起動せずに終える。
# ここで拾った session_id は、直す前に jq で確かめ直す。
[[ "${input}" =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([A-Za-z0-9_-]+)\" ]] || exit 0
session_id="${BASH_REMATCH[1]}"

env_dir="${CLAUDE_CONFIG_DIR:-${HOME}/.claude}/session-env/${session_id}"
[[ -d "${env_dir}" ]] || exit 0

has_nul() {
    # grep -P は macOS に無いので、NUL を除いた中身と比べる (どちらも読むだけ)。
    # shellcheck disable=SC2094
    ! tr -d '\000' <"$1" | cmp -s - "$1"
}

repair() {
    local f="$1" tmp
    tmp="$(mktemp "${env_dir}/.repair.XXXXXX")" || return 1
    # 同じ export 行は最後の出現だけを残す。ほかの行と順番はそのまま。
    if tr -d '\000' <"$f" | awk '
        { line[NR] = $0 }
        END {
            for (i = NR; i >= 1; i--)
                if (line[i] ~ /^export / && seen[line[i]]++) drop[i] = 1
            for (i = 1; i <= NR; i++)
                if (!(i in drop)) print line[i]
        }' >"${tmp}" && mv -f "${tmp}" "$f"; then
        return 0
    fi
    rm -f "${tmp}"
    return 1
}

shopt -s nullglob
broken=()
for f in "${env_dir}"/*.sh; do
    [[ -f "$f" && -r "$f" && ! -L "$f" ]] || continue
    has_nul "$f" && broken+=("$f")
done

event=""
if ((${#broken[@]} > 0)) || [[ "${input}" == *PostToolUseFailure* ]]; then
    read -r event checked_id < <(jq -r '[.hook_event_name // "", .session_id // ""] | @tsv' <<<"${input}" 2>/dev/null) || exit 0
    [[ "${checked_id}" == "${session_id}" ]] || exit 0
fi

fixed=()
for f in "${broken[@]}"; do
    repair "$f" && fixed+=("${f##*/}")
done

msg="session-env-repair: 環境ファイルから NUL を除きました (${fixed[*]})"
case "${event}" in
PreToolUse)
    ((${#fixed[@]} > 0)) || exit 0
    jq -nc --arg m "${msg}" '{systemMessage: $m}'
    ;;
PostToolUseFailure)
    # NUL によるエラーでなければ、直しても知らせない (このプロセスの Bash には関係しない)。
    jq -e '.error // "" | test("without null bytes")' <<<"${input}" >/dev/null 2>&1 || exit 0
    ((${#fixed[@]} > 0)) || msg="session-env-repair: Bash が環境ファイルの NUL で失敗しました"
    jq -nc --arg m "${msg}" --arg sid "${session_id}" '{
        systemMessage: $m,
        hookSpecificOutput: {
            hookEventName: "PostToolUseFailure",
            additionalContext: ("この Bash の失敗は、セッションの環境ファイル (~/.claude/session-env/" + $sid + "/) に NUL が混じっていたためです。ファイルの NUL は hook が除きましたが、Claude Code は読み込んだ内容をプロセス内に覚えているので、このセッションでは Bash を再試行しても同じエラーになります。Bash の再試行はせず、Claude Code を一度終了して `claude --resume " + $sid + "` で再開するようユーザーに伝えてください。")
        }
    }'
    ;;
esac

exit 0
