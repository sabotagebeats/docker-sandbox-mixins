# Docker Sandbox Language & Build Mixins (Kit v3)

Composable [Docker Sandboxes](https://docker.com) (`sbx` v0.45+) tool mixins that add clean, isolated Python, Node.js, and C/C++ build toolchains onto any v3 agent workload (`opencode`, `claude`, `codex`, `hermes`) without hitting Debian PEP 668 `externally-managed-environment` errors.

## Available Mixins

| Mixin | What It Provides | Runtime Args |
| :--- | :--- | :--- |
| **`uv-python-mixin`** | Standalone CPython (with `ensurepip`) + `uv` in `/usr/local/bin` | `python_version` (default: `3.12`) |
| **`node-mixin`** | Standalone `node`, `npm`, `npx`, `corepack` via `fnm` | `node_version` (default: `22`) |
| **`build-tools-mixin`** | `gcc`, `g++`, `make`, `cmake`, `pkg-config`, `libpq-dev`, `libssl-dev`, `libffi-dev` | None |

## Usage

### Stack Python + Node on OpenCode
```bash
sbx run opencode \
  --kit docker.io/sabotagebeats/uv-python-mixin:latest \
  --kit docker.io/sabotagebeats/node-mixin:latest
```

### Add Native C/C++ Compilers (for `psycopg2`, `node-gyp`, etc.)
```bash
sbx run opencode \
  --kit docker.io/sabotagebeats/uv-python-mixin:latest \
  --kit docker.io/sabotagebeats/build-tools-mixin:latest
```

### Override Python or Node Versions at Startup
```bash
sbx run opencode \
  --kit docker.io/sabotagebeats/uv-python-mixin:latest \
  --kit-arg uv-python-mixin.python_version=3.13 \
  --kit docker.io/sabotagebeats/node-mixin:latest \
  --kit-arg node-mixin.node_version=24
```

## Local Testing & Development

Install the Git `pre-push` hook once so every `git push` builds and smoke-tests all mixins locally before triggering CI:

```bash
chmod +x scripts/install-hooks.sh && ./scripts/install-hooks.sh
```

Run the test suite manually anytime (add `--with-sbx` to also test inside live `sbx` microVMs):

```bash
./scripts/test-mixins.sh
./scripts/test-mixins.sh --with-sbx
```