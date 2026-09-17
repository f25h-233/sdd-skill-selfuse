#!/usr/bin/env bash
# Secret scanning for SDD --fullauto.
#
# SCOPE, stated plainly: fa_secret_scan_tracked scans the TRACKED FILES IN THE
# WORKING TREE, not git history. A session that commits a credential and then
# deletes the file is invisible to it. Closing that gap needs a full-history
# walk (git rev-list --all + per-blob scan), whose cost is not justified for
# M1 — it is deferred to M2. preflight compensates by requiring a clean tree.
#
# git's own --no-verify flag bypasses this hook entirely. It is a tripwire that
# leaves evidence, not a hard boundary. Say so; do not oversell it.
#
# SELF-EXCLUSION is by BASENAME, not by directory: secretscan.sh, secretscan.rules
# and test-secretscan.sh are never scanned. Without it, `name:*secret*` matches the
# scanner's own filename and blocks every push of the repository that ships it — and
# a gate that blocks legitimate work gets routed around with --no-verify, which is
# worse than no gate at all. Accepted false negative: a user file with one of those
# exact names goes unscanned. Excluding the whole sdd-fullauto-lib/ directory instead
# would be worse still — it would hide real secrets in common.sh or backup.sh.
#
# FAIL CLOSED: if the rules file is missing or empty, fa_secret_scan_paths returns 1
# (general failure), never 0. A security check that reports "clean" when it could not
# load its own rules is the failure mode this project exists to prevent.
# shellcheck shell=bash

# 规则文件与本库同目录。用 BASH_SOURCE 而不是 $0，这样从 hook 里被 source
# 时仍能正确定位。
fa_secret_rules_file() {
  local d
  d=$( cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P ) || return 1
  printf '%s/secretscan.rules\n' "$d"
}

# 单文件命中行 -> stdout，格式 "<path>:<line>:<kind>:<rule>"
_fa_secret_scan_file() {
  local f=$1 rules=$2 line kind pat m
  [ -f "$f" ] || return 0
  [ -f "$rules" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    kind=${line%%:*}
    pat=${line#*:}
    case "$kind" in
      name)
        # $pat 故意不加引号 —— 它就是当 glob 用的。
        case "$f" in
          $pat) printf '%s:0:name:%s\n' "$f" "$pat" ;;
        esac
        ;;
      content)
        grep -EnI -- "$pat" "$f" 2>/dev/null | while IFS= read -r m; do
          printf '%s:%s:content:%s\n' "$f" "${m%%:*}" "$pat"
        done
        ;;
    esac
  done < "$rules"
  return 0
}

# 自排除：扫描器自己的产物，文件名/内容天然命中规则（`name:*secret*` 会匹配
# secretscan.sh 自己），不排除就会把本仓库的每次推送都拦死 —— 而拦死正常工作的
# 闸门只会被 --no-verify 绕过，比没有闸门更坏（假信心）。
#
# 按 basename 排除，**不按目录**：整目录豁免会给 sdd-fullauto-lib/common.sh、
# backup.sh 里的真密钥造一个藏身处，那比误报严重得多。
#
# 已知假阴性（明确接受）：用户仓库里恰好叫这三个名字的文件不会被扫。
_fa_secret_self_excluded() {
  case "$(basename -- "$1")" in
    secretscan.sh|secretscan.rules|test-secretscan.sh) return 0 ;;
  esac
  return 1
}

# 扫描给定文件。命中行 -> stdout；0 干净 / 8 命中 / 2 用法错 / 1 规则读不到
fa_secret_scan_paths() {
  local rules ignore p tmp hits
  [ $# -ge 1 ] || return 2
  rules=$(fa_secret_rules_file) || return 1
  # 失败关闭：规则读不到或为空 => 这次扫描什么也判定不了 => 报 1，绝不报"干净"。
  if [ ! -s "$rules" ]; then
    fa_warn "secret scan rules missing or empty: $rules"
    return 1
  fi
  ignore=${FA_SECRETSCAN_IGNORE:-}
  tmp=$(mktemp) || return 1
  : > "$tmp"

  for p in "$@"; do
    [ -f "$p" ] || continue
    _fa_secret_self_excluded "$p" && continue
    if [ -n "$ignore" ] && [ -f "$ignore" ]; then
      grep -qxF "$p" "$ignore" 2>/dev/null && continue
    fi
    _fa_secret_scan_file "$p" "$rules" >> "$tmp" || { rm -f "$tmp"; return 1; }
  done

  hits=$(wc -l < "$tmp" 2>/dev/null | tr -d '[:space:]')
  [ -n "$hits" ] || hits=0
  if [ "$hits" -gt 0 ]; then
    cat "$tmp"
    rm -f "$tmp"
    return 8
  fi
  rm -f "$tmp"
  return 0
}

# 扫描工作区里全部已跟踪文件。0 / 8 / 1（1 = 有文件没能扫完，失败关闭）
fa_secret_scan_tracked() {
  local root list p hit rc out=""
  root=$(fa_repo_root) || return 1
  list=$(git -C "$root" ls-files 2>/dev/null) || return 1
  [ -n "$list" ] || return 0
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    hit=$( cd "$root" && fa_secret_scan_paths "$p" 2>/dev/null ); rc=$?
    case "$rc" in
      0) ;;
      # 只有真正有命中的文件才往 stdout 写东西 —— 每文件补一个换行会让输出变成
      # 一片空行（pre-push hook 会把它原样糊到用户脸上）。
      8) out="$out$hit"$'\n' ;;
      # 既非"干净"也非"有命中" = 这次扫描没跑完（例如规则文件读不到）。
      # 把它当干净往上汇报，就是把一次失败的安检说成通过。
      *) return 1 ;;
    esac
  done <<EOF
$list
EOF
  case "$out" in
    *[![:space:]]*) printf '%s' "$out"; return 8 ;;
    *) return 0 ;;
  esac
}
