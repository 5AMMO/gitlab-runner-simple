locals {
  tag_list       = compact([for t in split(",", var.tags) : trimspace(t)])
  container_name = "gitlab-runner-${var.runner_name}"
  gitlab_host    = regex("^https?://([^/:]+)", var.gitlab_url)[0]

  # Contains the runner token, so Terraform treats the whole string as sensitive.
  config_toml = templatefile("${path.module}/config.toml.tftpl", {
    concurrent = var.concurrent
    name       = var.runner_name
    url        = var.gitlab_url
    token      = gitlab_user_runner.this.token
    image      = var.default_job_image
  })
}

# 1. Create the runner in GitLab (authentication-token workflow). Destroying this resource deletes
#    the runner in GitLab, which is the unregister step.
resource "gitlab_user_runner" "this" {
  runner_type = "project_type"
  project_id  = var.project_id
  description = coalesce(var.description, "Docker runner ${var.runner_name}")
  tag_list    = toset(local.tag_list)
  untagged    = length(local.tag_list) == 0
  locked      = true
  paused      = false
}

# 2. Runner image on the RHEL host. Kept on destroy because other runners share it.
resource "docker_image" "runner" {
  name         = var.runner_image
  keep_locally = true
}

# 3. Holds /etc/gitlab-runner so the config survives a container restart.
resource "docker_volume" "config" {
  name = "${local.container_name}-config"
}

# 4. The runner itself. It starts job containers on the same host through the mounted Docker socket.
resource "docker_container" "runner" {
  name     = local.container_name
  image    = docker_image.runner.image_id
  restart  = "unless-stopped"
  must_run = true

  volumes {
    volume_name    = docker_volume.config.name
    container_path = "/etc/gitlab-runner"
  }

  # Root-equivalent access to the host's Docker daemon. Use a host dedicated to runners.
  volumes {
    host_path      = "/var/run/docker.sock"
    container_path = "/var/run/docker.sock"
  }

  # The token is written to a file inside the container, never passed as an environment variable.
  upload {
    file        = "/etc/gitlab-runner/config.toml"
    content     = local.config_toml
    permissions = "0600"
  }

  dynamic "upload" {
    for_each = var.gitlab_ca_pem == "" ? [] : [1]
    content {
      file        = "/etc/gitlab-runner/certs/${local.gitlab_host}.crt"
      content     = var.gitlab_ca_pem
      permissions = "0644"
    }
  }

  labels {
    label = "managed-by"
    value = "gitlab-runner-platform"
  }
}
