#!/bin/bash
# Runs the task named in .rr/task (scripts/<task>.sh) and logs to .rr/last.log
cd "$(dirname "$0")"
mkdir -p .rr   # not in a fresh clone
TASK=$(cat .rr/task 2>/dev/null || echo probe)
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.homebrew/bin:$PATH"
{
  echo "=== $TASK started $(date) ==="
  [ -f ".rr/$TASK.sh" ] && bash ".rr/$TASK.sh" || bash "scripts/$TASK.sh"
  echo "=== $TASK exit=$? finished $(date) ==="
} > .rr/last.log 2>&1
echo "done: $TASK — see .rr/last.log"
exit 0
