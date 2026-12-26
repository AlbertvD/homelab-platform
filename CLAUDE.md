# Homelab Platform: CLAUDE.md

Also read at the start of every session: @AGENTS.md

## Project Purpose
This is a standalone repository providing shared CI/CD workflows and safety evaluations for all homelab projects.

## Core Mandates
- **Pinned releases**: app repos pin a released commit by its full SHA (`@<sha> # vN`). A shared workflow takes its scripts from that same commit, never from `main`.
- **Public repo**: anyone can read it, and callers need no token to use it. No private app details, hostnames or secrets in committed files; those go in the ignored `docs/private/`.
- **Fail loudly**: a check never fails silently. Gate checks (`checks/`) exit 0 passed, 1 violation, 2 could not check; the older evals use `eval_fail` from `evals/lib/common.sh`.

## Implementation Principles
1. **Version Stamps**: Always write `.platform-version` files during installation.
2. **OpenBrain**: the platform's checks do not read or write OpenBrain.
