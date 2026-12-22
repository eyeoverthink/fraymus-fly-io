#!/bin/bash
# Runs inside the container as the dev user. The token file is deleted before exit.
set -euo pipefail

if [ -f /tmp/sync-env ]; then
  set -a
  # shellcheck disable=SC1091
  . /tmp/sync-env
  set +a
fi

token_file="${GH_TOKEN_FILE:-/tmp/gh-token}"
: "${REPO_URL:?REPO_URL is required}"
: "${PROJECT_ROOT:?PROJECT_ROOT is required}"
ref="${REPO_REF:-main}"

if [ ! -s "$token_file" ]; then
  echo "GitHub token file is missing inside the container." >&2
  exit 1
fi

umask 077
askpass="$(mktemp)"
cleanup() {
  rm -f "$askpass" "$token_file"
}
trap cleanup EXIT

token_value="$(cat "$token_file")"
export GH_TOKEN="$token_value"
cat > "$askpass" << 'EOF'
#!/bin/sh
case "$1" in
  *Username*) printf '%s\n' 'x-access-token' ;;
  *) printf '%s\n' "$GH_TOKEN" ;;
esac
EOF
chmod 700 "$askpass"
export GIT_ASKPASS="$askpass"
export GIT_TERMINAL_PROMPT=0

mkdir -p "$(dirname "$PROJECT_ROOT")"
if [ ! -d "$PROJECT_ROOT/.git" ]; then
  git clone "$REPO_URL" "$PROJECT_ROOT"
fi
cd "$PROJECT_ROOT"
git remote set-url origin "$REPO_URL"
git fetch origin "$ref"
if printf '%s' "$ref" | grep -Eq '^[0-9a-fA-F]{7,40}$'; then
  git checkout --detach FETCH_HEAD
else
  git checkout -B "$ref" FETCH_HEAD
fi

# gh refuses to store credentials while GH_TOKEN is set, and the doctor needs stored credentials.
unset GH_TOKEN
printf '%s' "$token_value" | gh auth login --hostname github.com --with-token
gh auth setup-git
unset token_value
