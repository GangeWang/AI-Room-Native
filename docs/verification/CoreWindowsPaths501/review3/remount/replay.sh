#!/bin/bash
set -euo pipefail
umask 077
export AIROOM_PROBE_TREE="$(cd "$1" && pwd -P)"
cd "$(dirname "$0")"
test "$(uname -s)" = Darwin
test "$(id -u)" != 0
test ! -e session
test ! -e original-cases
test ! -e candidate-cases
python3 -B prepare.py setup
python3 -B prepare.py original
python3 -B run.py original | tee original.log
python3 -B prepare.py candidate --refresh
python3 -B run.py candidate | tee candidate.log
python3 -B compare.py original candidate
python3 -B post.py candidate
python3 -B after_remount.py candidate
