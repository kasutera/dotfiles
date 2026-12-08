#!/usr/bin/env bash
# Claude Code の PostToolUse (Bash) / Stop / SessionStart フック。
# セッションで作った PR を覚え、見張り (~/.local/bin/pr-wait) を張り忘れたまま
# 終わろうとしたら止める。再起動や compact の後は、開いた PR が残っていることを伝える。
#
# - PostToolUse: 成功した `gh pr create` の出力から PR の URL を拾い、
#   ~/.local/state/pr-watch/<session_id> に追記する。stdout に URL が無ければ
#   (`url=$(gh pr create ...)` など) cwd のブランチの PR を 1 回引く。subagent の
#   呼び出しも session_id はメインと同じなので、同じ一覧に入る。
# - Stop: 一覧のうち開いていて pr-wait が動いていない PR があれば、終了を 1 度だけ止める
#   (stop_hook_active のときは止めない)。merged / closed は一覧から外す。
#   draft の PR は止める理由にしない (一覧には残し、Ready になったら止める)。
#   ついでに古い一覧・記録と、生きていない pid ファイルを消す。
# - SessionStart (resume / compact): 開いていると確かめた、見張りの無い PR を 1 行で伝える。
#
# 失敗しても Claude を止めない。gh は hook 全体で 8 秒までしか待たず、
# 確かめられなかった PR は止める理由にも、開いている知らせにもしない。
set -uo pipefail

type jq >/dev/null 2>&1 || exit 0

input="$(cat)"
event="$(jq -r '.hook_event_name // empty' <<<"${input}" 2>/dev/null)" || exit 0
session_id="$(jq -r '.session_id // empty' <<<"${input}" 2>/dev/null)" || exit 0
[[ "${session_id}" =~ ^[A-Za-z0-9_-]+$ ]] || exit 0

state_dir="${XDG_STATE_HOME:-${HOME}/.local/state}/pr-watch"
list="${state_dir}/${session_id}"
run_dir="${XDG_RUNTIME_DIR:-${HOME}/.local/state}/pr-wait"
url_re='^https://[^/[:space:]]+/[^/[:space:]]+/[^/[:space:]]+/pull/[0-9]+$'
budget_end=$((SECONDS + 8))

# URL を pr-wait の pid ファイルと同じ ID (host_owner_repo_番号、小文字) にする。
pr_id() {
    [[ "$1" =~ ^https://([^/]+)/([^/]+)/([^/]+)/pull/([0-9]+)$ ]] || return 1
    local id="${BASH_REMATCH[1]}_${BASH_REMATCH[2]}_${BASH_REMATCH[3]}_${BASH_REMATCH[4]}"
    echo "${id,,}"
}

# 一覧の読み書きを直列にする。flock が無ければそのまま進める。
with_lock() {
    if [[ ! -d "${state_dir}" ]]; then
        (umask 077 && mkdir -p "${state_dir}") || return 1
    fi
    if type flock >/dev/null 2>&1; then
        (
            flock -w 3 9 || exit 1
            "$@"
        ) 9>"${list}.lock"
    else
        "$@"
    fi
}

# pr-wait がこの PR を見張っているか。pid ファイルと、Stop の入力にある
# background_tasks のコマンドに含まれる PR の URL を、ID の完全一致で見る。
watched() {
    local id f pid
    id="$(pr_id "$1")" || return 1
    for f in "${run_dir}/${id}".*; do
        [[ -e "${f}" ]] || continue
        pid="${f##*.}"
        kill -0 "${pid}" 2>/dev/null || continue
        # pid の再利用で別のプロセスを見張りと取り違えないよう、/proc があれば名前も見る。
        [[ ! -d /proc ]] || grep -qa pr-wait "/proc/${pid}/cmdline" 2>/dev/null || continue
        return 0
    done
    local ids
    ids="$(jq -r "${bg_ids_jq}" <<<"${input}" 2>/dev/null)" || return 1
    grep -qxF "${id}" <<<"${ids}"
}

# 実行中の background task のうち pr-wait を実行しているコマンドについて、
# pr-wait の引数にある PR の URL を ID (host_owner_repo_番号、小文字) にして 1 行ずつ出す。
bg_ids_jq='
    def q: "[^/\\s\"'"'"'`]+";
    .background_tasks[]? | select(.status == "running") | (.command // "")
    | scan("(?:^|[;&|(`\\n])\\s*(?:\\S+=\\S*\\s+)*(?:\\S*/)?pr-wait(\\s[^;&|\\n]*)")[0]
    | scan("https://(\(q))/(\(q))/(\(q))/pull/([0-9]+)(?![0-9A-Za-z_.-])")
    | map(ascii_downcase) | join("_")
'

# 残りの予算内で gh を呼ぶ。予算が尽きていれば呼ばずに失敗する。
gh_budget() {
    local left=$((budget_end - SECONDS))
    [[ "${left}" -ge 1 ]] || return 1
    [[ "${left}" -le 5 ]] || left=5
    timeout "${left}" gh "$@" 2>/dev/null
}

# PR の state (OPEN, MERGED, CLOSED) を返す。draft の開いた PR は DRAFT。読めなければ空。
pr_state() {
    gh_budget pr view "$1" --json state,isDraft \
        --jq 'if .state == "OPEN" and .isDraft then "DRAFT" else .state end'
}

# shellcheck disable=SC2329 # with_lock から呼ぶ
append_urls() {
    local url
    for url in "$@"; do
        grep -qxF "${url}" "${list}" 2>/dev/null || echo "${url}" >>"${list}"
    done
}

# shellcheck disable=SC2329 # with_lock から呼ぶ
remove_urls() {
    [[ -f "${list}" ]] || return 0
    local tmp
    tmp="$(mktemp "${list}.XXXXXX")" || return 0
    grep -vxF -f <(printf '%s\n' "$@") "${list}" >"${tmp}"
    if [[ -s "${tmp}" ]]; then
        mv -f "${tmp}" "${list}"
    else
        rm -f "${tmp}" "${list}"
    fi
}

# 14 日以上更新の無い報告済み記録と、生きていない pid ファイルを消す。
# 一覧は中身が空になったときだけ消す (remove_urls)。
cleanup_old() {
    local f pid
    find "${state_dir}/reported" -maxdepth 1 -type f -mtime +14 -delete 2>/dev/null
    for f in "${run_dir}"/*.*; do
        [[ -e "${f}" ]] || continue
        pid="${f##*.}"
        [[ "${pid}" =~ ^[0-9]+$ ]] || continue
        kill -0 "${pid}" 2>/dev/null || rm -f "${f}"
    done
}

type timeout >/dev/null 2>&1 || exit 0

case "${event}" in
PostToolUse)
    command="$(jq -r '.tool_input.command // empty' <<<"${input}")"
    grep -Eq '(^|[^[:alnum:]_-])gh[[:space:]]+pr[[:space:]]+create([[:space:]]|$)' <<<"${command}" || exit 0
    # gh pr create は作った PR の URL だけを 1 行で stdout に出す。
    mapfile -t urls < <(jq -r '
        .tool_response | if type == "object" then (.stdout // "") else tostring end
    ' <<<"${input}" | tr -d '\r' | sed 's/[[:space:]]*$//' | grep -E "${url_re}" | sort -u)
    # stdout に URL が無い (`url=$(gh pr create ...)` など) ときは、コマンドの区切りの直後で
    # gh pr create を実行していて、別の repo (-R / --repo) を指していないときだけ cwd で引く。
    if [[ ${#urls[@]} -eq 0 ]]; then
        # shellcheck disable=SC2016 # ` は文字クラスの中の文字
        grep -Eq '(^|[;&|(`])[[:space:]]*gh[[:space:]]+pr[[:space:]]+create([[:space:]]|$|[)`])' <<<"${command}" || exit 0
        ! grep -Eq '(^|[[:space:]])(-R|--repo)([[:space:]=]|$)|[[:space:]]-R[^[:space:]]' <<<"${command}" || exit 0
        cwd="$(jq -r '.cwd // empty' <<<"${input}")"
        [[ -d "${cwd}" ]] || exit 0
        url="$(cd "${cwd}" && gh_budget pr view --json url --jq .url)" || exit 0
        [[ "${url}" =~ ${url_re} ]] || exit 0
        urls=("${url}")
    fi
    with_lock append_urls "${urls[@]}"
    ;;
Stop)
    [[ "$(jq -r '.stop_hook_active // false' <<<"${input}")" != true ]] || exit 0
    cleanup_old
    [[ -s "${list}" ]] || exit 0
    type gh >/dev/null 2>&1 || exit 0
    done_urls=()
    unwatched=()
    while IFS= read -r url; do
        [[ "${url}" =~ ${url_re} ]] || continue
        watched "${url}" && continue
        case "$(pr_state "${url}")" in
        MERGED | CLOSED) done_urls+=("${url}") ;;
        OPEN) unwatched+=("${url}") ;;
        esac
    done < <(cat "${list}" 2>/dev/null)
    [[ ${#done_urls[@]} -eq 0 ]] || with_lock remove_urls "${done_urls[@]}"
    [[ ${#unwatched[@]} -gt 0 ]] || exit 0
    jq -nc --arg urls "${unwatched[*]}" '{
        decision: "block",
        reason: "開いた PR に見張りがありません: \($urls)。PR ごとに `pr-wait <URL>` を Bash の run_in_background で張ってから終えてください。見張りの要らない PR は `gh pr ready --undo <URL>` で draft に戻せば、以後は止めません。"
    }'
    ;;
SessionStart)
    case "$(jq -r '.source // empty' <<<"${input}")" in
    resume | compact) ;;
    *) exit 0 ;;
    esac
    [[ -s "${list}" ]] || exit 0
    type gh >/dev/null 2>&1 || exit 0
    open=()
    while IFS= read -r url; do
        [[ "${url}" =~ ${url_re} ]] || continue
        watched "${url}" && continue
        [[ "$(pr_state "${url}")" == OPEN ]] && open+=("${url}")
    done < <(cat "${list}" 2>/dev/null)
    [[ ${#open[@]} -gt 0 ]] || exit 0
    jq -nc --arg urls "${open[*]}" '{
        hookSpecificOutput: {
            hookEventName: "SessionStart",
            additionalContext: "このセッションで作った PR が開いたまま残っていて、pr-wait の見張りが動いていない: \($urls)。PR ごとに pr-wait <URL> を Bash の run_in_background で張り直す。"
        }
    }'
    ;;
esac

exit 0
