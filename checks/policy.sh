#!/usr/bin/env bash
# Policy source for the gate and for checks/run.sh: which commit's platform.config.json, .gitleaksignore and
# platform-old-cases/ the checks obey. A branch can therefore not weaken its own checks.
#
# Usage: checks/policy.sh <repo-dir> [--event-file <event.json>] [--policy-ref <ref>]
# Prints "<policy-sha> <policy-dir>" on stdout (the dir is a fresh temp dir the caller removes) and a
# "policy: ..." line on stderr. Exit 0, or 2 (could not decide: never a guess).
#
# Events and their policy (one place, used by gate.yml and run.sh alike):
#   push to refs/heads/<default branch>            -> the pushed sha
#   pull_request whose base.ref is the default     -> base.sha
#   manual start (workflow_dispatch) on the default branch, at its present tip -> that commit
#   local run (no --event-file)                    -> the default branch's tip (origin/<default>)
# With --event-file every other event is refused (exit 2): another branch or base, pull_request_target, a schedule.
# A manual start must have GITHUB_EVENT_NAME=workflow_dispatch and GITHUB_REF=refs/heads/<default>, and the checked-out
# commit, GITHUB_SHA and origin/<default> must be one commit (the tip when this job checked out: gate.yml's ref).
# In CI the checked-out commit must be GITHUB_SHA on every event: the checks judge the files of this run.
# The default branch comes from the event's repository.default_branch in CI and from origin/HEAD locally.
# --policy-ref <ref> overrides everything, locally only (refused when GITHUB_ACTIONS=true).
# Only the three policy paths are extracted (git archive); a path missing at that commit is absent.
set -u
source "$(dirname "$0")/lib/common.sh"
REPO_ARG=""; EVENT=""; REF=""
while [ $# -gt 0 ]; do
  case "$1" in
    --event-file) [ $# -ge 2 ] || check_stop "--event-file needs a file"; EVENT="$2"; shift 2 ;;
    --policy-ref) [ $# -ge 2 ] || check_stop "--policy-ref needs a ref"; REF="$2"; shift 2 ;;
    --*) check_stop "unknown option: $1" ;;
    *) [ -z "$REPO_ARG" ] || check_stop "unexpected argument: $1"; REPO_ARG="$1"; shift ;;
  esac
done
[ -n "$REPO_ARG" ] && [ -d "$REPO_ARG" ] || check_stop "usage: policy.sh <repo-dir> [--event-file <json>] [--policy-ref <ref>]"
REPO="$(cd "$REPO_ARG" && pwd)"
git_() { clean_env git -C "$REPO" "$@"; }
git_ rev-parse --is-inside-work-tree >/dev/null 2>&1 || check_stop "$REPO is not a git work tree"
IN_CI=false; [ "${GITHUB_ACTIONS:-}" = "true" ] && IN_CI=true

hex40() { case "$1" in *[!0-9a-f]*|"") return 1 ;; esac; [ "${#1}" -eq 40 ]; }
valid_branch() { case "$1" in ""|-*|*..*|*[!A-Za-z0-9._/-]*) return 1 ;; esac; return 0; }

SHA=""; WHY=""; MANUAL=false
if [ -n "$REF" ]; then
  $IN_CI && check_stop "--policy-ref is only for local runs; the gate takes the policy from the event"
  case "$REF" in -*) check_stop "bad --policy-ref: $REF" ;; esac
  SHA=$(git_ rev-parse --verify -q "$REF^{commit}") || check_stop "--policy-ref $REF is not a commit in this repo"
  WHY="--policy-ref $REF"
else
  DEFAULT=""; KIND="other"; PUSHED=""; PUSHREF=""; BASEREF=""; BASESHA=""
  if [ -n "$EVENT" ]; then
    [ -r "$EVENT" ] || check_stop "cannot read event file $EVENT"
    PARSED=$(python3 -I -c '
import json, sys
def no_dups(pairs):
    d = {}
    for k, v in pairs:
        if k in d: raise ValueError("duplicate key " + k)
        d[k] = v
    return d
try: e = json.load(open(sys.argv[1]), object_pairs_hook=no_dups)
except (ValueError, OSError) as x: print("ERR\x1f" + str(x)); sys.exit(0)
def s(v): return v if isinstance(v, str) else ""
if not isinstance(e, dict): print("ERR\x1fevent is not an object"); sys.exit(0)
repo = e.get("repository") if isinstance(e.get("repository"), dict) else {}
pr = e.get("pull_request") if isinstance(e.get("pull_request"), dict) else None
base = pr.get("base") if pr and isinstance(pr.get("base"), dict) else {}
kind = "pr" if pr is not None else ("push" if "after" in e and "ref" in e else "other")
print("\x1f".join(["OK", kind, s(repo.get("default_branch")), s(e.get("ref")), s(e.get("after")), s(base.get("ref")), s(base.get("sha"))]))
' "$EVENT") || check_stop "cannot parse the event file"
    # unit separator, not tab: read collapses a run of whitespace IFS characters, which would shift the fields
    # when ref and after are empty (every pull_request event), so base.sha would be lost
    IFS=$'\x1f' read -r ST KIND DEFAULT PUSHREF PUSHED BASEREF BASESHA <<<"$PARSED"
    [ "$ST" = "OK" ] || check_stop "event file is not usable: ${KIND:-unknown}"
    if [ -n "${GITHUB_EVENT_NAME:-}" ]; then
      case "$GITHUB_EVENT_NAME" in
        push) want="push" ;; pull_request) want="pr" ;; workflow_dispatch) want="other" ;;
        *) check_stop "the gate runs on pull_request, push and workflow_dispatch only, not on this event" ;;
      esac
      [ "$KIND" = "$want" ] || check_stop "event file looks like a '$KIND' event but GITHUB_EVENT_NAME is '$GITHUB_EVENT_NAME'"
    fi
    [ -n "$DEFAULT" ] || check_stop "the event has no repository.default_branch: cannot tell the default branch (never guessed)"
  else
    $IN_CI && check_stop "in CI the policy needs --event-file (the default branch comes from the event, never from origin/HEAD)"
    DEFAULT=$(git_ symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true); DEFAULT="${DEFAULT#origin/}"
    [ -n "$DEFAULT" ] || check_stop "cannot tell the default branch: origin/HEAD is not set (run: git remote set-head origin -a) (never guessed)"
  fi
  valid_branch "$DEFAULT" || check_stop "unusable default branch name: $DEFAULT"
  ACCEPTS="the gate runs on a pull request into $DEFAULT, a push to $DEFAULT, or a manual start on $DEFAULT at its newest commit"
  if [ -n "$EVENT" ]; then
    case "$KIND" in
      push) [ "$PUSHREF" = "refs/heads/$DEFAULT" ] || check_stop "$ACCEPTS; this is a push to another ref"
            hex40 "$PUSHED" && [ "$PUSHED" != "0000000000000000000000000000000000000000" ] || check_stop "push event without a usable 'after' sha"
            SHA="$PUSHED"; WHY="push to $DEFAULT" ;;
      pr)   [ "$BASEREF" = "$DEFAULT" ] || check_stop "$ACCEPTS; this pull request is into another branch"
            hex40 "$BASESHA" || check_stop "pull_request event without a usable base.sha"
            SHA="$BASESHA"; WHY="pull request into $DEFAULT: its base" ;;
      *)    [ "${GITHUB_EVENT_NAME:-}" = workflow_dispatch ] || check_stop "$ACCEPTS; this is another event"
            [ "${GITHUB_REF:-}" = "refs/heads/$DEFAULT" ] || check_stop "$ACCEPTS; this manual start is not on $DEFAULT"
            MANUAL=true ;;
    esac
  fi
  if [ -z "$SHA" ]; then
    TIPREF="refs/remotes/origin/$DEFAULT"
    if ! git_ rev-parse --verify -q "$TIPREF^{commit}" >/dev/null; then
      git_ remote get-url origin >/dev/null 2>&1 && git_ fetch -q --no-tags origin "+refs/heads/$DEFAULT:$TIPREF" 2>/dev/null || true
    fi
    SHA=$(git_ rev-parse --verify -q "$TIPREF^{commit}") || check_stop "the tip of the default branch ($DEFAULT) is not available (fetch it: git fetch origin $DEFAULT)"
    WHY="default branch tip: local run"
    if $MANUAL; then
      HEAD_SHA=$(git_ rev-parse --verify -q "HEAD^{commit}")
      [ "$HEAD_SHA" = "$SHA" ] && [ "${GITHUB_SHA:-}" = "$SHA" ] || check_stop "$ACCEPTS; the commit of this run is not the newest one on $DEFAULT (start a new run; Re-run keeps the old commit)"
      WHY="manual start on $DEFAULT: its tip"
    fi
  fi
fi
if $IN_CI && [ "$(git_ rev-parse --verify -q "HEAD^{commit}")" != "${GITHUB_SHA:-}" ]; then
  check_stop "the gate does not run on other files than the run's: the checked-out commit is not GITHUB_SHA"
fi
hex40 "$SHA" && git_ cat-file -e "$SHA^{commit}" 2>/dev/null || check_stop "policy commit $SHA is not in this repo"

WORK="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
DIR=$(mktemp -d "$WORK/policy.XXXXXX") || check_stop "cannot create a temp dir"
for p in platform.config.json .gitleaksignore platform-old-cases; do
  if [ -n "$(git_ ls-tree --name-only "$SHA" -- "$p")" ]; then
    git_ archive "$SHA" -- "$p" | tar -x -f - -C "$DIR" || { rm -rf "$DIR"; check_stop "cannot extract $p from $SHA"; }
  fi
done
if [ -n "$(find "$DIR" -type l 2>/dev/null | head -1)" ]; then
  rm -rf "$DIR"; check_stop "a policy file at $SHA is a symlink (it could point at anything); make it a regular file"
fi

FETCHED=""
if ! $IN_CI; then
  FH=$(git_ rev-parse --path-format=absolute --git-path FETCH_HEAD 2>/dev/null || true)
  if [ -n "$FH" ] && [ -f "$FH" ]; then FETCHED="; origin last fetched $(python3 -I -c 'import os,sys,time;print(time.strftime("%Y-%m-%d %H:%M",time.localtime(os.path.getmtime(sys.argv[1]))))' "$FH")"
  else FETCHED="; origin last fetched: never (no fetch recorded in this clone)"; fi
fi
echo "policy: $SHA ($WHY)$FETCHED" >&2
echo "$SHA $DIR"
