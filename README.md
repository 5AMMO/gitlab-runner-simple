# GitLab Runner on demand (simple version)

Request a Docker-based GitLab Runner from **Aria Service Broker**. A pipeline on your existing permanent runner
runs **Terraform**, which creates the runner in GitLab and starts it as a container on your RHEL host. Run the
same request with **destroy** to remove it again.

No expiry, no scheduled clean-up, no inventory database. One Terraform folder, one pipeline, one script, one
Orchestrator script.

```mermaid
flowchart LR
  U[User] --> SB[Service Broker form]
  SB --> VRO[Orchestrator workflow<br/>1 script]
  VRO -- "trigger token" --> GL[GitLab pipeline]
  GL --> PR[Permanent runner<br/>terraform apply / destroy]
  PR -- "creates runner (API)" --> GL
  PR -- "SSH, Docker API" --> RH[RHEL host]
  RH --> C[gitlab-runner container]
  C -- "polls for jobs" --> GL
```

## What is in the repo

| File | Purpose |
|---|---|
| `.gitlab-ci.yml` | Two jobs, `create-runner` and `destroy-runner`, picked by the `ACTION` variable |
| `scripts/run.sh` | Validates input, points Terraform at one state per runner, runs apply or destroy |
| `terraform/main.tf` | 4 resources: GitLab runner, runner image, config volume, runner container |
| `terraform/config.toml.tftpl` | The runner's `config.toml` (Docker executor) |
| `terraform/*.tf` | Versions, providers, variables, outputs, state backend |
| `orchestrator/request-runner.js` | The only Orchestrator code: calls the pipeline trigger API |

## How it works

1. The user fills in the form: **action** (create or destroy), **runner name**, and for create the **project id**, **tags** and an optional description.
2. The Orchestrator script posts to GitLab's pipeline trigger API with those values.
3. The pipeline validates them again, then runs `terraform apply` or `terraform destroy` on the permanent runner. State is kept in GitLab, one state per runner name (`runner-<name>`).
4. Terraform creates the runner with `gitlab_user_runner` (the current authentication-token method; the old registration tokens are not used), writes its `config.toml` into a new container on the RHEL host, and starts it.
5. Destroy removes the container, the volume, and deletes the runner in GitLab.

Choices made here, so you can change them if you disagree:

- **Docker executor** for the new runners, **shell executor** on the permanent runner.
- **Docker CE** on the RHEL host (Podman is documented by GitLab, but the Terraform Docker provider does not document it).
- **SSH** between the permanent runner and the RHEL host, with a locked-down key.
- The runner token is written to a file inside the container, never put in an environment variable.

---

## Before you start

You need:

- GitLab (self-managed) with an empty project for this repo, and a **permanent runner** with the shell executor.
- `terraform` 1.5 or newer, `bash` and `ssh` on the permanent runner.
- A RHEL 8 or 9 host for the runner containers, with `sudo` access.
- Aria Automation 8.18 with the embedded Orchestrator.
- A GitLab user that is allowed to create runners in the target projects (see step 2.3).

Network connections (nothing needs to connect *to* the new runners):

| From | To | Port |
|---|---|---|
| Permanent runner | RHEL host | 22/tcp |
| Permanent runner | GitLab | 443 |
| Permanent runner | `registry.terraform.io` (or your own provider mirror) | 443 |
| RHEL host | GitLab | 443 |
| RHEL host | Docker Hub, or your registry, for `gitlab/gitlab-runner` and job images | 443 |
| Aria Orchestrator | GitLab | 443 |

Placeholders used below, replace them with your own: `rhel-runner.example.com`, `gitlab.example.com`, `<PERMANENT_RUNNER_IP>`.

---

## Step 1. Prepare the RHEL host

### 1.1 Install Docker CE

```bash
sudo dnf -y install dnf-plugins-core
sudo dnf config-manager --add-repo https://download.docker.com/linux/rhel/docker-ce.repo
sudo dnf -y install docker-ce docker-ce-cli containerd.io
sudo systemctl enable --now docker
sudo docker run --rm hello-world
```

If `podman-docker` is installed it conflicts with `docker-ce`: remove it with `sudo dnf remove podman-docker`.

**Check:** `hello-world` prints "Hello from Docker!".

### 1.2 Create a service account that can only talk to Docker

```bash
sudo useradd --create-home --shell /bin/bash tfdocker
sudo usermod -aG docker tfdocker
```

Membership of the `docker` group is root-equivalent on this host. Use a host that is dedicated to runners.

### 1.3 Create the SSH key (on any machine, not on a shared one)

```bash
ssh-keygen -t ed25519 -N "" -C "gitlab-runner-platform" -f ./runner-deploy-key
```

Install the public key on the RHEL host. The `command=` option means this key can do nothing except open the Docker API:

```bash
sudo -u tfdocker mkdir -p -m 700 /home/tfdocker/.ssh
echo 'from="<PERMANENT_RUNNER_IP>",restrict,command="docker system dial-stdio" <paste the contents of runner-deploy-key.pub>' \
  | sudo -u tfdocker tee /home/tfdocker/.ssh/authorized_keys
sudo chmod 600 /home/tfdocker/.ssh/authorized_keys
```

### 1.4 Capture the host key (run on the permanent runner)

```bash
ssh-keyscan -t ed25519 rhel-runner.example.com > rhel_known_hosts
cat rhel_known_hosts
```

Compare the fingerprint with the real one on the RHEL host (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`). Keep `rhel_known_hosts` and `runner-deploy-key` for step 2.3, then delete your local copies.

**Check (from the permanent runner):** `ssh -i runner-deploy-key -o UserKnownHostsFile=rhel_known_hosts tfdocker@rhel-runner.example.com` connects without a password prompt. Output from Docker is fine. `Permission denied (publickey)` is not.

---

## Step 2. Prepare GitLab

### 2.1 Create the project and push this repo

Create a **private** blank project, for example `gitlab-runner-platform`. First check the Terraform code and commit the provider lock file (this pins provider versions):

```powershell
terraform -chdir=terraform fmt -check -recursive
terraform -chdir=terraform init -backend=false
terraform -chdir=terraform validate
git add terraform/.terraform.lock.hcl
git commit -m "Add provider lock file"
```

Then push to GitLab:

```powershell
git remote add gitlab https://gitlab.example.com/<group>/gitlab-runner-platform.git
git push gitlab main
```

Note the **project id** (project overview page, three-dot menu, "Copy project ID"). This is `<PLATFORM_PROJECT_ID>`.

**Check:** `main` is a protected branch (Settings > Repository > Protected branches). It is by default. Only Maintainers should be able to push or merge.

### 2.2 Dedicate the permanent runner to this project

- Settings > CI/CD > Runners: turn **off** instance runners for this project, and make sure your permanent runner is enabled for it.
- The runner needs the tag `tf-lifecycle` (or change the tag in `.gitlab-ci.yml`), and should **not** run untagged jobs.
- Limit who has Developer role or above on this project. Anyone who can run a pipeline on `main` can create runners.

### 2.3 Create the tokens and CI/CD variables

**Runner-creation token.** Create a personal access token (preferably for a service account) with scopes `create_runner` and `manage_runner`, and an expiry date. This user must be allowed to create runners in every project people may request runners for. GitLab's documentation says Owner for group and project runners in current versions and Maintainer in older ones. If step 3 fails with `403`, raise the role.

**Pipeline trigger token.** Settings > CI/CD > Pipeline trigger tokens > Add. The pipeline runs as the user who created this token, and that user needs the **Maintainer** role in this project, because Terraform state writes need it. Copy the token for step 5.

**Variables.** Settings > CI/CD > Variables. Set all of them to **Protected**. Use **Masked** where offered.

| Key | Type | Value |
|---|---|---|
| `GITLAB_TOKEN` | Variable, masked | the personal access token above |
| `DOCKER_SSH_URL` | Variable | `ssh://tfdocker@rhel-runner.example.com:22` |
| `SSH_KEY` | **File** | contents of `runner-deploy-key` (must end with a newline) |
| `SSH_KNOWN_HOSTS` | **File** | contents of `rhel_known_hosts` |
| `GITLAB_CA_CERT` | **File**, optional | PEM of your internal CA, if GitLab uses one. It is copied into each runner container |
| `ALLOWED_PROJECT_IDS` | Variable, optional | for example `12,34,56`. If set, runners can only be created for these projects |

**Check:** none of these values appears anywhere in the repo.

---

## Step 3. Test create and destroy from GitLab, without Aria

Do this first. If it works here, Aria will only be a front door.

1. In a test project, note its project id. Pick a runner name such as `poc-test-1`.
2. In the platform project: **Build > Pipelines > New pipeline**. Branch `main`. Set `ACTION=create`, `RUNNER_NAME=poc-test-1`, `RUNNER_PROJECT_ID=<test project id>`, `RUNNER_TAGS=docker`. Run it.

**Expected:** the `create-runner` job finishes green. The log shows `Plan: 4 to add` / `Apply complete! Resources: 4 added.` and `Runner 'poc-test-1' created.` The log must show `(sensitive value)` where the token would be, never the token itself.

**Checks:**

- On the RHEL host: `sudo docker ps` shows `gitlab-runner-poc-test-1`, status `Up`.
- In the test project, Settings > CI/CD > Runners shows the runner with a green dot within about 30 seconds, with tag `docker`.
- Add this to the test project's `.gitlab-ci.yml` and push. The job runs on the new runner in an `alpine` container:

  ```yaml
  hello:
    tags: [docker]
    script: [echo hello from a docker runner]
  ```

Now destroy it: new pipeline with `ACTION=destroy`, `RUNNER_NAME=poc-test-1`.

**Expected:** `Destroy complete! Resources: 4 destroyed.` The container and volume are gone (`sudo docker ps -a`, `sudo docker volume ls`), and the runner has disappeared from the test project's runner list. The runner image stays on the host on purpose.

If something fails, see **Troubleshooting** at the end.

---

## Step 4. Orchestrator

### 4.1 Add GitLab as a REST host

In Orchestrator: **Library > Workflows > Library > HTTP-REST > Configuration > Add a REST host**. Name `gitlab`, URL `https://gitlab.example.com`, authentication **None** (tokens are added per request). If GitLab uses an internal CA, accept or import its certificate when asked.

### 4.2 Create the configuration element

**Assets > Configurations**: new folder `GitLabRunner`, element named `Platform`, with these attributes:

| Attribute | Type | Value |
|---|---|---|
| `restHostName` | string | `gitlab` |
| `projectId` | string | `<PLATFORM_PROJECT_ID>` |
| `ref` | string | `main` |
| `triggerToken` | **SecureString** | the trigger token from step 2.3 |
| `readToken` | **SecureString** | optional, see below |

`readToken` is optional. Leave it empty and the workflow starts the pipeline and finishes straight away, so Service Broker shows "completed" even if the pipeline later fails. If you want Service Broker to show the real result, create a project access token on the platform project (role **Reporter**, scope `read_api`) and put it here. The workflow then waits up to 25 minutes.

### 4.3 Create the workflow

New workflow `Request GitLab Runner`:

- **Inputs** (all `string`): `action`, `runnerName`, `projectId`, `tags`, `description`.
- **Output** (`string`): `pipelineUrl`.
- Add one **Scriptable task**. Bind all five inputs as In and `pipelineUrl` as Out. Paste the contents of [`orchestrator/request-runner.js`](orchestrator/request-runner.js).
- Optional, in the Presentation tab: give `action` the predefined answers `create` and `destroy`.

**Check:** run the workflow from Orchestrator with `action=create`, name `poc-test-2`, a project id and tags. The log shows `Pipeline <id> started ...` and a pipeline appears in GitLab. Run it again with `action=destroy` for `poc-test-2`.

---

## Step 5. Service Broker

The menu names below are from memory of Aria Automation 8.x and may differ slightly in 8.18.

1. Make sure the embedded Orchestrator is available as an integration (**Assembler > Infrastructure > Integrations**).
2. **Service Broker > Content & Policies > Content Sources > New**. Choose the Orchestrator workflow source type, select the folder holding your workflow, and save.
3. **Content Sharing > New policy**: share the content with the Aria project(s) of the people who may request runners. Keep this list short, see **Security**.
4. **Content > Request GitLab Runner > Customize form**. Make `action` a dropdown (create, destroy). Optionally show `projectId`, `tags` and `description` only when `action` is `create`. Set a nicer title and description. Save and enable the item.

**Check:** log in as a normal user in a shared project, open the catalogue, request the item with `action=create` and see the runner appear. Request `destroy` and see it go.

---

## Using it

- **Create:** name, target project id, tags (comma-separated, empty means the runner takes untagged jobs), optional description.
- **Destroy:** the runner name only. Jobs running on it at that moment are cancelled.
- Running **create** again with a name that already exists is safe: Terraform applies the difference.
- The runner list for a project: Settings > CI/CD > Runners. All runners made by this platform: the Terraform states of the platform project (**Operate > Terraform states**), one `runner-<name>` per runner. The state of a destroyed runner stays behind empty and can be deleted there.
- Upgrading all runners: change `runner_image` in `terraform/variables.tf` (pin a version that matches your GitLab), then run **create** again for each runner name.

---

## Security notes

- **Who can destroy what:** anyone who can request the catalogue item can destroy any runner made by this platform, by name. Share the item only with people you trust to that level.
- **The Docker socket** is mounted into every runner container so it can start job containers. That is root-equivalent on the RHEL host. Keep the host dedicated, and keep `privileged = false` (it is). Jobs that must build images need rootless Docker-in-Docker or Kaniko-style builds, not a privileged runner.
- **Secrets:** the runner token ends up in Terraform state (GitLab-managed state is only readable by project members, and writable by Maintainers) and in `config.toml` inside the container. Keep the platform project private with few members. Never turn on `CI_DEBUG_TRACE`; the script refuses to run if it is set.
- **Rotate** the personal access token and the trigger token before they expire.
- Runners are **locked** to their project and cannot be shared to other projects. `tf-lifecycle` is a reserved tag, and a runner cannot be created for the platform project itself, so a requested runner can never pick up the lifecycle jobs.

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| `403 Forbidden` while creating the runner | The token's user lacks the role for the target project, or the token lacks `create_runner` / `manage_runner` |
| `401` or `403` on the state URL | The trigger token's user is not Maintainer in the platform project |
| `Error acquiring the state lock` | Another job for the same name is running or crashed. Wait, or unlock the state in the UI |
| `Host key verification failed` | `SSH_KNOWN_HOSTS` is wrong or missing the right host name |
| `Permission denied (publickey)` or `error during connect` | Wrong `SSH_KEY` (File variables need a trailing newline), or `from=` in `authorized_keys` does not match the permanent runner's IP |
| `permission denied ... docker.sock` | `tfdocker` is not in the `docker` group, or SELinux blocks the socket (check `sudo ausearch -m avc -ts recent`) |
| Runner shows offline in GitLab | `sudo docker logs gitlab-runner-<name>`. A `x509` error means the CA is missing: set `GITLAB_CA_CERT` |
| Job stays "pending, no runner" | Job tags do not match the runner tags |
| Variables empty in the job | The pipeline ran on a branch that is not protected |
| Trigger from Orchestrator returns 400 or 403 | The project restricts who may set pipeline variables, or the trigger token was deleted. Check Settings > CI/CD |

## Things I could not verify from here

I had no GitLab, RHEL or Aria system and no Terraform binary, so the following were checked against documentation or by stubbed tests only, not by a live run:

- `terraform validate/plan/apply` was not run. Run the commands in step 2.1 first and fix anything they report.
- The `scripts/run.sh` validation and the Orchestrator script were tested with stubs. The Terraform provider arguments follow the provider documentation (`gitlabhq/gitlab` 19.6, `kreuzwerker/docker` 4.7).
- Uploading `config.toml` into a volume-mounted directory before the container starts, and the `certs/<host>.crt` upload (parent directory creation) rely on Docker's copy-to-container behaviour. If the runner container exits straight away, `docker logs` will say so.
- The trigger-token user being the pipeline user, the minimum role for creating project runners, and all Aria menu paths follow documentation or memory. Treat step 3 and the checks above as the real test.
- No cleanup of old Terraform states, no expiry, no inventory, and no per-requester ownership: by design, to keep this simple.
