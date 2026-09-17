#!/usr/bin/env bash
# Tests for tests/run.sh — the gate itself.
#
# Each case builds a throwaway suite directory: a few synthetic test-*.sh files
# plus a copy of the real runner, then reads the runner's own verdict lines and
# exit code. The synthetic files never include a copy of this file, so there is
# no recursion, and nothing here sources tests/test-*.sh.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/lib.sh
. "$here/lib.sh"
trap fa_cleanup EXIT

runner="$here/run.sh"

# 造一个一次性合成套件目录并回显路径；调用方随后用 heredoc 往里写 test-*.sh。
new_suite() {
  local d
  d=$(fa_tmp)
  cp "$runner" "$d/run.sh" || return 1
  printf '%s\n' "$d"
}

# 跑一个合成套件，把结果留在 FA_SUITE_OUT / FA_SUITE_RC 里给调用方读。
# 注意这里刻意**不**用 out=$(run_suite ...) 的写法：那会把 run_suite 放进子 shell，
# 退出码就留在子 shell 里了 —— 和 F-1 同一个坑。赋值本身在当前 shell 执行。
FA_SUITE_OUT=""
FA_SUITE_RC=0
run_suite() {
  FA_SUITE_OUT=$(bash "$1/run.sh" 2>&1)
  FA_SUITE_RC=$?
}

# ---------- A-1：只跳过的文件不能算通过 ----------
t_begin "run.sh: 全部 skip 的文件 exit 1（A-1）"
s=$(new_suite)
cat > "$s/test-only-skip.sh" <<'EOF'
#!/usr/bin/env bash
printf '  skip a: nothing to check\n'
EOF
run_suite "$s"; out=$FA_SUITE_OUT
assert_exit 1 "$FA_SUITE_RC"
assert_contains "$out" "ran zero assertions (only skips)"
assert_contains "$out" "TOTAL: 0 passed, 1 failed"

# ---------- 空文件：零输出 ----------
t_begin "run.sh: 零输出的文件 exit 1"
s=$(new_suite)
cat > "$s/test-empty.sh" <<'EOF'
#!/usr/bin/env bash
EOF
run_suite "$s"; out=$FA_SUITE_OUT
assert_exit 1 "$FA_SUITE_RC"
assert_contains "$out" "ran zero assertions"
assert_contains "$out" "TOTAL: 0 passed, 1 failed"

# ---------- 静默崩溃：exit 非零且没有 FAIL 行 ----------
t_begin "run.sh: 静默 exit 1 的文件 exit 1"
s=$(new_suite)
cat > "$s/test-silent-crash.sh" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
run_suite "$s"; out=$FA_SUITE_OUT
assert_exit 1 "$FA_SUITE_RC"
assert_contains "$out" "without reporting any FAIL"

# ---------- stderr 伪造：不得计为通过 ----------
t_begin "run.sh: 往 stderr 写 '  ok' 不得伪造通过"
s=$(new_suite)
cat > "$s/test-stderr-phantom.sh" <<'EOF'
#!/usr/bin/env bash
printf '  ok   phantom\n' >&2
EOF
run_suite "$s"; out=$FA_SUITE_OUT
assert_exit 1 "$FA_SUITE_RC"
assert_contains "$out" "ran zero assertions"
assert_contains "$out" "TOTAL: 0 passed, 1 failed"

# ---------- 正常通过的文件仍然通过 ----------
t_begin "run.sh: 正常文件 exit 0"
s=$(new_suite)
cat > "$s/test-good.sh" <<'EOF'
#!/usr/bin/env bash
printf '  ok   green case\n'
EOF
run_suite "$s"; out=$FA_SUITE_OUT
assert_exit 0 "$FA_SUITE_RC"
assert_contains "$out" "TOTAL: 1 passed, 0 failed"

# ---------- 有断言的文件里出现 skip，不算失败（防过度收紧） ----------
t_begin "run.sh: 有断言的 skip 不影响通过"
s=$(new_suite)
cat > "$s/test-ok-plus-skip.sh" <<'EOF'
#!/usr/bin/env bash
printf '  ok   green case\n'
printf '  skip a: environment limitation\n'
EOF
run_suite "$s"; out=$FA_SUITE_OUT
assert_exit 0 "$FA_SUITE_RC"
assert_contains "$out" "TOTAL: 1 passed, 0 failed"

t_summary
