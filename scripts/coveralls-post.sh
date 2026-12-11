#!/usr/bin/env bash
# Posts cover/excoveralls.json (from `make tests`) to coveralls.io without rerunning tests.
#
# Env: COVERALLS_REPO_TOKEN (required), COVERALLS_SHA, COVERALLS_BRANCH,
# COVERALLS_SERVICE_NAME (default "local"), COVERALLS_DRY_RUN=1 prints the payload summary.
set -euo pipefail

report="${COVERALLS_REPORT:-cover/excoveralls.json}"
sha="${COVERALLS_SHA:-$(git rev-parse HEAD)}"
branch="${COVERALLS_BRANCH:-$(git rev-parse --abbrev-ref HEAD)}"
service="${COVERALLS_SERVICE_NAME:-local}"

[ -f "$report" ] || { echo "Missing $report; run 'make tests' first." >&2; exit 1; }

# Local reports must describe the commit they're posted for.
if [ -z "${COVERALLS_SHA:-}" ] && [ -n "$(git status --porcelain)" ]; then
  echo "Working tree is dirty; commit or stash so coverage matches $sha." >&2
  exit 1
fi

if [ -z "${COVERALLS_DRY_RUN:-}" ] && [ -z "${COVERALLS_REPO_TOKEN:-}" ]; then
  echo "COVERALLS_REPO_TOKEN is not set." >&2
  exit 1
fi

payload="$(mktemp)"
trap 'rm -f "$payload"' EXIT

git_field() { git log -1 --format="$1" "$sha"; }

jq \
  --arg token "${COVERALLS_REPO_TOKEN:-}" \
  --arg service "$service" \
  --arg sha "$sha" \
  --arg branch "$branch" \
  --arg author_name "$(git_field %an)" \
  --arg author_email "$(git_field %ae)" \
  --arg committer_name "$(git_field %cn)" \
  --arg committer_email "$(git_field %ce)" \
  --arg message "$(git_field %s)" \
  '{
    repo_token: $token,
    service_name: $service,
    commit_sha: $sha,
    git: {
      branch: $branch,
      head: {
        id: $sha,
        author_name: $author_name,
        author_email: $author_email,
        committer_name: $committer_name,
        committer_email: $committer_email,
        message: $message
      }
    },
    source_files: .source_files
  }' "$report" > "$payload"

if [ -n "${COVERALLS_DRY_RUN:-}" ]; then
  jq '{service_name, commit_sha, git, source_files: (.source_files | length)}' "$payload"
  exit 0
fi

curl --fail-with-body --silent --show-error \
  -F "json_file=@${payload};type=application/json" \
  https://coveralls.io/api/v1/jobs
echo
