# Homelab Platform

**Goal:** Build a shared tooling repository (`homelab-platform`) that provides safety evals and reusable CI workflows.

## Evals
- `compose-validate.sh`: Syntax check and standard patterns for Docker Compose.
- `destructive-op-check.sh`: Scan diffs for dangerous patterns.

## Using Reusable Workflows

In your consuming project's `.github/workflows/ci.yml`, reference platform workflows by full commit SHA:

```yaml
jobs:
  safety:
    uses: AlbertvD/homelab-platform/.github/workflows/safety.yml@<full commit SHA> # vN
    with:
      run_compose_validate: true
    secrets: inherit
```

**Always pin a full commit SHA** (`@<full commit SHA> # vN`), never `@main` or `@latest`. This ensures consuming repos get stable, tested workflows.

## Adding New Evals

To add a new eval script:

1. **Create the script** at `evals/my-new-eval.sh`:
   ```bash
   #!/usr/bin/env bash
   set -euo pipefail

   SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
   source "$SCRIPT_DIR/lib/common.sh"

   # Your eval logic here
   echo "✓ Eval passed"
   ```

2. **Use the `eval_fail` helper** for errors:
   ```bash
   # In lib/common.sh, use:
   eval_fail "my-new-eval" "error message"
   ```

3. **Test locally**:
   ```bash
   bash evals/my-new-eval.sh
   ```
