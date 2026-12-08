#!/bin/sh
# End-to-end check against modman (read-only use of its checkout):
# copy modman's src/ to a temporary directory, shake and minify it with the
# closure mode, run the result and the original under modman's Moonstone
# environment with scratch XDG_* / MODMAN_DB directories, compare their
# output, then force a crash and map its traceback back to the source.
#
#   sh scripts/e2e-modman.sh [path/to/modman]    (default: ../modman)
#
# Needs moon, luajit, lua and python3. MODMAN_NO_NODE keeps every command in
# process, so no running modman node is contacted.
set -eu
QUAVER=$(cd "$(dirname "$0")/.." && pwd)
MODMAN=$(cd "${1:-$QUAVER/../modman}" && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/quaver-modman.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
cp -R "$MODMAN/src" "$WORK/src"
cd "$WORK"

cat > quaver.config.lua <<'EOF'
-- modman CLI and node entry: reachability-only shaking of src/. Libraries
-- come from the Moonstone environment at run time, so they stay external.
local level = os.getenv('QUAVER_E2E_LEVEL') or 'safe'
return {
  entry = 'main', mode = 'closure', roots = {'src'},
  minify = {level = level}, maps = true, report = true,
  keep = {
    {pattern = 'node', reason = 'second entry: src/node.lua, started by the native node binary (build.zig)'},
  },
  externals = {'ffi', 'socket', 'modman_native', 'alter', 'alter_json', 'clingy', 'clingy.**', 'valua', 'valua.**',
    'meteorite', 'meteorite.**', 'hydronium', 'hydronium.**', 'hydronium_ink', 'hydronium_ink.**', 'libsql', 'libsql.**'},
}
EOF

QUAVER_E2E_LEVEL=compact lua "$QUAVER/src/main.lua" build quaver.config.lua compact >/dev/null
lua "$QUAVER/src/main.lua" build quaver.config.lua dist
sed -n '/^sizes:/,/^$/p' dist/quaver-report.txt
echo "compact (no usable line numbers): $(sed -n 's/^  total: .* -> \([0-9]*\) bytes.*/\1/p' compact/quaver-report.txt) bytes"
sed -n '/^dynamic loading:/p;/^introspection/,/^$/p;/^optional dependencies/,/^$/p' dist/quaver-report.txt
echo "dropped: $(grep -c '^drop ' dist/quaver-report.txt || true) modules"

mkdir -p scratch/home scratch/data scratch/state scratch/config scratch/runtime scratch/cache
run() {
  moon -C "$MODMAN" exec -- env HOME="$WORK/scratch/home" XDG_DATA_HOME="$WORK/scratch/data" \
    XDG_STATE_HOME="$WORK/scratch/state" XDG_CONFIG_HOME="$WORK/scratch/config" \
    XDG_RUNTIME_DIR="$WORK/scratch/runtime" XDG_CACHE_HOME="$WORK/scratch/cache" \
    MODMAN_DB="$WORK/scratch/data/modman.db" MODMAN_NO_NODE=1 MODMAN_NODE_SOCKET="$WORK/scratch/runtime/node.sock" \
    MODMAN_LOG_DIR="$WORK/scratch/state/logs" "$@"
}
status=0
for command in "--help" "instance --help" "instance list" "instance list --json" "logs path"; do
  # shellcheck disable=SC2086
  run luajit "$WORK/dist/main.lua" $command >min.out 2>&1 && a=0 || a=$?
  # shellcheck disable=SC2086
  run luajit "$WORK/src/main.lua" $command >src.out 2>&1 && b=0 || b=$?
  # Run ids and timestamps differ between any two runs.
  sed -E 's/"(invocation_id|timestamp)":("[^"]*"|[0-9]+)/"\1":_/g' min.out >min.norm
  sed -E 's/"(invocation_id|timestamp)":("[^"]*"|[0-9]+)/"\1":_/g' src.out >src.norm
  if [ "$a" = "$b" ] && cmp -s min.norm src.norm; then
    echo "same output and exit ($a): modman $command"
  else
    echo "DIFFERENT: modman $command (minified $a, original $b)"; diff min.norm src.norm | head -5; status=1
  fi
done

# Forced crash (modman.log's MODMAN_TEST_CRASH hook) in the minified tree.
run env MODMAN_TEST_CRASH=handler luajit "$WORK/dist/main.lua" instance list >crash.out 2>&1 || true
python3 - "$WORK/scratch/state/logs" >stack.txt <<'EOF'
import glob, json, sys
for path in sorted(glob.glob(sys.argv[1] + '/*.ndjson')):
    for line in open(path):
        record = json.loads(line)
        if record.get('crash') and isinstance(record.get('err'), dict):
            print(record['err']['stack'])
            sys.exit(0)
sys.exit('no crash record found')
EOF
lua "$QUAVER/src/main.lua" map --base "$WORK/dist" dist/quaver-map.lua stack.txt >mapped.txt
expected=$(grep -n 'return nothing.forced_by_MODMAN_TEST_CRASH' src/modman/log.lua | cut -d: -f1)
caller=$(grep -n 'test_crash("handler")' src/modman/log.lua | cut -d: -f1)
echo "crash traceback, mapped:"
sed -n '1,4p' mapped.txt
if grep -q "^src/modman/log.lua:$expected: attempt to index" mapped.txt && grep -q "src/modman/log.lua:$caller: in function" mapped.txt; then
  echo "mapped to src/modman/log.lua:$expected (crash) and :$caller (caller)"
else
  echo "MAPPING FAILED: expected src/modman/log.lua:$expected"; status=1
fi
exit $status
