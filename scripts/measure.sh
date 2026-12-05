#!/bin/bash
set -euo pipefail
[[ $(uname -s) == Darwin ]] || { echo 'macOS required'; exit 1; }
pid=$(pgrep -x QuotaBar | head -n 1 || true)
[[ -n "$pid" ]] || { echo 'Start QuotaBar first'; exit 1; }
count=${1:-30}
[[ "$count" =~ ^[1-9][0-9]*$ ]] || { echo 'Sample count must be a positive integer'; exit 1; }
echo "QuotaBar PID $pid; sample every 2 seconds ($count samples)."
echo 'MEM = macOS top physical footprint, not RSS; first CPU reading may be unrepresentative.'
/usr/bin/top -l "$count" -s 2 -pid "$pid" -stats pid,command,cpu,mem | awk -v p="$pid" '$1==p {print; fflush()}'
echo 'Direct child processes at end (expected none):'
pgrep -P "$pid" -l || true
echo 'AI CLI processes (may be unrelated; compare PPID and start time):'
ps -axo pid,ppid,etime,comm | grep -E '(^|/)(codex|agy|gemini|language_server)([[:space:]]|$)' || true
