#!/bin/bash
# Points git's hooks at the ones checked into this repo, so the gate travels
# with the project instead of living only on one machine.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

chmod +x scripts/pre-commit
ln -sf ../../scripts/pre-commit .git/hooks/pre-commit

echo "✅ pre-commit hook installed → scripts/pre-commit"
echo "   Every commit now runs SwiftFormat, SwiftLint, the build and the tests."
echo "   Bypass a single commit with: git commit --no-verify"
