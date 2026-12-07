#!/usr/bin/env bash
# Deploy pmdmini.celeste.gg through the repository's existing Pages workflow.
#
#   tools/deploy.sh             # dispatch and wait for the Pages deployment
#   tools/deploy.sh --dry-run   # check the target and show what would run
#
# Commit and push to the default branch first. GitHub Actions builds the WASM
# bundle from that pushed commit, then publishes it to GitHub Pages.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

WORKFLOW=pages.yml
SITE_URL=${SITE_URL:-https://pmdmini.celeste.gg}
REPO_OVERRIDE=${GH_REPO:-}
REF_OVERRIDE=${DEPLOY_REF:-}
DRY_RUN=0

usage() {
    cat <<'EOF'
Usage: tools/deploy.sh [--dry-run]

Dispatch the repository's Pages workflow for the default branch and wait for
the deployment to finish. Commit and push first; GitHub Actions builds the
WASM bundle from the pushed commit.

Set GH_REPO=owner/repo or DEPLOY_REF=branch to override the defaults.
EOF
}

die() {
    printf 'deploy: %s\n' "$*" >&2
    exit 1
}

while (($#)); do
    case $1 in
        --dry-run) DRY_RUN=1 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done

command -v git >/dev/null || die 'git is required'
command -v gh >/dev/null || die 'GitHub CLI (gh) is required'
gh auth status --hostname github.com >/dev/null 2>&1 || die 'run gh auth login first'

repo_info=$(gh repo view --json nameWithOwner,defaultBranchRef --jq '[.nameWithOwner, .defaultBranchRef.name] | @tsv') || \
    die 'cannot identify the GitHub repository or its default branch'
IFS=$'\t' read -r default_repo default_ref <<< "$repo_info"
REPO=${REPO_OVERRIDE:-$default_repo}
REF=${REF_OVERRIDE:-$default_ref}
[[ -n $REPO && -n $REF ]] || die 'GitHub repository and default branch are required'

git remote get-url origin >/dev/null 2>&1 || die 'git remote origin is required'
branch=$(git branch --show-current)
[[ $branch == "$REF" ]] || die "checkout must be on $REF (currently ${branch:-detached})"

if [[ -n $(git status --porcelain) ]]; then
    die 'working tree is not clean; commit and push the changes before deploying'
fi

local_sha=$(git rev-parse HEAD)
remote_sha=$(git ls-remote --heads origin "refs/heads/$REF" | awk 'NR == 1 { print $1 }')
[[ -n $remote_sha ]] || die "origin has no $REF branch"
[[ $local_sha == "$remote_sha" ]] || \
    die "HEAD is not pushed to origin/$REF; push it before deploying"

run_name="deploy-$(date -u '+%Y%m%dT%H%M%SZ')-$$"
printf 'Pages target: %s\nRepository:   %s\nBranch:       %s (%s)\n' \
    "$SITE_URL" "$REPO" "$REF" "${local_sha:0:12}"

if ((DRY_RUN)); then
    printf 'Would dispatch %s with name=%s\n' "$WORKFLOW" "$run_name"
    exit 0
fi

gh workflow run "$WORKFLOW" --repo "$REPO" --ref "$REF" --field "name=$run_name"

run_id=
for _ in {1..30}; do
    run_id=$(gh run list \
        --repo "$REPO" \
        --workflow "$WORKFLOW" \
        --branch "$REF" \
        --event workflow_dispatch \
        --limit 20 \
        --json databaseId,displayTitle \
        --jq ".[] | select(.displayTitle == \"Publish Pages · $run_name\") | .databaseId" \
        | head -n 1)
    [[ -n $run_id ]] && break
    sleep 1
done

[[ -n $run_id ]] || die "workflow was dispatched, but its run ID was not found; see https://github.com/$REPO/actions/workflows/$WORKFLOW"
run_url=$(gh run view "$run_id" --repo "$REPO" --json url --jq .url)
printf 'Following deployment: %s\n' "$run_url"

if gh run watch "$run_id" --repo "$REPO" --exit-status; then
    printf 'Deployment succeeded: %s\n' "$SITE_URL"
else
    printf 'Deployment failed: %s\n' "$run_url" >&2
    exit 1
fi
