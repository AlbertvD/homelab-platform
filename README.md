# Homelab Platform

**Goal:** Build a shared tooling repository (`homelab-platform`) that provides safety evals and reusable CI workflows.

## PLATFORM_TOKEN Onboarding

**⚠️ CRITICAL:** Use a **fine-grained PAT** (not a classic `repo`-scope PAT). Classic PATs grant access to all repositories you own — if compromised, an attacker gains write access to every homelab project. Fine-grained PATs limit blast radius to this repository only.

### Setup
1. Create a **fine-grained GitHub PAT** at https://github.com/settings/tokens?type=beta
   - **Name:** `homelab-platform-read`
   - **Description:** "Read-only access to homelab-platform"
   - **Resource owner:** Personal account
   - **Repository access:** Only `AlbertvD/homelab-platform`
   - **Permissions:** Repository permissions → `contents:read` only
   - **Expiration:** 90 days (set calendar reminder to rotate)

2. Add as `PLATFORM_TOKEN` secret in your consuming repo's GitHub settings

3. **Never commit `PLATFORM_TOKEN` to Git.** If exposed, delete it immediately and regenerate.

### Key Rotation
Every 90 days (or after rotation reminder), generate a new PAT:
1. Create new fine-grained PAT with same settings above
2. Update `PLATFORM_TOKEN` secret in consuming repo
3. Delete old PAT from GitHub settings
4. If you lose track: visit https://github.com/settings/tokens to see all active PATs and expiry dates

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
