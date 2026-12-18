variable "gitlab_url" {
  type        = string
  description = "GitLab base URL, for example https://gitlab.example.com (without /api/v4)."
}

variable "runner_name" {
  type        = string
  description = "Unique runner name. Used for the container name and the Terraform state name."

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$", var.runner_name))
    error_message = "runner_name must be 1-40 characters: lower-case letters, digits and hyphens, not starting or ending with a hyphen."
  }
}

variable "project_id" {
  type        = number
  default     = 0
  description = "Numeric id of the GitLab project the runner is registered to. Only needed for create; scripts/run.sh validates it."
}

variable "tags" {
  type        = string
  default     = ""
  description = "Comma-separated runner tags. Empty means the runner picks up untagged jobs."
}

variable "description" {
  type        = string
  default     = ""
  description = "Runner description shown in GitLab. Defaults to the runner name."
}

variable "docker_host" {
  type        = string
  description = "Docker endpoint of the RHEL host, for example ssh://tfdocker@rhel-runner.example.com:22"
}

variable "ssh_key_file" {
  type        = string
  description = "Path to the private SSH key used to reach docker_host."
}

variable "ssh_known_hosts_file" {
  type        = string
  description = "Path to a known_hosts file containing the RHEL host key."
}

variable "runner_image" {
  type        = string
  default     = "gitlab/gitlab-runner:latest"
  description = "Runner image. Pin a version that matches your GitLab server instead of latest."
}

variable "default_job_image" {
  type        = string
  default     = "alpine:latest"
  description = "Image the Docker executor uses for jobs that do not set image:."
}

variable "concurrent" {
  type        = number
  default     = 2
  description = "How many jobs this runner may run at the same time."
}

variable "gitlab_ca_pem" {
  type        = string
  default     = ""
  description = "Optional PEM of the CA that signed GitLab's certificate, copied into the runner container."
}
