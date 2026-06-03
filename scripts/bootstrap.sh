#!/usr/bin/env bash
#
# bootstrap.sh — provision the AI Context Vault with pure aws-cli.
#
# Use this when you CANNOT deploy the CloudFormation template (no
# cloudformation:* permissions). It creates the same hardened bucket + KMS key
# as cloudformation/vault.template.json. The IAM managed policy is created if you
# have iam:CreatePolicy; otherwise the policy JSON is printed for an admin to
# attach.
#
# Idempotent: safe to re-run. Existing resources are detected and reused.
#
# Usage:
#   ./bootstrap.sh [--bucket NAME] [--prefix ai-context] [--region us-east-1]
#                  [--profile NAME] [--expire-days 90] [--print-iam]
#
set -euo pipefail

# ---- defaults --------------------------------------------------------------
BUCKET=""
PREFIX="ai-context"
REGION=""
PROFILE=""
EXPIRE_DAYS=90
PRINT_IAM_ONLY=false
KEY_ALIAS="alias/ai-context-vault"
POLICY_NAME="AiContextVaultAccess"

log()  { printf '\033[1;34m[aictx]\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[1;33m[aictx] WARN:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[aictx] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

# ---- args ------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --bucket)      BUCKET="$2"; shift 2 ;;
    --prefix)      PREFIX="$2"; shift 2 ;;
    --region)      REGION="$2"; shift 2 ;;
    --profile)     PROFILE="$2"; shift 2 ;;
    --expire-days) EXPIRE_DAYS="$2"; shift 2 ;;
    --print-iam)   PRINT_IAM_ONLY=true; shift ;;
    -h|--help)     grep '^#' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)             die "unknown argument: $1" ;;
  esac
done

# aws-cli wrapper that injects --profile/--region when set.
aws_() {
  local extra=()
  [[ -n "$PROFILE" ]] && extra+=(--profile "$PROFILE")
  [[ -n "$REGION"  ]] && extra+=(--region "$REGION")
  command aws "${extra[@]}" "$@"
}

command -v aws >/dev/null 2>&1 || die "aws-cli not found. Install it first."

# ---- identity & region -----------------------------------------------------
log "Verifying AWS identity..."
ACCOUNT_ID="$(aws_ sts get-caller-identity --query Account --output text)" \
  || die "Unable to call sts:GetCallerIdentity. Check your credentials."
[[ -z "$REGION" ]] && REGION="$(command aws ${PROFILE:+--profile "$PROFILE"} configure get region || true)"
[[ -z "$REGION" ]] && die "No region. Pass --region or set a default region."
[[ -z "$BUCKET" ]] && BUCKET="aictx-ctx-${ACCOUNT_ID}-${REGION}"
log "Account=$ACCOUNT_ID  Region=$REGION  Bucket=$BUCKET"

# ---- IAM policy document (reused below or printed) -------------------------
iam_policy_json() {
  cat <<JSON
{
  "Version": "2012-10-17",
  "Statement": [
    { "Sid": "ListVaultBucket", "Effect": "Allow",
      "Action": ["s3:ListBucket","s3:GetBucketLocation"],
      "Resource": "arn:aws:s3:::${BUCKET}" },
    { "Sid": "ReadWriteVaultObjects", "Effect": "Allow",
      "Action": ["s3:GetObject","s3:PutObject","s3:DeleteObject"],
      "Resource": "arn:aws:s3:::${BUCKET}/*" },
    { "Sid": "UseVaultKey", "Effect": "Allow",
      "Action": ["kms:Decrypt","kms:GenerateDataKey","kms:DescribeKey"],
      "Resource": "${KEY_ARN:-arn:aws:kms:${REGION}:${ACCOUNT_ID}:alias/ai-context-vault}" }
  ]
}
JSON
}

if [[ "$PRINT_IAM_ONLY" == true ]]; then
  iam_policy_json
  exit 0
fi

# ---- KMS key (idempotent via alias) ----------------------------------------
log "Ensuring KMS key ($KEY_ALIAS)..."
if KEY_ARN="$(aws_ kms describe-key --key-id "$KEY_ALIAS" \
      --query 'KeyMetadata.Arn' --output text 2>/dev/null)"; then
  log "  reusing existing key: $KEY_ARN"
else
  KEY_ID="$(aws_ kms create-key \
      --description 'aictx AI Context Vault encryption key' \
      --query 'KeyMetadata.KeyId' --output text)"
  aws_ kms create-alias --alias-name "$KEY_ALIAS" --target-key-id "$KEY_ID"
  aws_ kms enable-key-rotation --key-id "$KEY_ID"
  KEY_ARN="$(aws_ kms describe-key --key-id "$KEY_ID" \
      --query 'KeyMetadata.Arn' --output text)"
  log "  created key: $KEY_ARN"
fi

# ---- S3 bucket (idempotent) ------------------------------------------------
log "Ensuring bucket ($BUCKET)..."
if aws_ s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  log "  bucket already exists"
else
  if [[ "$REGION" == "us-east-1" ]]; then
    aws_ s3api create-bucket --bucket "$BUCKET"
  else
    aws_ s3api create-bucket --bucket "$BUCKET" \
      --create-bucket-configuration "LocationConstraint=$REGION"
  fi
  log "  bucket created"
fi

log "Hardening bucket..."
aws_ s3api put-public-access-block --bucket "$BUCKET" \
  --public-access-block-configuration \
  'BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true'

aws_ s3api put-bucket-ownership-controls --bucket "$BUCKET" \
  --ownership-controls 'Rules=[{ObjectOwnership=BucketOwnerEnforced}]'

aws_ s3api put-bucket-versioning --bucket "$BUCKET" \
  --versioning-configuration 'Status=Enabled'

aws_ s3api put-bucket-encryption --bucket "$BUCKET" \
  --server-side-encryption-configuration "$(cat <<JSON
{ "Rules": [ {
  "ApplyServerSideEncryptionByDefault": { "SSEAlgorithm": "aws:kms", "KMSMasterKeyID": "$KEY_ARN" },
  "BucketKeyEnabled": true
} ] }
JSON
)"

aws_ s3api put-bucket-lifecycle-configuration --bucket "$BUCKET" \
  --lifecycle-configuration "$(cat <<JSON
{ "Rules": [ {
  "ID": "expire-noncurrent-and-abort-mpu",
  "Status": "Enabled",
  "Filter": { "Prefix": "" },
  "NoncurrentVersionExpiration": { "NoncurrentDays": $EXPIRE_DAYS },
  "AbortIncompleteMultipartUpload": { "DaysAfterInitiation": 7 }
} ] }
JSON
)"

aws_ s3api put-bucket-policy --bucket "$BUCKET" --policy "$(cat <<JSON
{
  "Version": "2012-10-17",
  "Statement": [
    { "Sid": "DenyInsecureTransport", "Effect": "Deny", "Principal": "*",
      "Action": "s3:*",
      "Resource": ["arn:aws:s3:::${BUCKET}", "arn:aws:s3:::${BUCKET}/*"],
      "Condition": { "Bool": { "aws:SecureTransport": "false" } } },
    { "Sid": "DenyNonKmsEncryptionHeader", "Effect": "Deny", "Principal": "*",
      "Action": "s3:PutObject",
      "Resource": "arn:aws:s3:::${BUCKET}/*",
      "Condition": {
        "StringNotEquals": { "s3:x-amz-server-side-encryption": "aws:kms" },
        "Null": { "s3:x-amz-server-side-encryption": "false" } } }
  ]
}
JSON
)"
log "  bucket hardened (BPA, SSE-KMS, versioning, TLS-only, ACLs off)"

# ---- IAM managed policy (best-effort) --------------------------------------
POLICY_ARN="arn:aws:iam::${ACCOUNT_ID}:policy/${POLICY_NAME}"
log "Ensuring IAM policy ($POLICY_NAME)..."
if aws_ iam get-policy --policy-arn "$POLICY_ARN" >/dev/null 2>&1; then
  log "  policy already exists: $POLICY_ARN"
elif aws_ iam create-policy --policy-name "$POLICY_NAME" \
       --description 'Least-privilege access for git-remote-s3 to the AI Context Vault' \
       --policy-document "$(iam_policy_json)" >/dev/null 2>&1; then
  log "  created policy: $POLICY_ARN"
else
  warn "Could not create the IAM policy (no iam:CreatePolicy permission?)."
  warn "Hand this JSON to an admin to attach to your user/role:"
  iam_policy_json
  POLICY_ARN="(not created — see JSON above)"
fi

# ---- summary ---------------------------------------------------------------
cat >&2 <<SUMMARY

$(printf '\033[1;32m✓ Vault ready\033[0m')
  Bucket:        $BUCKET
  KMS key:       $KEY_ARN
  Access policy: $POLICY_ARN

Next:
  1) Attach the policy to your identity (if created):
       aws iam attach-user-policy --user-name "\$YOU" --policy-arn $POLICY_ARN
  2) Wire your client:
       ./scripts/setup-client.sh --remote s3://${PROFILE:-default}@${BUCKET}/${PREFIX}
SUMMARY
