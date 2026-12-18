# The runner token is deliberately not an output.
output "runner_id" {
  value       = gitlab_user_runner.this.id
  description = "GitLab runner id."
}

output "container_name" {
  value       = docker_container.runner.name
  description = "Container name on the RHEL host."
}
