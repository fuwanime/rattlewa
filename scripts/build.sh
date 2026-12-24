#!/usr/bin/env bash
# Builds rattlewa (and the Open Rattle stack crates it uses) with the Rattle
# compiler, without proofs, and optionally runs its tests.
#
# usage: scripts/build.sh PACKAGE [RATTLE_SRC]
#
#   PACKAGE     a folder with `rattle` (the compiler binary) and `std/` (the
#               standard library's built interfaces: core.rti, std.rti, ...).
#               `stack/rattle-std.sh` in the Rattle repository makes one.
#   RATTLE_SRC  a checkout of openrattleorg/rattle; default $RATTLE_SRC, then
#               ../rattle, then ~/Projects/rattle.
#
# environment:
#   OUT         where the build goes (default: a fresh directory under /tmp)
#   RUN_TESTS   set to 1 to also build the crate's #[test] functions and run them
#   TEST_TIMEOUT  seconds one test may take (default 60)
#
# The steps are the ones stack/rattle.sh uses: interface, bodies, object, then
# link. Nothing is proved (there are no contracts yet, and --unproved is what
# stack/rattle.sh does). This script has not been run: the machine it was
# written on cannot build the compiler (it needs AVX2 and 16 GiB of memory).

set -uo pipefail
cd "$(dirname "$0")/.."
root=$(pwd)

if [ $# -lt 1 ] || [ ! -x "$1/rattle" ] || [ ! -f "$1/std/std.rti" ]; then
  echo "usage: scripts/build.sh PACKAGE [RATTLE_SRC]   (PACKAGE holds rattle and std/)" >&2
  exit 2
fi
package=$(cd "$1" && pwd)
shift
rattle_src=${1:-${RATTLE_SRC:-}}
if [ -z "$rattle_src" ]; then
  for candidate in ../rattle ~/Projects/rattle; do
    if [ -d "$candidate/stack" ]; then rattle_src=$candidate; break; fi
  done
fi
if [ -z "$rattle_src" ] || [ ! -f "$rattle_src/stack/test.sh" ] || [ ! -f "$rattle_src/rattle/bazel/harness/plain.rt" ]; then
  echo "build.sh: RATTLE_SRC must be a checkout of openrattleorg/rattle" >&2
  exit 2
fi
rattle_src=$(cd "$rattle_src" && pwd)
rattle=$package/rattle
std=$package/std
libraries=core,os,access,heap,global,alloc,std
out=$(realpath -m "${OUT:-$(mktemp -d)}")
mkdir -p "$out"/{lib,tests,run,log,harness,programs}
cp "$rattle_src/rattle/bazel/harness/plain.rt" "$rattle_src/rattle/bazel/harness/protocol.rt" "$out/harness/"

# folder:crate_name:dependencies, in build order, from the stack's own list.
stack_crates=()
while IFS=: read -r folder name deps; do
  stack_crates+=("$folder:$name:$deps")
done < <(sed -n '/^CRATES=(/,/^)/p' "$rattle_src/stack/test.sh" | grep '"' | tr -d ' "')

# rattlewa itself, and the stack crates it names as dependencies.
here_spec=".:rattlewa:crypto,compress,client,ws,tls,x509"
all_crates=("${stack_crates[@]}" "$here_spec")

declare -A folder_of deps_of
for spec in "${all_crates[@]}"; do
  IFS=: read -r folder name deps <<< "$spec"
  folder_of[$name]=$folder
  deps_of[$name]=$deps
done

# The closure of rattlewa's dependencies (rattlewa included), in the stack
# list's order.
needed=("rattlewa")
mark() {
  local dep
  for dep in ${deps_of[$1]//,/ }; do
    [[ " ${needed[*]} " == *" $dep "* ]] || { mark "$dep"; needed+=("$dep"); }
  done
}
mark rattlewa
selected_crates=()
for spec in "${all_crates[@]}"; do
  IFS=: read -r folder name deps <<< "$spec"
  for want in "${needed[@]}"; do
    if [ "$want" = "$name" ]; then selected_crates+=("$spec"); fi
  done
done

where_of() { # folder of a crate, with rattlewa's own src at the repo root
  if [ "$1" = rattlewa ]; then echo "$root"; else echo "$rattle_src/stack/${folder_of[$1]}"; fi
}

interfaces() {
  local name=$1 where=$2 dep
  for dep in core alloc std; do printf '%s\n' --interface "$std/$dep.rti" --codegen-interface "$std/$dep.rtc"; done
  for dep in ${deps_of[$name]//,/ }; do printf '%s\n' --interface "$where/$dep.rti" --codegen-interface "$where/$dep.rtc"; done
}

below_seen=
below_walk() {
  local dep
  for dep in ${deps_of[$1]//,/ }; do below_walk "$dep"; done
  [[ " $below_seen " == *" $1 "* ]] || below_seen+=" $1"
}
below() { below_seen=; below_walk "$1"; local c; for c in $below_seen; do [ "$c" = "$1" ] || echo "$c"; done; }

first_error() { grep -m1 -A3 '^error' "$1" | tr '\n' ' ' | tr -s ' ' | cut -c1-300; }

# build_crate NAME ROOT WHERE [--tests]
build_crate() {
  local name=$1 root_file=$2 where=$3 tests=${4:-} dep
  local common=(--library-crates "$libraries" --crate-name "$name" ${tests:+$tests})
  local opts=(); mapfile -t opts < <(interfaces "$name" "$out/lib")
  local exports=() lib; for lib in ${libraries//,/ }; do exports+=("$std/$lib.rtg"); done
  for dep in $(below "$name"); do exports+=("$out/lib/$dep.rtg"); done
  mkdir -p "$where"
  "$rattle" interface "${common[@]}" --output "$where/$name.rti" --codegen-output "$where/$name.rtc" "${opts[@]}" "$root_file" &&
  "$rattle" bodies "${common[@]}" --output "$where/$name.rtb" --export-output "$where/$name.rtg" "${opts[@]}" "$root_file" &&
  "$rattle" object "${common[@]}" --output "$where/$name.rto" "$where/$name.rtb" "${exports[@]}" &&
  ln -sfn "$name.rto" "$where/$name.rts"
}

# link_program NAME ROOT DIRECT_DEPENDENCIES TESTED_CRATE
link_program() {
  local name=$1 root_file=$2 direct=$3 tested=${4:-} dep lib
  local common=(--library-crates "$libraries" --crate-name "$name") opts=() exports=() objects=() seen=
  for lib in core alloc std; do opts+=(--interface "$std/$lib.rti" --codegen-interface "$std/$lib.rtc"); done
  for lib in ${libraries//,/ }; do exports+=("$std/$lib.rtg"); objects+=("$std/$lib.rts"); done
  for dep in $direct; do
    local where=$out/lib; [ "$dep" = "$tested" ] && where=$out/tests
    opts+=(--interface "$where/$dep.rti" --codegen-interface "$where/$dep.rtc")
    for lib in $(below "$dep") "$dep"; do
      [[ " $seen " == *" $lib "* ]] && continue
      seen+=" $lib"
      where=$out/lib; [ "$lib" = "$tested" ] && where=$out/tests
      exports+=("$where/$lib.rtg"); objects+=("$where/$lib.rts")
    done
  done
  "$rattle" interface "${common[@]}" --output "$out/programs/$name.rti" --codegen-output "$out/programs/$name.rtc" "${opts[@]}" "$root_file" &&
  "$rattle" bodies "${common[@]}" --output "$out/programs/$name.rtb" --export-output "$out/programs/$name.rtg" "${opts[@]}" "$root_file" &&
  "$rattle" object "${common[@]}" --output "$out/programs/$name.rto" "$out/programs/$name.rtb" "${exports[@]}" &&
  "$rattle" link --unproved "${common[@]}" --output "$out/programs/$name" "${objects[@]}" "$out/programs/$name.rto"
}

echo "== libraries"
failed=
for spec in "${selected_crates[@]}"; do
  IFS=: read -r folder name deps <<< "$spec"
  blocked=
  for dep in ${deps//,/ }; do
    [ "$(cat "$out/log/$dep.lib" 2>/dev/null)" = ok ] || blocked=$dep
  done
  if [ -n "$blocked" ]; then
    echo "  $name: skipped, $blocked did not build"; failed=1; continue
  fi
  if [ "$name" = rattlewa ]; then
    src="$root/src/lib.rt"
  else
    src="$(where_of "$name")/src/lib.rs"
  fi
  if [ -n "${SKIP_BUILT:-}" ] && [ "$name" != rattlewa ] && [ -f "$out/lib/$name.rto" ]; then
    echo ok > "$out/log/$name.lib"; echo "  $name: ok (cached)"; continue
  fi
  if build_crate "$name" "$src" "$out/lib" > "$out/log/$name.lib.log" 2>&1; then
    echo ok > "$out/log/$name.lib"; echo "  $name: ok"
  else
    echo failed > "$out/log/$name.lib"; failed=1
    echo "  $name: FAILED: $(first_error "$out/log/$name.lib.log")"
  fi
done

if [ -n "$failed" ]; then
  echo "rattlewa: a library did not build; logs in $out/log" >&2
  exit 1
fi
echo "rattlewa built: $out/lib/rattlewa.rts"

if [ "${BUILD_EXAMPLE:-0}" = 1 ]; then
  echo "== example"
  if link_program bot "$root/examples/bot/main.rt" rattlewa "" > "$out/log/bot.log" 2>&1; then
    echo "  bot: ok -> $out/programs/bot"
  else
    echo "  bot: FAILED: $(first_error "$out/log/bot.log")" >&2
    exit 1
  fi
fi

if [ "${RUN_TESTS:-0}" = 1 ]; then
  echo "== tests"
  if ! build_crate rattlewa "$root/src/lib.rt" "$out/tests" --tests > "$out/log/rattlewa.tests.log" 2>&1; then
    echo "rattlewa tests FAILED to build: $(first_error "$out/log/rattlewa.tests.log")" >&2
    exit 1
  fi
  opts=(); mapfile -t opts < <(interfaces rattlewa "$out/lib")
  if ! "$rattle" test-list --library-crates "$libraries" --crate-name rattlewa --tests --output "$out/log/rattlewa.list" "${opts[@]}" "$root/src/lib.rt" > "$out/log/rattlewa.list.log" 2>&1; then
    echo "could not list the tests: $(first_error "$out/log/rattlewa.list.log")" >&2
    exit 1
  fi
  if ! link_program rattlewa_tests "$out/harness/plain.rt" rattlewa rattlewa > "$out/log/rattlewa.harness.log" 2>&1; then
    echo "could not link the test harness: $(first_error "$out/log/rattlewa.harness.log")" >&2
    exit 1
  fi
  passed=0; count=0
  while read -r id test expected text; do
    [ "$expected" = ignored ] && { echo "  ignored $test"; continue; }
    count=$((count + 1)); status=0
    { timeout "${TEST_TIMEOUT:-60}" "$out/programs/rattlewa_tests" "$id" < /dev/null > "$out/log/rattlewa.$id.out" 2>&1; } 2>/dev/null || status=$?
    reason=
    case $status in
      50) passed=$((passed + 1)) ;;
      132) reason=panicked ;;
      124) reason="timed out" ;;
      51) reason="returned an error" ;;
      *) reason="status $status" ;;
    esac
    if [ -n "$reason" ]; then echo "  FAILED $test: $reason"; else echo "  ok $test"; fi
  done < "$out/log/rattlewa.list"
  echo "== $passed of $count tests passed"
  [ "$passed" = "$count" ]
fi
