#!/usr/bin/env bash

set -euo pipefail

RUNDIR=$(cd "$(dirname "$0")" && pwd)

cd "$RUNDIR/nix/packages/copilot"
./update.sh
