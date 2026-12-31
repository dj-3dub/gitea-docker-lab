# Operations

![make status](screenshots/terminal-make-status.png)

## Day to day

| Task | Command |
|---|---|
| Start / converge | `make up` |
| Stop (keep data) | `make down` |
| Status | `make status` |
| Logs | `make logs` or `make logs SERVICE=db` |
| Health | `make health` |
| Shell in Gitea | `make shell` (then `gitea admin ...` commands) |
| SQL shell | `make db-shell` |
| What would change? | `make plan` |

## Changing settings

Edit `.env`, then run `make plan` to preview and `make up` to apply. Terraform replaces only the containers whose settings changed. The data volumes are never touched.

Example: to keep the web UI off the LAN, set `GITEA_HTTP_BIND=127.0.0.1`, then run `make plan` (one container replaced) and `make up`.

## Upgrading Gitea

`make check-updates` shows which pinned versions are behind. A weekly CI job also opens (or updates) a GitHub issue when something is out of date, and closes it once everything is current.

1. Read the [Gitea release notes](https://blog.gitea.com/) for breaking changes. Gitea moved from 1.x to a new numbering scheme after 1.27 (28.0.0, 28.1.0, …), so 1.27 → 28 is a major upgrade.
2. Set `GITEA_VERSION` in `.env`. To change the repository's default for new installs too, update every place `git grep -nF '<old version>'` finds.
3. Run `make plan` to confirm that only the Gitea image and container change.
4. Run `make update`. It takes a backup and then applies. Gitea runs its database migrations on startup.
5. `make health`

To roll back, set the old version, run `make up`, then `make restore BACKUP=<backup from step 4>`. Gitea migrations are not reversible, so restoring the backup is the only way back.

After a major upgrade, that `make up` is expected to fail after about 3 minutes with `container failed to be in healthy state`: the old Gitea refuses to open the newer database and leaves it unchanged. Continue with `make restore`, then run `make up` once more: Terraform marked the container as failed and replaces it.

### Example: Gitea 28.5.0 → 29.0.0 (tested)

`make update` replaced only the Gitea image and container. Gitea ran its database migrations (358–395) on startup, and every repository, issue, comment, label, reaction, pull request, release and wiki page was unchanged afterwards. Cloning over HTTP and SSH still worked with the same host key. Rolling back to 28.5.0 as described above was tested too.

The lab's own settings need no changes, but some of Gitea 29's breaking changes can affect the people and scripts using it:

- API tokens in URLs (`?token=` or `?access_token=`) are ignored. Send an `Authorization: token <token>` header instead.
- `GET /repos/{owner}/{repo}/pulls` lists only open pull requests unless `state=all` is given.
- DSA SSH keys no longer work.
- The login cookies were renamed, so everyone has to sign in again.
- An hourly `repo_maintenance` job replaces `git_gc_repos`. Its first run repacks most active repositories, so expect some extra load.
- SSH in the 29.0.0 image is [reported broken](https://github.com/go-gitea/gitea/issues/41305) on hosts with very old kernels, such as Synology DSM 7.4 (kernel 4.4).

Warnings about nullable columns in the `reaction` table are a [known Gitea issue](https://github.com/go-gitea/gitea/issues/41291).

### Example: Gitea 1.27.3 → 28.4.0 (tested)

`make plan` showed only the Gitea image and container being replaced. `make update` took a backup, Gitea ran its database migrations (343–350) on startup, and every repository, issue, comment, label and commit was unchanged afterwards. Gitea 28's two breaking changes don't affect this lab: the git egress proxy only matters if you set migration or webhook host lists, and Actions run retention only matters if you use Gitea Actions.

## Upgrading PostgreSQL

**Minor versions** (19.0 → 19.1): set `POSTGRES_VERSION=19.1-alpine` in `.env` and run `make update`. `make check-updates` shows when there is one. `make update` always pulls the images first, so a floating tag such as `19-alpine` is refreshed too; `make up` alone does not do that.

**Major versions** (17 → 19) can't read an older data directory, so they need a dump and restore:

```bash
# 1. set POSTGRES_VERSION=19.0-alpine in .env
make upgrade-postgres
```

The script:

1. Records row counts (repositories, users, issues, comments, labels).
2. Takes a normal backup.
3. Rebuilds **only** the database container and its volume on the new version.
4. Restores the backup.
5. Fails loudly if the counts differ.

Downtime is about a minute. Keep the backup it names until you're happy.

If you change `POSTGRES_VERSION` to a new major and run plain `make up`, `make up` **refuses**. Otherwise Postgres would start an empty database, and Gitea would come up looking empty. The message tells you to use `make upgrade-postgres`.

**Rolling back** needs the backup taken before the upgrade, because an older `pg_restore` can't read a newer dump:

```bash
# set POSTGRES_VERSION back to 17-alpine in .env
make upgrade-postgres BACKUP=backups/<stamp from the upgrade>
```

Before deleting anything, the script checks that backup (checksums, and that the target version can load it) and takes a local backup of the current state. Changes made after the backup you roll back to are only in that new backup.

Both directions are tested, along with the refusal in `make up`. CI rehearses the 17 → 19 upgrade and the rollback on every PR.

## Rotating secrets

- **`gitea_secret_key`**: don't rotate it. Gitea uses it to encrypt stored 2FA secrets and tokens, and data encrypted with the old key becomes unreadable.
- **`postgres_password`**: change it inside Postgres first, then in the file, then restart both containers:
  ```bash
  new=$(openssl rand -hex 24)
  docker exec gitea-lab-db psql -U gitea -d gitea -c "ALTER USER gitea PASSWORD '$new';"
  printf '%s' "$new" > secrets/postgres_password
  make restart
  ```
- **`restic_password`**: use `restic key add` / `restic key remove` against the repository, not a new file.

## Users

Registration is off by default (`GITEA_DISABLE_REGISTRATION=true`). Create users in **Site Administration › User Accounts**, or from the CLI:

```bash
docker exec -u git gitea-lab-gitea gitea admin user create --username alice --email alice@example.com --random-password
```

![Site administration](screenshots/gitea-site-admin.png)

## Deploying to another host (Ansible)

1. Add the host to `ansible/inventory/hosts.ini`, for example `gitea01 ansible_host=192.168.1.50 ansible_user=deploy`.
2. Run `make bootstrap` locally to create the `.env` that will be copied.
3. Run `make ansible-check ANSIBLE_ARGS=-K` (dry run), then `make ansible-deploy ANSIBLE_ARGS=-K`.

The role installs Docker if it's missing, copies the Makefile, scripts, Terraform files and `.env` to `/opt/gitea-lab`, and runs `make up` **on the host**. Terraform uses the host's own Docker engine there, and the host keeps its own state file. The role then waits for `/api/healthz` and creates the admin. Defaults are in `ansible/roles/project_host/defaults/main.yml`; overrides go in `ansible/inventory/group_vars/all.yml`.

## Troubleshooting

| Symptom | Check |
|---|---|
| `make up` times out waiting for health | `make logs`. A changed `secrets/postgres_password` after the database volume was created is the usual cause. The password is only applied on first creation (see "Rotating secrets"). |
| `make health` reports drift | `make plan` shows what differs. `make up` puts it back. |
| `permission denied ... docker.sock` | Your user isn't in the `docker` group. Run `make install`, then log in again. |
| Clone URLs show `localhost` | Set `GITEA_ROOT_URL` / `GITEA_SSH_DOMAIN` in `.env`, then run `make up`. |
| Files in volume owned by the wrong user | `USER_UID` / `USER_GID` in `.env` should match `id -u` / `id -g` |
