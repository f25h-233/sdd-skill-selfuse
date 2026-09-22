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
# a name glob that could never match a basename, or a `content:` pattern that
# grep accepts but that can never match what it says (DEAD-RULE VALIDATION
# below), fails CLOSED with rc=1 and a diagnostic naming the line. A rule that
# silently stops matching is exactly what this check exists to stop: the scan
# would keep reporting "clean" while enforcing nothing. The CRLF and indented
# cases are the same family — a whole rules file that reads fine and enforces
# nothing is worse than one that refuses to load.
#
# DEAD-RULE VALIDATION (_fa_secret_dead_rule) rejects three ERE constructs that
# GNU grep ACCEPTS (exit 1, not the exit 2 the bulk compile check looks for)
# while the rule means something other than what the author wrote:
#   1. an unescaped `(?` — PCRE syntax, not ERE. `(?i)AKIA[0-9A-Z]{16}` matches
#      the literal text `iAKIA...`, so a case-insensitive rule is dead for every
#      real key: the scan reports clean and no diagnostic is printed.
#   2. `\` + an ordinary letter — ERE has no `\d` / `\A` / `\p{L}` shorthand;
#      grep drops the backslash and matches the letter, so `password\d+` silently
#      becomes `passwordd+`. GNU's own extensions (\w \W \s \S \b \B \< \> \' \`)
#      and \1 back-references are real constructs, stay legal, are not flagged.
#   3. `*` `+` `?` (or an interval) with nothing to repeat — grep repeats the
#      empty string, so the rule matches EVERY line and the gate blocks every
#      push.
# Escaped and bracketed text is skipped, so `\(?` (an optional literal paren),
# `[(?]` and `ok\{brace` are not false-flagged: a validator that kills correct
# rules is itself a reason to bypass the hook.
#
# NAME RULES ARE GLOBS MATCHED AGAINST THE BASENAME, not the whole path. In
# `case`, * also matches /, so a path glob cannot tell "the keyword is in the
# filename" from "the keyword is in a parent directory": whole-path matching
# fired on docs/secrets.md and cookies/README.md, and an unanchored glob such as
# id_rsa* could never match a file below the repository root at all. The rule set
# anchors credential words to a basename plus a credential-ish extension, and
# uses exact (wildcard-free) basenames for the standard extensionless credential
# files — see secretscan.rules.
#
# `name!:` IS THE EXEMPTION KIND — same glob, same basename, but a match clears
# the path instead of flagging it, independent of rule order. It exists because
# a public key is not a secret and committing one is routine (dotfiles repos,
# authorized_keys provisioning, CI keys): `*.pub` is exempt while `id_rsa` and
# `id_ed25519` — the private halves — still block. Exemptions apply to name rules
# only; content rules are unaffected.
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

# FA_SECRETSCAN_IGNORE 是**会话自己就能种下**的环境变量：任何它能写的 shell rc 文件
# 都能 export 它，而扫描器在命中/通过时印的是**固定文案** —— 不把它写进输出，读者
# 完全看不出扫描范围被缩小了。这与被删掉的 SDD_FULLAUTO_SKIP_MIRROR 是同一性质
# （"唯一证据脚本可以被无条件削弱而输出不变"），差别只在于它是**精确路径**白名单
# 而不是总开关，所以严重度略低。
#
# 处置：不 unset 它（合法的 allow-list 用法要留着 —— 用户可能真的在仓库里放了一个
# 看着像密钥的测试样本），而是**在证据行里如实报出来**。看到 `OK secrets` 的人因此
# 知道这一遍少扫了什么。
# -> stdout 一段可以直接拼进详情行的注释；变量没设时输出为空串
fa_secret_ignore_note() {
  local ig=${FA_SECRETSCAN_IGNORE:-}
  [ -n "$ig" ] || return 0
  if [ -f "$ig" ]; then
    printf ' [FA_SECRETSCAN_IGNORE=%s is in force: the paths listed there were SKIPPED]' "$ig"
  else
    printf ' [FA_SECRETSCAN_IGNORE=%s is set but is not a file: nothing was skipped]' "$ig"
  fi
}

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

# 一条 `content:` 规则"看着能用、grep 也收下、却与作者本意不同"的三类写法。
# 共同点：grep 退出码是 1（无匹配）而不是 2（编译失败），所以整体那次编译检查
# 看不见它们，扫描一路报"干净"—— 这正是 C2 要根除的静默失效，且是它盖不住的
# 那一类（`{20,` 是同一个家族的第四种，见下）：
#
#   1) 未转义的 `(?` —— PCRE 扩展组的写法。ERE 里 `(` 开组、`?` 是量词，grep 把
#      `(?i)AKIA` 读成"字面量 i 后跟 AKIA"，写"忽略大小写"的人得到一条死规则。
#      `(?:` / `(?=` / `(?<` / `(?P<` 同理，全都不是 ERE 构造。
#   2) `\` + 普通字母 —— ERE 没有 `\d` / `\A` / `\z` / `\p{L}` / `\Q` 这些简写，
#      grep 丢掉反斜杠按字面量匹配（`\d` 就是 `d`），于是 `password\d+` 成了
#      `passwordd+`，`\d{4}` 成了 `d{4}`。GNU 自己的扩展（\w \W \s \S \b \B
#      \< \> \' \`）与 \1 反向引用是真构造函数，不在拒绝之列；标点转义（\. \-
#      \/ \[ …）照旧合法。
#   3) 没有东西可重复的 `*` `+` `?`（或紧跟其后的区间） —— grep 按"重复空串"
#      处理，规则于是匹配**每一行**：一条写错的规则把闸门变成一堵墙，每次推送
#      都被自己拦住，用户下一步就是 --no-verify。
#   4) 紧跟数字或逗号、却没有右括号的 `{` —— grep 按字面量处理，规则永不匹配。
#
# 扫描时跳过 \x 转义与 [...] 括号表达式，所以 `\(?`（可选的字面量左括号）、
# `[(?]`、`ok\{brace` 这些**正确**写法不会被误判。校验过宽会把用户写对的规则
# 判死，那同样是把闸门变成绕行理由。
#
# 结果写进 _FA_SECRET_DEAD 而不是 stdout：本机一次命令替换约 26ms（Windows 的
# fork 代价），而这条路径每条 content 规则都要走；用变量让校验保持零 fork。
# 返回 0 = 这条规则是坏的（原因在 _FA_SECRET_DEAD），1 = 没问题。
_fa_secret_dead_rule() {
  local p=$1 n=${#1} i=0 c nxt rest prev=0
  _FA_SECRET_DEAD=""
  while [ "$i" -lt "$n" ]; do
    c=${p:i:1}
    case "$c" in
      '\')
        nxt=${p:i+1:1}
        case "$nxt" in
          '') break ;;                 # 结尾孤立反斜杠：grep 报错，交给整体编译检查
          [wWbBsS]|[1-9]) ;;           # GNU 扩展 / 反向引用：真构造函数
          '0')
            # \1…\9 是反向引用，而且成员不够时 grep 自己报错（退出 2，编译检查抓得住）；
            # 只有 \0 是例外：grep 收下并按字面量 0 匹配，写 \0 的人以为那是 NUL。
            _FA_SECRET_DEAD="\\0 is not a back-reference (those start at \\1), so grep matches a literal '0'"
            return 0 ;;
          [A-Za-z])
            _FA_SECRET_DEAD="ERE has no \\$nxt escape, so grep drops the backslash and matches a literal '$nxt'"
            return 0 ;;
        esac
        i=$((i + 2)); prev=1; continue
        ;;
      '[')
        # 括号表达式：跳过可选的前导 ^ 与紧跟其后的字面量 ]
        i=$((i + 1))
        [ "${p:i:1}" = '^' ] && i=$((i + 1))
        [ "${p:i:1}" = ']' ] && i=$((i + 1))
        while [ "$i" -lt "$n" ] && [ "${p:i:1}" != ']' ]; do
          i=$((i + 1))
        done
        i=$((i + 1)); prev=1; continue
        ;;
      '(')
        nxt=${p:i+1:1}
        if [ "$nxt" = '?' ]; then
          _FA_SECRET_DEAD="'(?' is PCRE syntax, not ERE: grep reads it as literal characters, so this rule can never match what it means"
          return 0
        fi
        prev=0
        ;;
      ')' )
        prev=1 ;;                      # 分组结束可以接量词：(ab)*
      '|')
        prev=0 ;;                      # a|* 与 (*a) 一样匹配每一行
      '^'|'$')
        prev=0 ;;                      # 锚点不是可重复的原子：^* 匹配每一行
      '{')
        nxt=${p:i+1:1}
        case "$nxt" in
          [0-9]|',')
            rest=${p:i}
            case "$rest" in
              *'}'*) ;;                # 闭合了；区间合法与否交给整体编译检查
              *)
                _FA_SECRET_DEAD="interval brace is never closed, so grep reads '{' as a literal and the rule can never match as written"
                return 0 ;;
            esac
            if [ "$prev" -eq 0 ]; then
              _FA_SECRET_DEAD="interval repetition with nothing to repeat (grep matches every line, blocking every push)"
              return 0
            fi
            ;;
        esac
        ;;
      '*'|'+'|'?')
        if [ "$prev" -eq 0 ]; then
          _FA_SECRET_DEAD="repetition operator '$c' with nothing to repeat (grep matches every line, blocking every push)"
          return 0
        fi
        ;;
      *)
        prev=1 ;;
    esac
    i=$((i + 1))
  done
  return 1
}

# 解析 + 校验规则文件。content 模式写进 $2；stdout 打印 name glob（每行一个，
# 交给 _fa_secret_scan_file 的 case 循环）。`name!` 规则的 glob 前面加一个 `!`
# 作为标记 —— 正则在扫描器里被拆成"命中清单 / 豁免清单"两份。任何一处校验不过
# -> stderr 诊断（带行号）+ rc 1，绝不"跳过这条继续"。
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
      name|name!)
        case "$pat" in
          '')   _fa_secret_warn "rules line $n: empty name pattern: $line"; return 1 ;;
          */*)  _fa_secret_warn "rules line $n: name pattern matches a basename, so it cannot contain '/': $line"; return 1 ;;
          '!'*) _fa_secret_warn "rules line $n: a name pattern may not start with '!' (that prefix is reserved: it marks an exemption in the glob list): $line"; return 1 ;;
        esac
        if [ "$kind" = 'name!' ]; then
          printf '!%s\n' "$pat"       # 豁免清单
        else
          printf '%s\n' "$pat"
        fi
        ;;
      content)
        [ -n "$pat" ] || { _fa_secret_warn "rules line $n: empty content pattern: $line"; return 1; }
        if _fa_secret_dead_rule "$pat"; then
          _fa_secret_warn "rules line $n: $_FA_SECRET_DEAD: $line"
          return 1
        fi
        printf '%s\n' "$pat" >> "$patfile" || return 1
        ;;
      *)
        _fa_secret_warn "rules line $n: unknown rule kind '$kind' (want name:, name!: or content:): $line"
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
  local f=$1 patfile=$2 globs=$3 bname rest g pat m grc found=0 exempt=0 hits=""
  [ -f "$f" ] || return 0
  bname=${f##*/}

  # name 规则：纯 bash 循环，一条规则零 fork。$g 故意不加引号 —— 它就是 glob。
  # `!` 前缀是豁免清单（name! 规则）：命中即整个 basename 的 name 判定作废。
  # 命中先攒进 hits、循环走完再决定发不发，所以豁免与规则顺序无关 —— 写在后面的
  # 豁免同样能撤销写在前面的命中，否则"公钥放行"得靠人肉排序。
  rest=$globs
  while [ -n "$rest" ]; do
    case "$rest" in
      *$'\n'*) g=${rest%%$'\n'*}; rest=${rest#*$'\n'} ;;
      *) g=$rest; rest="" ;;
    esac
    [ -n "$g" ] || continue
    case "$g" in
      '!'*)
        # shellcheck disable=SC2254
        case "$bname" in ${g#!}) exempt=1 ;; esac
        ;;
      *)
        # shellcheck disable=SC2254
        case "$bname" in
          $g) hits="$hits$f:0:name:$g"$'\n' ;;
        esac
        ;;
    esac
  done
  if [ "$exempt" -eq 0 ] && [ -n "$hits" ]; then
    printf '%s' "$hits"
    found=1
  fi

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
