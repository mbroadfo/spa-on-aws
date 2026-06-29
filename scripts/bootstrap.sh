#!/usr/bin/env bash
# bootstrap.sh — One-time setup for a new spa-on-aws project.
#
# What this does:
#   1. Creates S3 bucket for Terraform state
#   2. Creates DynamoDB table for Terraform state locking
#   3. Creates IAM user: {app}-terraform  (AdministratorAccess)
#   4. Creates IAM user: {app}-ci         (scoped: S3 + CF + Lambda + SSM)
#   5. Sets ALL required GitHub Secrets via gh CLI
#
# After this runs, push to trigger devops-infra.yml — it handles everything else
# (Terraform apply, ACM validation, Cloudflare DNS, SSM secrets).
#
# Usage (flags):
#   ./scripts/bootstrap.sh \
#     --app            my-dashboard \
#     --domain         app.yourdomain.com \
#     --s3-bucket      my-dashboard-assets \
#     --ssm-path       /my-dashboard/prod/secrets \
#     --environment    prod \
#     --aws-region     us-west-2 \
#     --aws-account-id 123456789012 \
#     --cf-zone-id     abc123 \
#     --cf-token       xyz \
#     --app-secrets    '{"DB_URI":"..."}' \
#     --github-repo    org/repo \
#     --gh-token       ghp_...
#
# Usage (interactive — omit any flag to be prompted for it):
#   ./scripts/bootstrap.sh --app my-dashboard --github-repo org/repo
#
# Prerequisites:
#   - aws CLI configured with an admin profile (default or AWS_PROFILE set)
#   - gh CLI installed (used to set GitHub Secrets)

set -euo pipefail

# ── Argument parsing ──────────────────────────────────────────────────────────

APP=""
DOMAIN=""
S3_BUCKET=""
SSM_PATH=""
ENVIRONMENT="prod"
AWS_REGION="us-west-2"
AWS_ACCOUNT_ID=""
CF_ZONE_ID=""
CF_TOKEN=""
APP_SECRETS=""
GITHUB_REPO=""
GH_TOKEN=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)            APP="$2";            shift 2 ;;
    --domain)         DOMAIN="$2";         shift 2 ;;
    --s3-bucket)      S3_BUCKET="$2";      shift 2 ;;
    --ssm-path)       SSM_PATH="$2";       shift 2 ;;
    --environment)    ENVIRONMENT="$2";    shift 2 ;;
    --aws-region)     AWS_REGION="$2";     shift 2 ;;
    --aws-account-id) AWS_ACCOUNT_ID="$2"; shift 2 ;;
    --cf-zone-id)     CF_ZONE_ID="$2";     shift 2 ;;
    --cf-token)       CF_TOKEN="$2";       shift 2 ;;
    --app-secrets)    APP_SECRETS="$2";    shift 2 ;;
    --github-repo)    GITHUB_REPO="$2";    shift 2 ;;
    --gh-token)       GH_TOKEN="$2";       shift 2 ;;
    *) echo "Unknown flag: $1"; exit 1 ;;
  esac
done

# ── Interactive prompts for missing values ────────────────────────────────────

_ask() {
  local var="$1" prompt="$2" default="${3:-}"
  if [[ -z "${!var:-}" ]]; then
    if [[ -n "$default" ]]; then
      read -rp "$prompt [$default]: " val
      eval "$var=\"${val:-$default}\""
    else
      read -rp "$prompt: " val
      eval "$var=\"$val\""
    fi
  fi
}

_ask_secret() {
  local var="$1" prompt="$2"
  if [[ -z "${!var:-}" ]]; then
    read -rsp "$prompt: " val; echo
    eval "$var=\"$val\""
  fi
}

echo ""
echo "=== spa-on-aws bootstrap ==="
echo ""

_ask APP            "App name (kebab-case prefix for all resources)"
_ask DOMAIN         "Custom domain (e.g. app.yourdomain.com)"
_ask S3_BUCKET      "S3 bucket name for SPA assets (globally unique)" "${APP}-assets"
_ask SSM_PATH       "SSM Parameter Store path for runtime secrets" "/${APP}/${ENVIRONMENT}/secrets"
_ask ENVIRONMENT    "Environment" "prod"
_ask AWS_REGION     "AWS region" "us-west-2"
_ask AWS_ACCOUNT_ID "AWS account ID"
_ask CF_ZONE_ID     "Cloudflare Zone ID (from your domain's Overview page)"
_ask_secret CF_TOKEN   "Cloudflare API Token (Zone:DNS:Edit permission)"
_ask_secret APP_SECRETS "Runtime secrets JSON blob (e.g. {\"DB_URI\":\"...\"})"
_ask GITHUB_REPO    "GitHub repo (org/repo-name)"
_ask_secret GH_TOKEN   "GitHub token (Secrets:write + Variables:write)"

TF_BUCKET="${APP}-tf-state"
TF_LOCK_TABLE="${APP}-tf-lock"
TF_USER="${APP}-terraform"
CI_USER="${APP}-ci"

echo ""
echo "--- Config summary ---"
echo "App:         $APP"
echo "Domain:      $DOMAIN"
echo "S3 bucket:   $S3_BUCKET"
echo "TF state:    $TF_BUCKET (S3) + $TF_LOCK_TABLE (DynamoDB)"
echo "SSM path:    $SSM_PATH"
echo "Environment: $ENVIRONMENT"
echo "Region:      $AWS_REGION"
echo "GitHub repo: $GITHUB_REPO"
echo "----------------------"
echo ""
read -rp "Proceed? [y/N]: " confirm
[[ "$confirm" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 0; }

# ── 1. Terraform state bucket ─────────────────────────────────────────────────

echo ""
echo "[1/5] Terraform state bucket: $TF_BUCKET"
if aws s3api head-bucket --bucket "$TF_BUCKET" 2>/dev/null; then
  echo "      Already exists — skipping"
else
  aws s3 mb "s3://$TF_BUCKET" --region "$AWS_REGION"
  aws s3api put-bucket-versioning \
    --bucket "$TF_BUCKET" \
    --versioning-configuration Status=Enabled
  aws s3api put-public-access-block \
    --bucket "$TF_BUCKET" \
    --public-access-block-configuration \
      "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
  echo "      Created with versioning enabled"
fi

# ── 2. DynamoDB state lock table ──────────────────────────────────────────────

echo ""
echo "[2/5] DynamoDB lock table: $TF_LOCK_TABLE"
if aws dynamodb describe-table --table-name "$TF_LOCK_TABLE" --region "$AWS_REGION" &>/dev/null; then
  echo "      Already exists — skipping"
else
  aws dynamodb create-table \
    --table-name "$TF_LOCK_TABLE" \
    --attribute-definitions AttributeName=LockID,AttributeType=S \
    --key-schema AttributeName=LockID,KeyType=HASH \
    --billing-mode PAY_PER_REQUEST \
    --region "$AWS_REGION" &>/dev/null
  aws dynamodb wait table-exists --table-name "$TF_LOCK_TABLE" --region "$AWS_REGION"
  echo "      Created (PAY_PER_REQUEST billing)"
fi

# ── 3. Terraform IAM user ─────────────────────────────────────────────────────

echo ""
echo "[3/5] IAM user: $TF_USER (AdministratorAccess)"
if aws iam get-user --user-name "$TF_USER" &>/dev/null; then
  echo "      Already exists"
else
  aws iam create-user --user-name "$TF_USER" \
    --tags Key=Project,Value="$APP" Key=ManagedBy,Value=bootstrap &>/dev/null
  aws iam attach-user-policy \
    --user-name "$TF_USER" \
    --policy-arn arn:aws:iam::aws:policy/AdministratorAccess
fi
# Delete existing keys before creating (IAM limit: 2 keys per user)
for key_id in $(aws iam list-access-keys --user-name "$TF_USER" \
    --query 'AccessKeyMetadata[].AccessKeyId' --output text); do
  aws iam delete-access-key --user-name "$TF_USER" --access-key-id "$key_id"
done
read -r TF_KEY_ID TF_SECRET < <(
  aws iam create-access-key --user-name "$TF_USER" \
    --query '[AccessKey.AccessKeyId, AccessKey.SecretAccessKey]' \
    --output text
)
echo "      New access key created: $TF_KEY_ID"

# ── 4. CI IAM user ────────────────────────────────────────────────────────────

echo ""
echo "[4/5] IAM user: $CI_USER (scoped CI policy)"

CI_POLICY=$(python3 - <<PYEOF
import json, os
s3   = os.environ['S3_BUCKET']
tf   = os.environ['TF_BUCKET']
reg  = os.environ['AWS_REGION']
acc  = os.environ['AWS_ACCOUNT_ID']
app  = os.environ['APP']
ssm  = os.environ['SSM_PATH']
print(json.dumps({
  'Version': '2012-10-17',
  'Statement': [
    {
      'Sid': 'S3Assets', 'Effect': 'Allow',
      'Action': ['s3:PutObject','s3:GetObject','s3:DeleteObject','s3:ListBucket'],
      'Resource': [f'arn:aws:s3:::{s3}', f'arn:aws:s3:::{s3}/*',
                   f'arn:aws:s3:::{tf}', f'arn:aws:s3:::{tf}/*']
    },
    {
      'Sid': 'CloudFront', 'Effect': 'Allow',
      'Action': ['cloudfront:CreateInvalidation'],
      'Resource': '*'
    },
    {
      'Sid': 'Lambda', 'Effect': 'Allow',
      'Action': ['lambda:UpdateFunctionCode','lambda:GetFunction','lambda:InvokeFunction'],
      'Resource': f'arn:aws:lambda:{reg}:{acc}:function:{app}'
    },
    {
      'Sid': 'SSM', 'Effect': 'Allow',
      'Action': ['ssm:PutParameter','ssm:GetParameter'],
      'Resource': f'arn:aws:ssm:{reg}:{acc}:parameter{ssm}'
    }
  ]
}))
PYEOF
)

if aws iam get-user --user-name "$CI_USER" &>/dev/null; then
  echo "      Already exists"
else
  aws iam create-user --user-name "$CI_USER" \
    --tags Key=Project,Value="$APP" Key=ManagedBy,Value=bootstrap &>/dev/null
fi
# Ensure policy exists and is attached (idempotent)
POLICY_ARN="arn:aws:iam::${AWS_ACCOUNT_ID}:policy/${APP}-ci-policy"
if ! aws iam get-policy --policy-arn "$POLICY_ARN" &>/dev/null; then
  POLICY_ARN=$(aws iam create-policy \
    --policy-name "${APP}-ci-policy" \
    --policy-document "$CI_POLICY" \
    --query 'Policy.Arn' --output text)
fi
aws iam attach-user-policy --user-name "$CI_USER" --policy-arn "$POLICY_ARN" 2>/dev/null || true

# Delete existing keys before creating
for key_id in $(aws iam list-access-keys --user-name "$CI_USER" \
    --query 'AccessKeyMetadata[].AccessKeyId' --output text); do
  aws iam delete-access-key --user-name "$CI_USER" --access-key-id "$key_id"
done
read -r CI_KEY_ID CI_SECRET < <(
  aws iam create-access-key --user-name "$CI_USER" \
    --query '[AccessKey.AccessKeyId, AccessKey.SecretAccessKey]' \
    --output text
)
echo "      New access key created: $CI_KEY_ID"

# ── 5. GitHub Secrets ─────────────────────────────────────────────────────────

echo ""
echo "[5/5] Setting GitHub Secrets on $GITHUB_REPO..."

_secret() {
  printf "      %s\n" "$1"
  echo -n "$2" | GH_TOKEN="$GH_TOKEN" gh secret set "$1" --repo "$GITHUB_REPO"
}

_secret "TERRAFORM_AWS_ACCESS_KEY_ID"     "$TF_KEY_ID"
_secret "TERRAFORM_AWS_SECRET_ACCESS_KEY" "$TF_SECRET"
_secret "DEPLOY_AWS_ACCESS_KEY_ID"        "$CI_KEY_ID"
_secret "DEPLOY_AWS_SECRET_ACCESS_KEY"    "$CI_SECRET"
_secret "TF_STATE_BUCKET"                 "$TF_BUCKET"
_secret "TF_LOCK_TABLE"                   "$TF_LOCK_TABLE"
_secret "S3_BUCKET"                       "$S3_BUCKET"
_secret "AWS_DEFAULT_REGION"              "$AWS_REGION"
_secret "TF_VAR_APP_NAME"                 "$APP"
_secret "TF_VAR_ENVIRONMENT"              "$ENVIRONMENT"
_secret "TF_VAR_CUSTOM_DOMAIN"            "$DOMAIN"
_secret "TF_VAR_SSM_SECRET_PATH"          "$SSM_PATH"
_secret "APP_SECRETS"                     "$APP_SECRETS"
_secret "CLOUDFLARE_ZONE_ID"              "$CF_ZONE_ID"
_secret "CLOUDFLARE_API_TOKEN"            "$CF_TOKEN"
_secret "GH_TOKEN"                        "$GH_TOKEN"

# ── Done ──────────────────────────────────────────────────────────────────────

echo ""
echo "=== Bootstrap complete ==="
echo ""
echo "All secrets are in GitHub. Next:"
echo "  1. Copy workflows/ into your project's .github/workflows/"
echo "  2. Copy terraform/ into your project (adjust paths if needed)"
echo "  3. git push — devops-infra.yml will:"
echo "       - Run terraform plan then apply"
echo "       - Add ACM validation CNAME to Cloudflare"
echo "       - Add app CNAME to Cloudflare → CloudFront"
echo "       - Write APP_SECRETS to SSM Parameter Store"
echo "       - Set VITE_API_URL + CLOUDFRONT_DIST_ID as GitHub Variables"
echo ""
echo "Your app will be live at: https://$DOMAIN"
