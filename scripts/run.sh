#!/usr/bin/env bash
# Usage: bash scripts/run.sh create|destroy
# Runs in a GitLab job on the permanent runner. Validates the input, points Terraform at a state
# named after the runner, and applies or destroys. No secret is printed.
set -euo pipefail

die() { echo "ERROR: $*" >&2; exit 1; }

action="${1:-}"
[ "$action" = "create" ] || [ "$action" = "destroy" ] || die "usage: run.sh create|destroy"

# A debug trace would print every variable, including the tokens.
[ "${CI_DEBUG_TRACE:-false}" != "true" ] || die "CI_DEBUG_TRACE is on; refusing to run with secrets"

# --- Secrets and settings from Settings > CI/CD > Variables --------------------------------------
for v in GITLAB_TOKEN DOCKER_SSH_URL SSH_KEY SSH_KNOWN_HOSTS; do
  [ -n "${!v:-}" ] || die "CI/CD variable $v is empty or not available on this branch"
done

# --- Input validation (the pipeline is the authority, whatever called it) ------------------------
name="${RUNNER_NAME:-}"
[[ "$name" =~ ^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$ ]] \
  || die "RUNNER_NAME must be 1-40 chars: lower-case letters, digits, hyphens; not starting or ending with a hyphen"

project_id="" ; tags="" ; description=""
if [ "$action" = "create" ]; then
  project_id="${RUNNER_PROJECT_ID:-}"
  [[ "$project_id" =~ ^[1-9][0-9]{0,9}$ ]] || die "RUNNER_PROJECT_ID must be a numeric project id"
  [ "$project_id" != "$CI_PROJECT_ID" ] || die "refusing to register a runner to the platform project itself"

  if [ -n "${ALLOWED_PROJECT_IDS:-}" ]; then
    case ",${ALLOWED_PROJECT_IDS// /}," in
      *",${project_id},"*) ;;
      *) die "project $project_id is not in ALLOWED_PROJECT_IDS" ;;
    esac
  fi

  tags="${RUNNER_TAGS:-}" ; tags="${tags// /}"
  if [ -n "$tags" ]; then
    IFS=',' read -r -a tag_array <<< "$tags"
    [ "${#tag_array[@]}" -le 8 ] || die "at most 8 tags"
    for t in "${tag_array[@]}"; do
      [[ "$t" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,29}$ ]] || die "invalid tag (letters, digits, . _ -, max 30 chars)"
      [ "$t" != "tf-lifecycle" ] || die "tag tf-lifecycle is reserved"
    done
  fi

  description="${RUNNER_DESCRIPTION:-}"
  [[ "$description" =~ ^[A-Za-z0-9\ ._,:/()-]{0,100}$ ]] || die "RUNNER_DESCRIPTION has unsupported characters or is too long"
fi

# --- Terraform inputs ------------------------------------------------------------------------------
chmod 600 "$SSH_KEY"
export TF_IN_AUTOMATION=1
export TF_VAR_gitlab_url="$CI_SERVER_URL"
export TF_VAR_runner_name="$name"
export TF_VAR_docker_host="$DOCKER_SSH_URL"
export TF_VAR_ssh_key_file="$SSH_KEY"
export TF_VAR_ssh_known_hosts_file="$SSH_KNOWN_HOSTS"
if [ "$action" = "create" ]; then
  export TF_VAR_project_id="$project_id"
  export TF_VAR_tags="$tags"
  export TF_VAR_description="$description"
fi
if [ -n "${GITLAB_CA_CERT:-}" ]; then
  TF_VAR_gitlab_ca_pem="$(cat "$GITLAB_CA_CERT")"
  export TF_VAR_gitlab_ca_pem
fi

# --- GitLab-managed state: one state per runner name ----------------------------------------------
state_url="${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/terraform/state/runner-${name}"
export TF_HTTP_ADDRESS="$state_url"
export TF_HTTP_LOCK_ADDRESS="${state_url}/lock"
export TF_HTTP_UNLOCK_ADDRESS="${state_url}/lock"
export TF_HTTP_LOCK_METHOD="POST"
export TF_HTTP_UNLOCK_METHOD="DELETE"
export TF_HTTP_RETRY_WAIT_MIN="5"
export TF_HTTP_USERNAME="gitlab-ci-token"
export TF_HTTP_PASSWORD="$CI_JOB_TOKEN"

cd "${CI_PROJECT_DIR:-.}/terraform"
terraform init -input=false -no-color -reconfigure

if [ "$action" = "create" ]; then
  terraform apply -input=false -no-color -auto-approve -lock-timeout=60s
  echo "Runner '${name}' created. Container: gitlab-runner-${name}"
  terraform output -no-color
else
  terraform state list >/dev/null 2>&1 && [ -n "$(terraform state list)" ] \
    || die "no runner named '${name}' is managed by this platform (empty state)"
  terraform destroy -input=false -no-color -auto-approve -lock-timeout=60s
  echo "Runner '${name}' destroyed."
fi
