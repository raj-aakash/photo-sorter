#!/bin/zsh
# Runs every file test on throwaway files. Uses a small temporary exFAT drive (the format cameras use).
set -e
cd "${0:A:h}/.."
mkdir -p build
SRC=(Sources/PhotoSorter/{Files,Session,Importer}.swift Tests/{main,FileTests,SafetyTests,ReviewTests}.swift)
swiftc -O -swift-version 5 $SRC -o build/tests & A=$!
swiftc -swift-version 5 -sanitize=address,undefined $SRC -o build/tests-asan 2>/dev/null & B=$!
swiftc -O -swift-version 5 Sources/PhotoSorter/{Files,Session,Importer,Images,Model,Views}.swift Tests/UI/main.swift -o build/uitests & C=$!
wait $A; wait $C; wait $B || cp build/tests build/tests-asan
W=$(mktemp -d "$PWD/build/run.XXXX"); T=$(mktemp -d /tmp/photosorter.XXXX); V="SORT$$"; M="/Volumes/$V"
trap 'hdiutil detach -quiet "$M" || true; rm -rf "$W" "$T"' EXIT
hdiutil create -quiet -size 100m -fs exFAT -volname "$V" "$W/d.dmg"
hdiutil attach -quiet -nobrowse "$W/d.dmg"
typeset -A name; pids=()
go() { local n=$1 bin=$2 what=$3 dir=$4; mkdir -p "$dir" ${5:+"$5"}; build/$bin ${what:+$what} "$dir" ${5:+"$5"} ${@:6} > "$W/$n.txt" 2>&1 & name[$!]=$n; pids+=($!); }
go "Mac folder, raws to exFAT drive"  tests-asan files   "$W/a" "$M/a"
go "exFAT card, raws to Mac"          tests-asan files   "$M/b" "$W/b"
go "exFAT card only"                  tests      files   "$M/c"
go "Folder under tmp"                 tests      files   "$T/d"
go "Random use on Mac"                tests      random  "$W/e" "$W/e2" 60
go "Random use, Mac and exFAT"        tests-asan random  "$W/f" "$M/f" 12
go "Killed on Mac"                    tests      kill    "$W/g" "$W/g2" 150
go "Killed, Mac and exFAT"            tests      kill    "$W/h" "$M/h" 100
go "Hostile drive"                    tests-asan hostile "$W/i"
go "Review findings"                  tests-asan review  "$W/k"
go "Pulled and swapped drives"        tests      drives  "$W/l"
go "Speed"                            tests      speed   "$W/j"
go "Keys, swipes and screens"         uitests    ""      "$W/m"
rc=0
for p in $pids; do
  if wait $p; then r=passed; else r=FAILED; rc=1; fi
  echo "== ${name[$p]}: $r"
  if [[ $r = FAILED || -n $VERBOSE ]]; then cat "$W/${name[$p]}.txt"; else grep -v '^ok    [a-zA-Z0-9“]' "$W/${name[$p]}.txt" || true; fi
done
[[ $rc = 0 ]] && echo "ALL PASSED" || echo "SOME TESTS FAILED"
exit $rc
