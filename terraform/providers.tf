provider "gitlab" {
  # The provider needs the /api/v4/ suffix. The token is read from the GITLAB_TOKEN environment variable.
  base_url = "${trimsuffix(var.gitlab_url, "/")}/api/v4/"

  # The default check calls "current user", which a token limited to create_runner/manage_runner may not be allowed to do.
  early_auth_check = false
}

provider "docker" {
  # The runner containers live on the RHEL host. The provider reaches its Docker daemon over SSH
  # and calls the local `ssh` binary with these options.
  host = var.docker_host

  ssh_opts = [
    "-i", var.ssh_key_file,
    "-o", "IdentitiesOnly=yes",
    "-o", "BatchMode=yes",
    "-o", "StrictHostKeyChecking=yes",
    "-o", "UserKnownHostsFile=${var.ssh_known_hosts_file}",
  ]
}
