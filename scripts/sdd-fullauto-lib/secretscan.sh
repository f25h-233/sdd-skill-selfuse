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
# RULES ARE VALIDATED BEFORE USE (_fa_secret_load_rules). A rules file that is
# missing, holds no usable rule, carries an unknown kind:, an uncompilable ERE,
# an interval brace that never closes, or a name glob that could never match a
# basename, fails CLOSED with rc=1 and a diagnostic naming the line. A rule that
# silently stops matching (typo, indented line, CRLF endings, unbalanced bracket,
# `{20,` — which grep accepts as a literal) is exactly what this check exists to
# stop: the scan would keep reporting "clean" while enforcing nothing.
#
# NAME RULES ARE GLOBS MATCHED AGAINST THE BASENAME, not the whole path. In
# `case`, * also matches /, so a path glob cannot tell "the keyword is in the
# filename" from "the keyword is in a parent directory": whole-path matching
# fired on docs/secrets.md and cookies/README.md, and an unanchored glob such as
# id_rsa* could never match a file below the repository root at all. The rule set
# anchors credential words to a basename plus a credential-ish extension.
#
# NON-REGULAR TRACKED PATHS (submodules/gitlinks, or paths absent from the
# working tree) are NOT scanned and NOT silently passed: each one is named on
# stderr. A gitlink is a commit pointer, never file content, and a submodule's
# files belong to another repository — they are scanned when that repository is
# pushed. Silently treating them as clean is the failure mode being avoided.
#
# PERFORMANCE: content patterns are compiled once per scan into one temp file,
# so each file costs exactly one `grep -EnIf`; name rules are checked in pure
# bash, with no fork per rule. The per-rule attribution pass runs only for files
# that actually hit. One grep per rule per file is what made a 60-file push take
# minutes, and a hook that slow gets bypassed with --no-verify — a security
# failure, not an inconvenience.
#
# SELF-EXCLUSION covers the scanner's own three paths, by path suffix:
#   */sdd-fullauto-lib/secretscan.sh, */sdd-fullauto-lib/secretscan.rules,
#   */tests/test-secretscan.sh
# Without it the scanner's own filename (matched by `*secret*`) and the rules
# file (which literally contains the key patterns) block every push of the
# repository that ships the scanner. Residual false negative, accepted because it
# takes a deliberately odd path: a file at one of those three exact paths in
# another repository is not scanned. Do NOT widen this to a directory — that
# would hide real secrets in common.sh or backup.sh, which live right beside it.
#
# FAIL CLOSED: when the rules cannot be loaded or validated, or a per-file grep
# fails, fa_secret_scan_paths returns 1 (general failure), never 0. A security
# check that reports "clean" because it could not run is the failure mode this
# project exists to prevent.
# shellcheck shell=bash

# 规则文件与本库同目录。用 BASH_SOURCE 而不是 $0，这样从 hook 里被 source
# 时仍能正确定位。
fa_secret_rules_file() {
  local d
  d=$( cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P ) || return 1
  printf '%s/secretscan.rules\n' "$d"
}

# 诊断输出。common.sh 正常会被一起 source，但"规则坏了"的提示正是失败关闭的唯一
# 出路 —— 它不能因为某个调用点少 source 一个文件就变成 command not found 噪声。
_fa_secret_warn() {
  if command -v fa_warn >/dev/null 2>&1; then
    fa_warn "$@"
  else
    printf '[sdd-fullauto] WARN: %s\n' "$*" >&2
  fi
}

# 自排除：只认扫描器自己的三个路径（后缀匹配）。**不按裸文件名** —— 裸名排除等于
# "任何仓库里叫这个名字的文件永不扫描"，而那三个名字就印在随包发布的规则文件里。
_fa_secret_self_excluded() {
  case "$1" in
    *sdd-fullauto-lib/secretscan.sh|*sdd-fullauto-lib/secretscan.rules|*tests/test-secretscan.sh) return 0 ;;
  esac
  return 1
}

# 该路径是否跳过（自排除，或 FA_SECRETSCAN_IGNORE 清单命中）。0 = 跳过。
_fa_secret_skip() {
  local p=$1 ignore=${FA_SECRETSCAN_IGNORE:-}
  _fa_secret_self_excluded "$p" && return 0
  if [ -n "$ignore" ] && [ -f "$ignore" ]; then
    grep -qxF "$p" "$ignore" 2>/dev/null && return 0
  fi
  return 1
}

# `content:` 里的 `{` 必须是闭合的区间量词（{m} / {m,} / {m,n}）。
#
# 为什么单独查这个：GNU grep 对"看着像区间量词、却少了右括号"的 `{` 不报错，按
# 字面量处理 —— `sk-[A-Za-z0-9]{20,` 退出码是 1（无匹配）而不是 2（编译失败），
# 所以上面那次整体编译检查看不见它。结果是这条规则永远匹配不上，扫描却一路报
# "干净"：正是 C2 要根除的那种静默失效，也是这份文件里唯一一种"编译通过但规则
# 必然失效"的写法。
#
# 只对**紧跟数字或逗号**的 `{` 要求闭合，其余 `{` 是合法字面量，放过。扫描时跳过
# \x 转义与 [...] 括号表达式，免得把 `\{` 和 `[{]` 这类正确写法误判成坏规则 ——
# 校验过宽会把用户写对的规则判死，那同样是把闸门变成绕行理由。
_fa_secret_bad_brace() {
  local p=$1 n=${#1} i=0 c nxt rest
  while [ "$i" -lt "$n" ]; do
    c=${p:i:1}
    case "$c" in
      '\')
        i=$((i + 2))
        continue
        ;;
      '[')
        # 括号表达式：跳过可选的前导 ^ 与紧跟其后的字面量 ]
        i=$((i + 1))
        [ "${p:i:1}" = '^' ] && i=$((i + 1))
        [ "${p:i:1}" = ']' ] && i=$((i + 1))
        while [ "$i" -lt "$n" ] && [ "${p:i:1}" != ']' ]; do
          i=$((i + 1))
        done
        i=$((i + 1))
        continue
        ;;
      '{')
        nxt=${p:i+1:1}
        case "$nxt" in
          [0-9]|',')
            rest=${p:i}
            case "$rest" in
              *'}'*) ;;              # 闭合了；区间合法与否交给整体编译检查
              *) return 0 ;;
            esac
            ;;
        esac
        ;;
    esac
    i=$((i + 1))
  done
  return 1
}

# 解析 + 校验规则文件。content 模式写进 $2；stdout 打印 name glob（每行一个，
# 交给 _fa_secret_scan_file 的 case 循环）。任何一处校验不过 -> stderr 诊断
# （带行号）+ rc 1，绝不"跳过这条继续"。
_fa_secret_load_rules() {
  local rules=$1 patfile=$2 cr=$'\r' line kind pat n=0 usable=0 rc=0
  [ -f "$rules" ] || { _fa_secret_warn "secret scan rules missing: $rules"; return 1; }
  : > "$patfile" || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    # CRLF 检出：尾随 \r 会让每条 content 规则悄悄匹配不上，等于没有规则
    line=${line%$cr}
    case "$line" in ''|'#'*|[[:space:]]*'#'*) continue ;; esac
    case "$line" in *[![:space:]]*) ;; *) continue ;; esac
    kind=${line%%:*}
    pat=${line#*:}
    case "$kind" in
      name)
        case "$pat" in
          '')   _fa_secret_warn "rules line $n: empty name pattern: $line"; return 1 ;;
          */*)  _fa_secret_warn "rules line $n: name pattern matches a basename, so it cannot contain '/': $line"; return 1 ;;
        esac
        printf '%s\n' "$pat"
        ;;
      content)
        [ -n "$pat" ] || { _fa_secret_warn "rules line $n: empty content pattern: $line"; return 1; }
        if _fa_secret_bad_brace "$pat"; then
          _fa_secret_warn "rules line $n: interval brace is never closed, so grep reads '{' as a literal and the rule can never match as written: $line"
          return 1
        fi
        printf '%s\n' "$pat" >> "$patfile" || return 1
        ;;
      *)
        _fa_secret_warn "rules line $n: unknown rule kind '$kind' (want name: or content:): $line"
        return 1 ;;
    esac
    usable=$((usable + 1))
  done < "$rules"

  # 一条可用规则都没有 = 这份规则什么也判定不了 => 失败关闭，绝不报"干净"
  if [ "$usable" -eq 0 ]; then
    _fa_secret_warn "secret scan rules hold no usable rule (blank or comment only): $rules"
    return 1
  fi

  # content 模式整体编译检查：一次 grep 就能暴露坏 ERE；坏了再逐行定位报行号
  if [ -s "$patfile" ]; then
    grep -EnIf "$patfile" /dev/null >/dev/null 2>&1; rc=$?
    if [ "$rc" -ne 1 ]; then
      local bn=0 bline bpat
      while IFS= read -r bline || [ -n "$bline" ]; do
        bn=$((bn + 1))
        bline=${bline%$cr}
        case "$bline" in content:*) bpat=${bline#content:} ;; *) continue ;; esac
        grep -E -- "$bpat" /dev/null >/dev/null 2>&1; rc=$?
        if [ "$rc" -eq 2 ]; then
          _fa_secret_warn "rules line $bn: uncompilable ERE: $bline"
          return 1
        fi
      done < "$rules"
      _fa_secret_warn "secret scan rules failed to compile: $rules"
      return 1
    fi
  fi
  return 0
}

# 单文件。命中行 -> stdout；0 干净 / 8 有命中 / 1 扫描没跑完
_fa_secret_scan_file() {
  local f=$1 patfile=$2 globs=$3 bname rest g pat m grc found=0
  [ -f "$f" ] || return 0
  bname=${f##*/}

  # name 规则：纯 bash 循环，一条规则零 fork。$g 故意不加引号 —— 它就是 glob。
  rest=$globs
  while [ -n "$rest" ]; do
    case "$rest" in
      *$'\n'*) g=${rest%%$'\n'*}; rest=${rest#*$'\n'} ;;
      *) g=$rest; rest="" ;;
    esac
    [ -n "$g" ] || continue
    # shellcheck disable=SC2254
    case "$bname" in
      $g) printf '%s:0:name:%s\n' "$f" "$g"; found=1 ;;
    esac
  done

  # content 规则：模式已编译进一个 -f 文件，每个文件只跑一条 grep（I4）
  if [ -s "$patfile" ]; then
    grep -EnIf "$patfile" "$f" >/dev/null 2>&1; grc=$?
    case "$grc" in
      0)
        # 命中才逐规则定位：输出里要带"是哪条规则"。干净文件不为这个付代价。
        while IFS= read -r pat || [ -n "$pat" ]; do
          [ -n "$pat" ] || continue
          grep -EnI -- "$pat" "$f" 2>/dev/null | while IFS= read -r m; do
            printf '%s:%s:content:%s\n' "$f" "${m%%:*}" "$pat"
          done
          grc=${PIPESTATUS[0]}
          case "$grc" in
            0) found=1 ;;
            1) : ;;
            *) return 1 ;;
          esac
        done < "$patfile"
        ;;
      1) : ;;
      *) return 1 ;;   # grep 出错 = 这次扫描没跑完 => 失败关闭
    esac
  fi
  [ "$found" -eq 1 ] && return 8
  return 0
}

# 扫描给定文件。命中行 -> stdout；0 干净 / 8 命中 / 2 用法错 / 1 规则读不到或没扫完
fa_secret_scan_paths() {
  local rules patfile globs p rc found=0
  [ $# -ge 1 ] || return 2
  rules=$(fa_secret_rules_file) || return 1
  patfile=$(mktemp) || return 1
  globs=$(_fa_secret_load_rules "$rules" "$patfile") || { rm -f "$patfile"; return 1; }

  for p in "$@"; do
    [ -f "$p" ] || continue
    _fa_secret_skip "$p" && continue
    _fa_secret_scan_file "$p" "$patfile" "$globs"; rc=$?
    case "$rc" in
      0) ;;
      8) found=1 ;;
      *) rm -f "$patfile"; return 1 ;;
    esac
  done

  rm -f "$patfile"
  [ "$found" -eq 1 ] && return 8
  return 0
}

# 扫描工作区里全部已跟踪文件。0 / 8 / 1（1 = 有文件没扫完，失败关闭）
fa_secret_scan_tracked() {
  (
    cd "$(fa_repo_root)" || return 1
    local listf patfile rules globs p rc found=0
    listf=$(mktemp) || return 1
    patfile=$(mktemp) || { rm -f "$listf"; return 1; }

    # -z + NUL 迭代：默认的 C-quote 会把非 ASCII 路径写成 "\345\257\206..."，于是
    # [ -f ] 判假、文件被静默跳过、扫描报"干净"。绝不能依赖 core.quotePath 设置。
    if ! git ls-files -z > "$listf" 2>/dev/null; then
      rm -f "$listf" "$patfile"; return 1
    fi
    rules=$(fa_secret_rules_file) || { rm -f "$listf" "$patfile"; return 1; }
    globs=$(_fa_secret_load_rules "$rules" "$patfile") || { rm -f "$listf" "$patfile"; return 1; }

    while IFS= read -r -d '' p; do
      [ -n "$p" ] || continue
      # 非普通文件（submodule/gitlink）与工作区里不存在的路径：不扫，但说出来。
      # 静默跳过 = 把没扫过的东西算成干净。
      if [ ! -f "$p" ]; then
        _fa_secret_warn "tracked path is not a regular file (submodule/gitlink, or absent from the working tree), not scanned: $p"
        continue
      fi
      _fa_secret_skip "$p" && continue
      _fa_secret_scan_file "$p" "$patfile" "$globs"; rc=$?
      case "$rc" in
        0) ;;
        8) found=1 ;;
        *) rm -f "$listf" "$patfile"; return 1 ;;
      esac
    done < "$listf"

    rm -f "$listf" "$patfile"
    [ "$found" -eq 1 ] && return 8
    return 0
  )
}
