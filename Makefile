.PHONY: eval eval-compose eval-destructive test-platform help

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | awk 'BEGIN {FS = ":.*?## "}; {printf "\033[36m%-20s\033[0m %s\n", $$1, $$2}'

eval: eval-compose eval-destructive ## Run all evals

eval-compose: ## Validate docker-compose files
	@bash evals/compose-validate.sh

eval-destructive: ## Check for destructive operations in diffs
	@bash evals/destructive-op-check.sh

test-platform: ## Run self-tests for eval scripts and workflows
	@k=$$(df -Pk "$${TMPDIR:-/tmp}" 2>/dev/null | awk 'NR==2 {print $$4}'); [ "$${k:-0}" -ge 2097152 ] || { echo "test-platform: needs 2 GB free in $${TMPDIR:-/tmp}, found $${k:-unknown} KB free. Run: TMPDIR=<short folder on disk> make test-platform" >&2; exit 1; }
	@bash tests/platform/test-evals.sh
	@python3 tests/platform/check-workflow-versions.py
	@bash tests/platform/test-semgrep-scan.sh
	@bash tests/platform/test-tools.sh
	@bash tests/platform/test-checks.sh
	@bash tests/platform/test-git-attrs.sh
	@bash tests/platform/test-controls.sh
	@bash tests/platform/test-dberrors.sh
	@bash tests/platform/test-access.sh
	@bash tests/platform/test-gate-local.sh
	@bash tests/platform/test-gate-ci.sh
	@python3 tests/platform/test-gate-workflow.py
	@python3 tests/platform/test-safety-workflow.py
	@bash tests/platform/test-rules.sh
	@python3 tests/platform/test-rules-claims.py
	@bash tests/platform/test-worktree.sh
	@bash tests/platform/test-lessons-check.sh
