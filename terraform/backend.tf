# GitLab-managed Terraform state (HTTP backend). Everything is supplied through TF_HTTP_* environment
# variables by scripts/run.sh, so one state exists per runner name and no secret is written to disk.
terraform {
  backend "http" {}
}
