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

# 扫描给定文件。命中行 -> stdout；0 干净 / 8 命中 / 2 用法错
fa_secret_scan_paths() {
  local rules ignore p tmp hits
  [ $# -ge 1 ] || return 2
  rules=$(fa_secret_rules_file) || return 1
  ignore=${FA_SECRETSCAN_IGNORE:-}
  tmp=$(mktemp) || return 1
  : > "$tmp"

  for p in "$@"; do
    [ -f "$p" ] || continue
    # 自排除：规则文件逐行写着密钥模式，扫它必然命中，会把每次推送都锁死。
    case "$p" in
      *sdd-fullauto-lib/secretscan.rules) continue ;;
    esac
    if [ -n "$ignore" ] && [ -f "$ignore" ]; then
      grep -qxF "$p" "$ignore" 2>/dev/null && continue
    fi
    _fa_secret_scan_file "$p" "$rules" >> "$tmp"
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

# 扫描工作区里全部已跟踪文件。0 / 8 / 1
fa_secret_scan_tracked() {
  local root list p out="" rc=0
  root=$(fa_repo_root) || return 1
  list=$(git -C "$root" ls-files 2>/dev/null) || return 1
  [ -n "$list" ] || return 0
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    out="$out$( cd "$root" && fa_secret_scan_paths "$p" 2>/dev/null )"$'\n'
  done <<EOF
$list
EOF
  case "$out" in
    *[![:space:]]*) printf '%s' "$out"; return 8 ;;
    *) return 0 ;;
  esac
}
