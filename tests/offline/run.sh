#!/bin/sh
# Runs every offline suite against the mod in this repository (or the root given as $1), eight at a time.
# Needs LuaJIT on PATH, and runs it with the JIT off, as the game does. Exits 1 when a suite fails or is
# missing. The other files here are tools, run by hand: regress.lua and regress25.lua print a scripted
# fight frame by frame to compare two versions, compat.lua and debuglog.lua show loading and log output.
cd "$(dirname "$0")" || exit 1
root=${1:-$(cd ../.. && (pwd -W 2>/dev/null || pwd))}
mod="$root/OverflowMeter/scripts/mods/OverflowMeter"
out=$(mktemp -d) || exit 1
trap 'rm -rf "$out"' EXIT
count=0
suite() {
    count=$((count + 1))
    number=$(printf '%03d' $count)
    printf '%s\n' "$*" | sed "s|$root||" > "$out/$number.name"
    (cd "$dir" && luajit -joff "$@" > "$out/$number.log" 2>&1) &
    [ $((count % 8)) -eq 0 ] && wait
    return 0
}

dir=.
for s in zealot psyker cryptic veteran_truth vet21 truth truth2 headroom_diag diag headroom predicted blessings kill_blessings blessing_rules veteran_fixes refused timing dauntless adamant broker ogryn sweeps ogryn_blessings truth_classes gaps_arbitrator gaps_zealot gaps_psyker gaps_veteran gaps_skitarius mission_sharing; do suite "$s.lua" "$root"; done
for a in cryptic veteran zealot psyker dauntless adamant broker ogryn; do suite chained.lua "$root" $a; suite prop_kills.lua "$root" $a; done
for v in all none; do suite cryptic2.lua "$root" $v; done
for o in mod_first hud_first; do suite hidden.lua "$root" $o; done
suite sharing.lua "$root"
dir=../..
suite tests/ingame/ofm_runner_test.lua "$mod"
if [ -d "$dir/${DARKTIDE_SOURCE:-../Darktide-Source-Code}" ] || [ -d "${DARKTIDE_SOURCE:-/nonexistent}" ]; then
    suite tests/ingame/ofm_runner_strict_test.lua "$mod"
else
    echo "ofm_runner_strict_test.lua skipped: no game source (set DARKTIDE_SOURCE)"
fi
wait

failed=0
for name in "$out"/*.name; do
    log="${name%.name}.log"
    line=$(grep -E '^passed=[0-9]+ failed=[0-9]+' "$log" | tail -1)
    printf '%-34s %s\n' "$(cat "$name")" "${line:-CRASHED}"
    case "$line" in
        *failed=0) ;;
        *) failed=1; grep -E 'FAIL|rror|\.lua:[0-9]+:' "$log" | head -8 | sed 's/^/    /' ;;
    esac
done
exit $failed
