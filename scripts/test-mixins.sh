#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: ./scripts/test-mixins.sh [--with-sbx] [--mixin <name> ...]

Options:
  --with-sbx        Also run a live sbx microVM smoke test (requires sbx).
  --mixin <name>    Test only the named mixin directory (repeatable).
  -h, --help        Show this help.

Environment:
  REQUIRE_PYYAML=1  Fail if PyYAML is not installed for YAML parse validation (default: 0).
  KEEP_IMAGES=1     Keep local test images after run (default: 0).
USAGE
}

MIXINS=()
WITH_SBX=false
REQUIRE_PYYAML="${REQUIRE_PYYAML:-0}"
KEEP_IMAGES="${KEEP_IMAGES:-0}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --with-sbx)
      WITH_SBX=true
      shift
      ;;
    --mixin)
      [[ $# -ge 2 ]] || { echo "Missing value for --mixin" >&2; exit 2; }
      MIXINS+=("$2")
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ ${#MIXINS[@]} -eq 0 ]]; then
  for dir in *-mixin; do
    if [[ -d "$dir" && -f "${dir}/${dir}.yaml" ]]; then
      MIXINS+=("$dir")
    fi
  done
fi

if [[ ${#MIXINS[@]} -eq 0 ]]; then
  echo "No *-mixin directories found." >&2
  exit 1
fi

for mixin in "${MIXINS[@]}"; do
  [[ -d "$mixin" ]] || { echo "Mixin directory not found: $mixin" >&2; exit 1; }
  [[ -f "${mixin}/${mixin}.yaml" ]] || { echo "Missing mixin YAML: ${mixin}/${mixin}.yaml" >&2; exit 1; }
done

SANDBOX_NAME=""
OCI_TMP_DIR="$(mktemp -d)"

cleanup() {
  local status=$?
  if [[ -n "$SANDBOX_NAME" ]] && command -v sbx >/dev/null 2>&1; then
    sbx rm -f "$SANDBOX_NAME" >/dev/null 2>&1 || true
  fi
  rm -rf "$OCI_TMP_DIR" >/dev/null 2>&1 || true
  if [[ "$KEEP_IMAGES" != "1" ]] && command -v docker >/dev/null 2>&1; then
    for mixin in "${MIXINS[@]}"; do
      docker rmi -f "test/${mixin}:local" >/dev/null 2>&1 || true
    done
  fi
  exit "$status"
}
trap cleanup EXIT

echo "==> Discovered ${#MIXINS[@]} mixin(s): ${MIXINS[*]}"

echo "==> 1. Validating YAML syntax and mixin contract..."

# Basic contract checks (shell-only, no Python dependency).
for mixin in "${MIXINS[@]}"; do
  path="${mixin}/${mixin}.yaml"
  grep -q '^schemaVersion:' "$path" || { echo "Missing schemaVersion in $path" >&2; exit 1; }
  grep -q '^kind: mixin' "$path" || { echo "Missing/invalid kind in $path" >&2; exit 1; }
  grep -q '^displayName:' "$path" || { echo "Missing displayName in $path" >&2; exit 1; }
  grep -q '^description:' "$path" || { echo "Missing description in $path" >&2; exit 1; }
  grep -q '^capabilities:' "$path" || { echo "Missing capabilities in $path" >&2; exit 1; }
  grep -q 'com.docker.sandbox/network-policy@1' "$path" || { echo "Missing network-policy capability in $path" >&2; exit 1; }
  grep -q 'com.docker.sandbox/lifecycle@1' "$path" || { echo "Missing lifecycle capability in $path" >&2; exit 1; }
  grep -q 'com.docker.sandbox/agent-context@1' "$path" || { echo "Missing agent-context capability in $path" >&2; exit 1; }
  # Common footgun: unguarded shell vars in startup commands.
  if grep -qE '^[[:space:]]+command:[[:space:]]*\|' "$path"; then
    grep -q 'set -eu' "$path" || echo "  - warning: $path lifecycle command does not set 'set -eu'"
  fi
  echo "  - contract checks passed for $path"
done

# Optional YAML parse validation (PyYAML).
if command -v python3 >/dev/null 2>&1; then
  MIXIN_LIST="${MIXINS[*]}" REQUIRE_PYYAML="$REQUIRE_PYYAML" python3 - <<'PY'
import glob
import os
import sys

require_pyyaml = os.environ.get("REQUIRE_PYYAML", "0") == "1"
try:
    import yaml
except ImportError:
    msg = "PyYAML not installed; skipping YAML parse validation."
    if require_pyyaml:
        print(msg, file=sys.stderr)
        print("Install with: python3 -m pip install pyyaml", file=sys.stderr)
        sys.exit(1)
    print(msg)
    raise SystemExit(0)

for path in sorted(glob.glob("*/*.yaml") + glob.glob(".github/workflows/*.yml")):
    with open(path, "r", encoding="utf-8") as fh:
        yaml.safe_load(fh)
    print(f"  - parsed {path}")
PY
else
  if [[ "$REQUIRE_PYYAML" == "1" ]]; then
    echo "python3 is required when REQUIRE_PYYAML=1" >&2
    exit 1
  fi
  echo "  - python3 not found; skipping YAML parse validation (shell contract checks still ran)."
fi

for mixin in "${MIXINS[@]}"; do
  yaml_path="${mixin}/${mixin}.yaml"
  has_build=false
  if grep -q '^build:' "$yaml_path"; then
    has_build=true
  fi

  if [[ "$has_build" == "true" ]]; then
    echo "==> 2. Building ${mixin}..."
    docker buildx build "./${mixin}" \
      -f "./${mixin}/${mixin}.yaml" \
      -t "test/${mixin}:local" \
      --load

    echo "==> 2a. Verifying built image metadata for ${mixin}..."
    docker image inspect "test/${mixin}:local" --format '{{.Id}} {{.Architecture}}' >/dev/null
  else
    echo "==> 2. Skipping image build for ${mixin} (no build: section; lifecycle-only mixin)."
  fi

  echo "==> 2c. Smoke-testing mixin artifact/definition for ${mixin}..."
  if [[ "$has_build" == "true" ]]; then
    # Mixins are scratch-based artifacts (not runnable OS images), so inspect exported filesystem.
    FS_OUT="${OCI_TMP_DIR}/fs-${mixin}"
    rm -rf "$FS_OUT"
    mkdir -p "$FS_OUT"
    docker buildx build "./${mixin}" \
      -f "./${mixin}/${mixin}.yaml" \
      --output "type=local,dest=${FS_OUT}"
  else
    FS_OUT=""
  fi

  case "$mixin" in
    uv-python-mixin)
      test -x "${FS_OUT}/usr/local/bin/uv" || { echo "Missing uv binary in ${mixin}" >&2; exit 1; }
      test -L "${FS_OUT}/usr/local/bin/python3" || test -x "${FS_OUT}/usr/local/bin/python3" || { echo "Missing python3 in ${mixin}" >&2; exit 1; }
      test -L "${FS_OUT}/usr/local/bin/python" || test -x "${FS_OUT}/usr/local/bin/python" || { echo "Missing python symlink in ${mixin}" >&2; exit 1; }
      test -f "${FS_OUT}/etc/profile.d/uv-python.sh" || { echo "Missing uv profile script in ${mixin}" >&2; exit 1; }
      grep -q 'UV_PYTHON_INSTALL_DIR' "${FS_OUT}/etc/profile.d/uv-python.sh"
      echo "  - uv/python files present"
      ;;
    node-mixin)
      test -x "${FS_OUT}/usr/local/bin/fnm" || { echo "Missing fnm binary in ${mixin}" >&2; exit 1; }
      test -L "${FS_OUT}/usr/local/bin/node" || test -x "${FS_OUT}/usr/local/bin/node" || { echo "Missing node in ${mixin}" >&2; exit 1; }
      test -L "${FS_OUT}/usr/local/bin/npm" || test -x "${FS_OUT}/usr/local/bin/npm" || { echo "Missing npm in ${mixin}" >&2; exit 1; }
      test -L "${FS_OUT}/usr/local/bin/npx" || test -x "${FS_OUT}/usr/local/bin/npx" || { echo "Missing npx in ${mixin}" >&2; exit 1; }
      test -L "${FS_OUT}/usr/local/bin/corepack" || test -x "${FS_OUT}/usr/local/bin/corepack" || { echo "Missing corepack in ${mixin}" >&2; exit 1; }
      test -f "${FS_OUT}/etc/profile.d/fnm.sh" || { echo "Missing fnm profile script in ${mixin}" >&2; exit 1; }
      grep -q 'FNM_DIR' "${FS_OUT}/etc/profile.d/fnm.sh"
      echo "  - node/fnm files present"
      ;;
    build-tools-mixin)
      # build-tools-mixin installs packages at startup (by design); no filesystem payload expected.
      test -z "$FS_OUT" || true
      grep -q "apt-get install -y --no-install-recommends" "$yaml_path"
      grep -q "build-essential" "$yaml_path"
      grep -q "libpq-dev" "$yaml_path"
      echo "  - startup-install definition checks passed"
      ;;
    *)
      echo "  - no mixin-specific filesystem smoke test for $mixin (generic checks only)"
      ;;
  esac

  if [[ "$has_build" == "true" ]] && command -v kit-tck >/dev/null 2>&1; then
    echo "==> 2b. Running kit-tck conformance check on ${mixin}..."
    docker buildx build "./${mixin}" \
      -f "./${mixin}/${mixin}.yaml" \
      --output "type=oci,dest=${OCI_TMP_DIR}/${mixin}.tar"
    mkdir -p "${OCI_TMP_DIR}/${mixin}"
    tar -xf "${OCI_TMP_DIR}/${mixin}.tar" -C "${OCI_TMP_DIR}/${mixin}"
    kit-tck validate "${OCI_TMP_DIR}/${mixin}"

  elif [[ "$has_build" != "true" ]]; then
    echo "==> 2b. Skipping kit-tck for ${mixin} (no build section)."
  else
    echo "==> 2b. Skipping kit-tck (not installed). Install kit-tck to enable conformance checks."
  fi
done

if [[ "$WITH_SBX" == "true" ]]; then
  if ! command -v sbx >/dev/null 2>&1; then
    echo "--with-sbx requested but 'sbx' was not found in PATH" >&2
    exit 1
  fi

  echo "==> 3. Live sbx microVM verification..."
  SANDBOX_NAME="ci-smoke-$$"
  # Build kit args from discovered mixins where supported.
  SBX_ARGS=(run shell --name "$SANDBOX_NAME")
  for mixin in "${MIXINS[@]}"; do
    SBX_ARGS+=(--kit "./${mixin}")
  done
  # Exercise version-override wiring for language mixins when present.
  if [[ " ${MIXINS[*]} " == *" uv-python-mixin "* ]]; then
    SBX_ARGS+=(--kit-arg uv-python-mixin.python_version=3.12)
  fi
  if [[ " ${MIXINS[*]} " == *" node-mixin "* ]]; then
    SBX_ARGS+=(--kit-arg node-mixin.node_version=22)
  fi
  SBX_ARGS+=(--detach)

  sbx "${SBX_ARGS[@]}"

  echo "==> 3a. Waiting for sandbox to be ready..."
  ready=0
  for _ in $(seq 1 30); do
    if sbx exec "$SANDBOX_NAME" bash -lc 'true' >/dev/null 2>&1; then
      ready=1
      break
    fi
    sleep 2
  done
  [[ "$ready" == "1" ]] || { echo "Sandbox did not become ready: $SANDBOX_NAME" >&2; exit 1; }

  echo "==> 3b. Running in-sandbox smoke checks..."
  sbx exec "$SANDBOX_NAME" bash -lc '
    set -euo pipefail

    if command -v python3 >/dev/null 2>&1; then
      echo "[python] version"
      python3 --version
      uv --version
      echo "[python] venv + ensurepip sanity"
      rm -rf /tmp/sbx-py-smoke
      python3 -m venv /tmp/sbx-py-smoke
      /tmp/sbx-py-smoke/bin/python -m pip --version
      /tmp/sbx-py-smoke/bin/python -c "import ensurepip, ssl, sqlite3; print(\"python-ok\")"
      echo "[python] uv smoke"
      rm -rf /tmp/sbx-uv-smoke
      uv venv /tmp/sbx-uv-smoke
      /tmp/sbx-uv-smoke/bin/python -c "print(\"uv-ok\")"
    fi

    if command -v node >/dev/null 2>&1; then
      echo "[node] version"
      node --version
      npm --version
      npx --version
      corepack --version
      echo "[node] runtime smoke"
      node -e "console.log(\"node-ok\")"
      npm --version >/dev/null
      npx --yes --version >/dev/null 2>&1 || npx --version >/dev/null
    fi

    if command -v gcc >/dev/null 2>&1; then
      echo "[build-tools] versions"
      gcc --version | head -n 1
      g++ --version | head -n 1
      make --version | head -n 1
      cmake --version | head -n 1
      pkg-config --version
      echo "[build-tools] compile smoke"
      cat > /tmp/sbx_cc_test.c <<'"'"'C'"'"'
      #include <stdio.h>
      int main(void) { puts("ok"); return 0; }
      C
      gcc -o /tmp/sbx_cc_test /tmp/sbx_cc_test.c
      /tmp/sbx_cc_test | grep -q ok
    fi
  '
fi

echo "✅ All ${#MIXINS[@]} mixin(s) passed validation/build checks."
