#!/bin/bash
# Points git's hooks at the ones checked into this repo, so the gate travels
# with the project instead of living only on one machine.
set -euo pipefail

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$APP_DIR"
HOOKS_DIR="$(git rev-parse --git-path hooks)"

chmod +x scripts/pre-commit
mkdir -p "$HOOKS_DIR"
ln -sf "$APP_DIR/scripts/pre-commit" "$HOOKS_DIR/pre-commit"

echo "✅ pre-commit hook installed → apps/macos/scripts/pre-commit"
echo "   Every commit that touches apps/macos now runs SwiftFormat, SwiftLint, the build and the tests."
echo "   Bypass a single commit with: git commit --no-verify"
