# T3 Code remote development stack

This directory is the source of truth for two isolated remote development
stacks. The work and personal stacks use the same development image, but each
owns a separate Docker daemon, network, workspace, and application state.

```text
SSH tunnel -> host loopback -> t3-code container
                               ├─ T3 Code (user)
                               ├─ sshd (optional, port 22)
                               └─ dockerd (root, /var/run/docker.sock)
                                    |
                                    project containers
```

Each stack is a single privileged container. Its entrypoint starts a Docker
Engine inside the container before T3 Code, so no DinD sidecar, TLS
certificates, or shared certificate volumes are needed.

## Files

- `Dockerfile`: Ubuntu 24.04 LTS image with Node 24, T3 Code, OpenCode, Codex
  CLI, Claude Code, Docker Engine and CLI, Compose, Buildx, GitHub CLI, and
  development tools. T3 Code runs as `user` (UID/GID 1000), who can use `sudo`
  without a password.
- `entrypoint.sh`: repairs home ownership, starts and stops the built-in
  `dockerd` and optional `sshd`, and runs T3 Code as `user`.
- `compose.yml`: parameterized single-service stack deployed once per account.
- `work.env.example` and `personal.env.example`: non-secret Portainer stack
  variables.
- `tests/integration.sh`: built-in Docker Engine, clean shutdown, and Compose
  bind-mount integration test.
- `.github/workflows/t3-code-image.yml`: daily amd64 build, test, scan,
  publish, SBOM/provenance, and deployment digest pull request.

T3 Code follows the npm `latest` dist-tag; each workflow run resolves it to an
exact version. Since 0.1.0 the `t3` npm package is a launcher that downloads
the platform runtime from GitHub Releases on first run. The image downloads it
at build time into `/opt/t3-code`, and the entrypoint links it into
`/var/lib/t3/runtime/versions` so a container starts without that download.
Links to runtimes from earlier images are removed; runtime directories that
T3 Code downloaded itself are kept.

Codex CLI and Claude Code are installed with their official install scripts
(`https://chatgpt.com/codex/install.sh` and `https://claude.ai/install.sh`).
Each workflow run resolves the latest release of both to an exact version and
passes it to the installer. Codex is installed into `/opt/codex` and linked as
`/usr/local/bin/codex`, so the `codex_data` volume holds only settings and
authentication. Claude Code is installed as `user` into
`/home/user/.local/bin` and `/home/user/.local/share/claude`, which are part of
the image rather than a volume. A container recreated from a new image
therefore always runs that image's versions.

Docker CLI and Docker Engine are fixed to `29.9.3`; both are copied from the
pinned official `docker:29.9.3-dind` image. npm is fixed within its bundled
major line at `11.19.0`. These versions include fixes required by the Critical
vulnerability gate and are updated only through reviewed dependency changes.
Each workflow run refreshes and upgrades Ubuntu packages before testing and
publishing so build caches cannot retain outdated OS packages.

## Image publishing

The repository must be hosted on GitHub before the workflow can publish. The
workflow writes `ghcr.io/<repository-owner>/t3-code` and creates a pull request
that replaces the placeholder image reference in `compose.yml` with an amd64
manifest digest.

Before the first deployment:

1. Push this project to GitHub with `main` as the default branch.
2. In repository Actions settings, allow GitHub Actions to create and approve
   pull requests and grant workflows read/write permissions.
3. Run the **T3 Code image** workflow manually.
4. Make the resulting `t3-code` package public in GitHub package settings.
5. Merge the generated image digest pull request.

The workflow also runs daily at 03:17 JST. T3 Code resolves within `0.0.x`
from a `0.0.31` floor, OpenCode resolves within `1.18.x` from a `1.18.10`
floor, and Codex and Claude Code follow their latest releases. A new image
does not affect either running stack until its digest pull request is merged
and that stack is manually redeployed.

## Portainer deployment

Create two Git-backed Docker Standalone stacks from the same repository and
the same `stacks/t3-code/compose.yml` path. Disable polling and webhook updates;
redeploy each stack manually after reviewing an image digest change.

Use distinct stack names such as `t3-code-work` and `t3-code-personal`. Copy
the matching example file into Portainer's stack environment variables.

On this Umbrel installation, the Portainer-managed Docker daemon shares the
host network namespace with the outer daemon but uses a different iptables
backend. `umbrel-portainer-entrypoint.sh` therefore permits only the managed
stack range `172.30.0.0/16` through the outer `DOCKER-USER` chain. Apply that
entrypoint before deploying these subnets or sibling traffic and outbound DNS
will time out.

| Variable | Work | Personal |
| --- | --- | --- |
| `T3_ENVIRONMENT_NAME` | `business` | `personal` |
| `T3_HOST_PORT` | `3773` | `3774` |
| `PREVIEW_HOST_START` | `31000` | `32000` |
| `PREVIEW_HOST_END` | `31049` | `32049` |
| `STACK_SUBNET` | `172.30.10.0/24` | `172.30.20.0/24` |
| `DIND_BIP` | `10.60.0.1/24` | `10.61.0.1/24` |
| `DIND_ADDRESS_POOL` | `10.60.128.0/17` | `10.61.128.0/17` |
| `GIT_USER_NAME` | work identity | personal identity |
| `GIT_USER_EMAIL` | work email | personal email |

`GIT_USER_NAME` and `GIT_USER_EMAIL` initialize missing global Git settings
only. Existing values in the stack's config volume are never overwritten.

Optional variables and defaults:

| Variable | Default |
| --- | --- |
| `DNS_PRIMARY` | `1.1.1.1` |
| `DNS_SECONDARY` | `8.8.8.8` |
| `MEMORY_LIMIT` | `5g` |
| `CPU_LIMIT` | `6.0` |
| `T3CODE_LOG_LEVEL` | `Info` |
| `TZ` | `Asia/Tokyo` |

`DIND_BIP` and `DIND_ADDRESS_POOL` set the bridge and address pool of the
built-in Docker Engine. `MEMORY_LIMIT` and `CPU_LIMIT` limit the whole
container, including T3 Code, the Docker Engine, and all project containers.
The former `DEV_MEMORY_LIMIT`, `DEV_CPU_LIMIT`, `DIND_MEMORY_LIMIT`, and
`DIND_CPU_LIMIT` variables are no longer used and can be removed.

Do not deploy while `compose.yml` still references `ghcr.io/example` or the
all-zero digest.

## Built-in Docker Engine

`compose.yml` sets `DOCKERD_ENABLED=1` and runs the container with
`privileged: true`. The entrypoint then, as root:

1. selects the iptables backend in the same way as the official
   `docker:dind` image (nftables, or legacy iptables when the kernel already
   has legacy rules or nftables is unavailable; set `DOCKER_IPTABLES_LEGACY=1`
   to force legacy);
2. starts `dockerd` through the official `dind` wrapper, which enables cgroup
   v2 nesting, with `--host=unix:///var/run/docker.sock --group=docker` and
   the flags in `DOCKERD_ARGS`;
3. waits until the daemon answers (`DOCKERD_START_TIMEOUT`, default 60
   seconds);
4. starts T3 Code as `user`, a member of the `docker` group, so `docker` and
   `docker compose` work without `sudo` or `DOCKER_HOST`.

On stop, T3 Code is stopped first and `dockerd` second, so the daemon can stop
project containers cleanly within `stop_grace_period`. If `dockerd` exits
unexpectedly, the entrypoint stops T3 Code and exits with status 1, and the
restart policy restarts the container. `dockerd` logs go to the container log
together with T3 Code logs.

Docker data is stored in the `docker_data` volume at `/var/lib/docker`. Do not
start a second container from the same stack with `docker compose run`: two
daemons must never use the same `/var/lib/docker`. Use `docker exec` or the
Portainer console to open more shells.

A plain `docker run` of the image without `DOCKERD_ENABLED=1` does not start
`dockerd` and does not need `--privileged`.

## Migrating from the DinD sidecar

Earlier stacks ran a separate `docker` service (`docker:dind`) and connected
to it over TLS. The single-container stack reuses the existing `docker_data`
volume, so images, build cache, project volumes, and project containers are
kept. The certificate volumes `docker_ca` and `docker_client` are no longer
used.

The new `compose.yml` works only with an image built from this change; an
older image does not start `dockerd`, so `docker` commands in T3 Code fail.
Therefore:

1. After merging this change, do not redeploy either stack until the image
   digest pull request built from it is merged. If a stack sets
   `T3_CODE_IMAGE`, change it to such an image or remove it.
2. In Portainer, stop the stack. This stops the old `docker` service, so it
   cannot use `docker_data` at the same time as the new built-in daemon.
3. Redeploy the stack from Git with **Prune services** enabled, so the
   orphaned `docker` service container is removed. Without that option,
   remove the stopped `<stack>-docker-1` container manually and do not start
   it again.
4. In a T3 Code terminal, run `docker info` and `docker ps -a`, and check
   that project containers and a preview port still work.
5. After both stacks work, optionally remove the unused
   `<stack>_docker_ca` and `<stack>_docker_client` volumes, and the
   `DEV_*_LIMIT` and `DIND_*_LIMIT` stack variables.

## Account onboarding

Open a shell from T3 Code or the Portainer console in each `t3-code` service.
Create and register a different SSH key for each account:

```sh
ssh-keygen -t ed25519 -C "account@example.com"
cat ~/.ssh/id_ed25519.pub
ssh -T git@github.com
```

The private key remains in that stack's `ssh_data` volume. GitHub host keys
are pinned system-wide in the image. Use `gh auth login` separately in each
stack when GitHub API access is needed. OpenCode/provider logins are also done
separately and remain in the stack-specific config and data volumes.

Codex CLI is available as `codex` in the same container. For a remote shell,
sign in with `codex login --device-auth`, then check with `codex login status`.
Run this separately in each stack. Codex settings and authentication are stored
in that stack's `codex_data` volume; do not copy this volume between accounts.

Claude Code is available as `claude`. Run `claude` in a remote shell and follow
the sign-in prompt, separately in each stack. `CLAUDE_CONFIG_DIR` points to
`/home/user/.claude`, so Claude Code settings, authentication, and
`.claude.json` are stored in that stack's `claude_data` volume; do not copy
this volume between accounts.

## VS Code and Zed over SSH

Use T3 Connect or add the stack as a **remote environment** in T3 Code
Desktop. Opening the web UI at a tunneled localhost URL makes T3 treat it
as local, so the remote editor actions are unavailable there.

**Trust boundary.** Every authorized key grants the same access as a T3
terminal, including passwordless sudo inside a privileged container. Treat
this as root access to the Portainer-managed Docker host. Keep the private
key on the Mac. Only the Umbrel loopback address publishes SSH. The Mac
uses the existing Umbrel SSH login as a jump host. The editors share the
stack's CPU and memory limits with T3 Code, Docker and project containers.

1. Merge the image digest update containing SSH support before redeploying.
   Check for a stale `T3_CODE_IMAGE` override. Install VS Code with Remote - SSH
   or Zed on the Mac and confirm that `ssh umbrel@umbrel` works.
2. From the repository root on the Mac run `./scripts/configure-editor-ssh`.
   The script creates or reuses `~/.ssh/t3-editor-ed25519`, adds one Include
   to the top of `~/.ssh/config` and manages `~/.ssh/config.d/t3-editors.conf`.
   Initial connection failures are expected before deployment.
3. In Portainer set the following variables only on the stacks you want to
   enable. Paste the printed public key as a single line. For multiple Macs,
   keep one complete public key per line in the same value. Redeploy each
   selected stack, keeping its named volumes.

   | Variable | Work | Personal |
   | --- | --- | --- |
   | `SSHD_ENABLED` | `1` | `1` |
   | `SSH_HOST_PORT` | `2223` | `2224` |
   | `SSH_AUTHORIZED_KEYS` | work-authorized public keys | personal-authorized public keys |

4. In each container's Portainer console run
   `ssh-keygen -lf /var/lib/t3-ssh/ssh_host_ed25519_key.pub`. Compare the
   fingerprint with the first prompt from `ssh business.local` or
   `ssh personal.local` on the Mac before accepting it. Check `hostname`
   and exit. Rerun the setup script to test both connections without prompts.
5. In the remote T3 thread open a file in VS Code or a folder in Zed. Check
   the absolute path under `/workspace` and the hostname in the editor
   terminal. The first connection may install a remote server. Later
   recreations reuse each stack's own editor and host key volumes.

T3 detects a listener on the container's non-loopback port 22 and uses
`user@<first hostname label>.local` from `T3_ENVIRONMENT_NAME`. The SSH
configuration resolves those names through the jump host without relying
on mDNS. For custom setups, set `PORTAINER_SSH_TARGET`, `BUSINESS_SSH_HOST`,
`PERSONAL_SSH_HOST`, `BUSINESS_SSH_PORT` and/or `PERSONAL_SSH_PORT` when
running the script. Match the names T3 advertises and the ports in Portainer.
Use the same overrides on subsequent runs.

To revoke access, remove the key from `SSH_AUTHORIZED_KEYS` and redeploy.
The outbound GitHub keys in `ssh_data` do not authorize incoming sessions.
Set `SSHD_ENABLED=0` to disable SSH (the default). With an empty key list
the service logs a warning and skips sshd. Disabled stacks can omit
`SSH_HOST_PORT`. Docker then reserves an ephemeral loopback port with no
SSH listener inside the container.

## Connecting

T3 Code is only published on the Umbrel host loopback interface. Example SSH
tunnels:

```sh
# Work T3 Code and the first work preview port
ssh -N \
  -L 3773:127.0.0.1:3773 \
  -L 3000:127.0.0.1:31000 \
  umbrel@umbrel

# Personal T3 Code and the first personal preview port
ssh -N \
  -L 3774:127.0.0.1:3774 \
  -L 3001:127.0.0.1:32000 \
  umbrel@umbrel
```

Use T3 Code's normal pairing flow after opening the tunnel. No static T3 auth
token is stored in Compose.

### T3 Connect environment names

Set `T3_ENVIRONMENT_NAME` in each Portainer stack before deployment. Compose
uses it as the development container's hostname, so Docker recreation does
not change the name to a new container ID.

T3 Code 0.0.44 resolves a Linux environment label from `/etc/machine-info`
(`PRETTY_HOSTNAME`), then `hostnamectl --pretty`, then the system hostname,
then the workspace directory name. This image has no pretty-hostname override,
so the explicit Compose hostname supplies the label. The relay stores the
label from the environment descriptor when the environment link is registered.
After changing the hostname, redeploy and verify that T3 Connect has registered
the new label; a client may need to refresh its environment list.
Recovering an existing managed tunnel alone does not update the relay's saved
label in 0.0.44. Existing installations need a fresh link registration using
the same environment ID, in addition to the hostname change.

The persisted `userdata/environment-id` identifies the environment independently
of its label. Keep the existing T3 state volume when renaming; do not unlink or
create a new environment. References:
[label resolution](https://github.com/pingdotgg/t3code/blob/v0.0.44/apps/server/src/environment/ServerEnvironmentLabel.ts),
[relay registration](https://github.com/pingdotgg/t3code/blob/v0.0.44/infra/relay/src/environments/EnvironmentLinks.ts).

## Project Compose convention

The Docker Engine runs in the same container and filesystem as T3 Code, so
relative project bind mounts under `/workspace` resolve to the same files that
T3 Code sees.

Project services that need remote access must publish to container ports
`30000-30049`. For example:

```yaml
services:
  app:
    ports:
      - "30000:3000"
    user: "1000:1000"
```

The work stack maps container port `30000` to host loopback `31000`; the
personal stack maps it to `32000`. Increment both sides for additional
services. A development server started directly in a T3 Code terminal can use
the same ports, for example by listening on `0.0.0.0:30000`. The SSH tunnel
then maps the selected host-loopback port to any free local port.

Run project containers that write the workspace as UID/GID 1000 whenever
possible. If a project creates root-owned files, repair them with
`sudo chown -R user:user <path>`.

## Base system and privileges

The development image is based on `ubuntu:24.04` (Ubuntu 24.04 LTS). Node 24
is copied from the pinned official Node image. The image does not keep apt
package indexes, so install additional OS packages with
`sudo apt-get update && sudo apt-get install <package>`. Like other files
outside the mounted volumes, they are lost when the container is recreated, so add permanent tools to the
`Dockerfile`.

T3 Code runs as `user` (UID/GID 1000, home `/home/user`). `user` can run any
command as root with `sudo` and no password. `compose.yml` therefore does not
set `no-new-privileges`, because that option blocks `sudo`.

The container runs with `privileged: true` for the built-in Docker Engine.
Together with passwordless `sudo` and membership in the `docker` group, `user`
has root access to the kernel of the Portainer-managed Docker host. This is
the same level of access as before: access to the former privileged DinD
sidecar already allowed `docker run --privileged`.

A container uses the kernel of its Docker host; the image cannot select it.
`uname -r` reports the Umbrel host kernel. Linux 6.8, the Ubuntu 24.04 GA
kernel, is reported only when the host runs Linux 6.8.

The `user` account owns `/home/user` and its contents, including mounted home
configuration and cache volumes. At startup, the entrypoint repairs ownership
of existing home files before starting T3 Code as `user`. Symlink targets
outside the home directory are not changed. This allows user tools to create,
update, and remove files throughout the home directory.

To apply this repair to an existing stack, publish the updated image, merge its
image digest update, and manually redeploy the stack in Portainer. Only the
home subdirectories listed as volumes in `compose.yml` survive recreation;
other home files remain in the container writable layer.

### Migrating from the `node` user

Earlier images ran as `node` and mounted the home volumes under `/home/node`.
The current `compose.yml` mounts the same named volumes under `/home/user`.
The files keep UID 1000, so no data migration is needed.

The new mount paths work only with an image that has the `user` account. An
older image started from the new `compose.yml` runs as `node` and does not see
its SSH keys, Codex login, or configuration. Therefore:

1. After merging the change to `user`, do not redeploy either stack until the
   image digest pull request built from that change is merged.
2. If a stack sets `T3_CODE_IMAGE`, change it to an image built from that
   change, or remove it, before redeploying.

`/home/node` is a symlink to `/home/user`, so absolute paths saved in existing
configuration, such as `IdentityFile /home/node/.ssh/id_ed25519`, still work.
Use `/home/user` in new configuration.

## Persistence and backup

Each stack creates independent named volumes for:

- T3 Code state
- OpenCode state
- Codex settings and authentication
- Claude Code settings and authentication
- user, Git, GitHub CLI, and Docker CLI configuration
- npm download cache
- outbound SSH keys and separate inbound SSH host keys
- VS Code and Zed remote servers (`~/.vscode-server` and `~/.zed_server`)
- workspace files
- Docker Engine data (`/var/lib/docker`)

Back up the application state, user configuration, SSH keys, and workspace.
Treat the npm cache and Docker Engine data as rebuildable caches, and do not copy raw
`/var/lib/docker` while the daemon is running. Projects with durable development
databases should define their own consistent dump and restore procedure.

## Migration from the Web Editor stack

Keep the existing `t3-code` stack unchanged until the new image workflow and
personal stack have passed their acceptance checks. The old stack currently
owns host port `3773`, so stop it before starting the new work stack.

For the safest migration:

1. Back up the old `t3-code-data`, `t3-code-opencode-data`,
   `t3-code-user-config`, and `t3-code-workspace` volumes.
2. Deploy the personal stack on `3774` and verify T3, GitHub SSH, OpenCode,
   Codex, Claude Code, Docker, Compose build/up/down, bind mounts, DNS,
   and one preview tunnel.
3. Stop the old stack without deleting its volumes.
4. Deploy the work stack on `3773` and repeat the acceptance checks.
5. Copy only the old state that belongs to the selected account into the new
   purpose-specific volumes while both old and new services are stopped.
6. Retain the old volumes until both new stacks have been used successfully.

Do not copy the old image or container filesystem. All software is rebuilt
from this directory and published through GHCR.
