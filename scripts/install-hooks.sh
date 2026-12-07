#!/usr/bin/env bash
set -euo pipefail

# Installs a local pre-push hook that runs the mixin test suite.
# Safe by default: refuses to overwrite an existing non-identical hook unless --force is passed.

FORCE=false
if [[ "${1:-}" == "--force" ]]; then
  FORCE=true
elif [[ "${1:-}" != "" ]]; then
  echo "Usage: $0 [--force]" >&2
  exit 2
fi

HOOK_PATH=".git/hooks/pre-push"
TMP_HOOK="$(mktemp)"

chmod +x scripts/test-mixins.sh

cat <<'EOF' > "$TMP_HOOK"
#!/usr/bin/env bash
set -euo pipefail

echo "Running pre-push sandbox mixin checks..."
./scripts/test-mixins.sh
EOF

chmod +x "$TMP_HOOK"

if [[ -f "$HOOK_PATH" ]]; then
  if cmp -s "$TMP_HOOK" "$HOOK_PATH"; then
    rm -f "$TMP_HOOK"
    echo "✅ $HOOK_PATH is already installed."
    exit 0
  fi

  if [[ "$FORCE" != "true" ]]; then
    rm -f "$TMP_HOOK"
    echo "Refusing to overwrite existing $HOOK_PATH (different content)." >&2
    echo "Re-run with: ./scripts/install-hooks.sh --force" >&2
    exit 1
  fi

  backup="${HOOK_PATH}.bak.$(date +%Y%m%d%H%M%S)"
  cp "$HOOK_PATH" "$backup"
  echo "Backed up existing hook to $backup"
fi

mkdir -p "$(dirname "$HOOK_PATH")"
mv "$TMP_HOOK" "$HOOK_PATH"
chmod +x "$HOOK_PATH"
echo "✅ Installed $HOOK_PATH"
