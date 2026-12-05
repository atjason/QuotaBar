#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift test
if grep -nE 'posix_spawn|NSTask|system\(|popen\(|/bin/sh|/bin/zsh|/bin/bash' Sources/QuotaBar/*.swift; then echo 'Unexpected shell or legacy process API'; exit 1; fi
echo 'Source checks passed.'
