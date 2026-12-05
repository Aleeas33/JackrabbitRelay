#!/usr/bin/env bash
#
# dlm-lockwars.sh: stress-test JackrabbitDLM with its own LockFighter program,
# and check that locking really excluded every other fighter.
#
# Each LockFighter takes the lock "LockerTest", reads a counter kept in DLM's
# memory store, sometimes increments it, and releases the lock, until the
# counter reaches TARGET. With correct locking the increments of all fighters
# add up to exactly TARGET, plus 1 for the single write that creates the
# counter. A lost update (two fighters inside the lock at once) makes the sum
# larger. LockWars, upstream's launcher, only starts the fighters; this script
# also waits for them and checks the sum.
#
# Usage: ./dlm-lockwars.sh FIGHTERS TARGET [aggressive]
#   aggressive: fighters skip the client's retry and fight for the lock
# Example: ./dlm-lockwars.sh 10 1000 ; ./dlm-lockwars.sh 10 1000 aggressive

set -uo pipefail
N="${1:?number of fighters}"
M="${2:?counter target}"
MODE="${3:-}"
PY="${PY:-/home/RAPMD/bin/python3}"
LF="${LF:-/home/GitHub/JackrabbitDLM/LockFighter}"

[[ -x "$PY" && -f "$LF" ]] || { echo "need $PY and $LF"; exit 1; }

# The counter lives 10 s in DLM after its last write. Wait it out, or a
# counter left over from an earlier run would end this one at once.
echo "waiting 12 s for any earlier test counter to expire"
sleep 12

OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
start=$(date +%s.%N)
for i in $(seq "$N"); do
  if [[ -n "$MODE" ]]; then "$PY" "$LF" "$M" x >"$OUT/$i" 2>&1 &
  else "$PY" "$LF" "$M" >"$OUT/$i" 2>&1 & fi
done
wait
end=$(date +%s.%N)

# Result line: retryflag pid seconds failed successful reads writes contention% counter
"$PY" -I - "$OUT" "$N" "$M" "$start" "$end" <<'PY'
import os, sys
out, n, m = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
secs = float(sys.argv[5]) - float(sys.argv[4])
res, noise = [], []
for f in sorted(os.listdir(out), key=int):
    for line in open(os.path.join(out, f)):
        p = line.split()
        if len(p) == 9 and p[0] in ("T", "F"):
            res.append(p)
        elif line.strip():
            noise.append(f"fighter {f}: {line.strip()[:100]}")
writes = sum(int(p[6]) for p in res)
fails = sum(int(p[3]) for p in res)
locks = sum(int(p[4]) for p in res)
final = [int(p[8]) for p in res]
print(f"fighters finished : {len(res)} of {n}")
print(f"wall time         : {secs:.1f} s")
print(f"locks taken       : {locks}   lock attempts refused: {fails}")
print(f"counter at exit   : min {min(final) if final else '-'}  max {max(final) if final else '-'}  (target {m})")
print(f"increments summed : {writes}   expected {m + 1}")
for x in noise[:10]:
    print("  output:", x)
ok = len(res) == n and final and min(final) >= m and writes == m + 1 and not noise
print("RESULT:", "PASS" if ok else "FAIL")
sys.exit(0 if ok else 1)
PY
