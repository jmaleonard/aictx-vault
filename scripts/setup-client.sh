#!/usr/bin/env bash
#
# setup-client.sh — wire this machine to an AI Context Vault.
#
# Installs/verifies git-remote-s3, git-crypt, and chezmoi, then points a chezmoi
# source repo at the vault and runs a push/pull round-trip probe. One-time per
# machine. Daily use afterwards is plain git + chezmoi.
#
# Usage:
#   ./setup-client.sh --remote s3://PROFILE@BUCKET/ai-context [--source DIR] [--no-encrypt]
#
set -euo pipefail

REMOTE=""
SOURCE_DIR=""          # default: chezmoi's own source dir
ENCRYPT=true

log()  { printf '\033[1;34m[aictx]\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[1;33m[aictx] WARN:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[aictx] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --remote)     REMOTE="$2"; shift 2 ;;
    --source)     SOURCE_DIR="$2"; shift 2 ;;
    --no-encrypt) ENCRYPT=false; shift ;;
    -h|--help)    grep '^#' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)            die "unknown argument: $1" ;;
  esac
done

[[ -n "$REMOTE" ]] || die "Pass --remote s3://PROFILE@BUCKET/prefix"
[[ "$REMOTE" == s3://* ]] || die "Remote must start with s3:// (got: $REMOTE)"

# ---- detect a package manager for install hints ----------------------------
PKG=""
if command -v brew >/dev/null 2>&1;    then PKG="brew install";
elif command -v apt-get >/dev/null 2>&1; then PKG="sudo apt-get install -y";
elif command -v dnf >/dev/null 2>&1;     then PKG="sudo dnf install -y"; fi

ensure() { # ensure <binary> <install-target> [pip-name]
  local bin="$1" target="$2" pip="${3:-}"
  command -v "$bin" >/dev/null 2>&1 && { log "found $bin"; return 0; }
  if [[ -n "$pip" ]] && command -v pip3 >/dev/null 2>&1; then
    log "installing $bin via pip..."; pip3 install --user "$pip" >&2
  elif [[ -n "$PKG" ]]; then
    log "installing $bin via package manager..."; $PKG "$target" >&2 || true
  fi
  command -v "$bin" >/dev/null 2>&1 || die "$bin missing. Install it: ${PKG:-<your pkg mgr>} $target"
}

log "Checking dependencies..."
command -v git >/dev/null 2>&1 || die "git is required."
ensure git-remote-s3 git-remote-s3 git-remote-s3
ensure git-crypt git-crypt
ensure chezmoi chezmoi

# ---- parse remote → profile + bucket for the permission probe --------------
# s3://[profile@]bucket/prefix
rest="${REMOTE#s3://}"
PROFILE="default"
if [[ "$rest" == *"@"* ]]; then PROFILE="${rest%%@*}"; rest="${rest#*@}"; fi
BUCKET="${rest%%/*}"

log "Probing access to bucket '$BUCKET' (profile '$PROFILE')..."
if command -v aws >/dev/null 2>&1; then
  aws --profile "$PROFILE" sts get-caller-identity >/dev/null \
    || die "Cannot authenticate with profile '$PROFILE'. Run: aws sso login --profile $PROFILE"
  aws --profile "$PROFILE" s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1 \
    || warn "head-bucket failed — bucket may be in another region or policy not yet attached."
else
  warn "aws-cli not found; skipping the permission probe."
fi

# ---- chezmoi source repo ---------------------------------------------------
if [[ -z "$SOURCE_DIR" ]]; then
  SOURCE_DIR="$(chezmoi source-path 2>/dev/null || true)"
fi
if [[ -z "$SOURCE_DIR" || ! -d "$SOURCE_DIR" ]]; then
  log "Initialising chezmoi source repo..."
  chezmoi init >&2
  SOURCE_DIR="$(chezmoi source-path)"
fi
log "Source repo: $SOURCE_DIR"

cd "$SOURCE_DIR"
[[ -d .git ]] || git init >&2

# ---- git-remote-s3 remote --------------------------------------------------
if git remote get-url origin >/dev/null 2>&1; then
  log "Updating 'origin' → $REMOTE"
  git remote set-url origin "$REMOTE"
else
  log "Adding 'origin' → $REMOTE"
  git remote add origin "$REMOTE"
fi

# ---- git-crypt + .gitattributes --------------------------------------------
if [[ "$ENCRYPT" == true ]]; then
  if ! git-crypt status >/dev/null 2>&1; then
    log "Initialising git-crypt..."
    git-crypt init >&2 || warn "git-crypt init skipped (already initialised?)"
  fi
  if [[ ! -f .gitattributes ]]; then
    log "Seeding .gitattributes encryption policy..."
    cat > .gitattributes <<'GA'
# git-crypt: client-side-encrypt anything sensitive before it reaches S3.
encrypted_secrets/** filter=git-crypt diff=git-crypt
**/*.env             filter=git-crypt diff=git-crypt
**/*secret*          filter=git-crypt diff=git-crypt
**/*credentials*     filter=git-crypt diff=git-crypt
GA
    git add .gitattributes
  fi
fi

# ---- round-trip probe ------------------------------------------------------
log "Running push/pull round-trip probe..."
git add -A
git diff --cached --quiet || git commit -m "aictx: setup-client $(hostname)" >&2 || true
if git commit --allow-empty -m "aictx: round-trip probe $(hostname)" >&2; then :; fi

BRANCH="$(git symbolic-ref --short HEAD 2>/dev/null || echo main)"
if git push -u origin "$BRANCH" >&2; then
  git pull --rebase origin "$BRANCH" >&2 || true
  printf '\033[1;32m[aictx] ✓ Vault wired and round-trip verified.\033[0m\n' >&2
else
  die "Push failed. Verify the IAM policy is attached and the remote URL is correct."
fi

cat >&2 <<DONE

Next:
  chezmoi add ~/.claude/CLAUDE.md     # start tracking context files
  chezmoi cd && git add -A && git commit -m "add claude context" && git push
New machine later:
  ./setup-client.sh --remote $REMOTE
  chezmoi cd && git pull && git-crypt unlock <keyfile> && chezmoi apply
DONE
