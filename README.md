# pg-cloud-sql-proxy

Open `psql` on a Cloud SQL for PostgreSQL instance with IAM database authentication. All the tools run in a rootless container.

You log in to Google inside the container. The OAuth token stays in a `tmpfs` (memory) mount of the container. Before the container stops, it revokes the token at Google, so a copy of the token is no longer valid. The container writes nothing to `~/.config/gcloud` on the host, and it uses no volume.

## Usage

The image is available for `linux/amd64` and `linux/arm64`. Podman accepts the same commands.

### Open `psql` (default)

```bash
docker run -it --rm \
  --cap-drop ALL --security-opt no-new-privileges \
  --tmpfs /home/app/.config \
  -e CONNECTION_NAME='my-project:my-region:my-instance' \
  -e DB_USER='me@my-company.com' \
  -e DB_NAME='my-database' \
  robsonpeixoto/pg-cloud-sql-proxy
```

1. The container prints a Google login URL.
2. Open the URL in your browser and log in.
3. Copy the verification code from the browser into the terminal.
4. `cloud-sql-proxy` starts in the background. Then `psql` opens.
5. As soon as `psql` logs in, the container revokes the Google token. The open `psql` session continues to work.
6. Exit `psql`. The proxy stops, and the container stops.

Arguments after `psql` go to `psql`. For example, to run one query, end the command with `robsonpeixoto/pg-cloud-sql-proxy psql -c 'select 1'`.

### Run only the proxy

Use this mode for GUI clients, or for a `psql` on the host:

```bash
docker run -it --rm \
  --cap-drop ALL --security-opt no-new-privileges \
  --tmpfs /home/app/.config \
  -p 127.0.0.1:5432:5432 \
  -e CONNECTION_NAME='my-project:my-region:my-instance' \
  robsonpeixoto/pg-cloud-sql-proxy proxy
```

Log in as in the steps above. Then connect from another terminal, without a password:

```bash
psql 'host=127.0.0.1 port=5432 user=me@my-company.com dbname=my-database'
```

- This mode does not need `DB_USER` or `DB_NAME`. The client sends them.
- The port inside the container is always `5432`. For a different host port, change only the first number, for example `-p 127.0.0.1:6543:5432`.
- Keep `127.0.0.1` in `-p`. The proxy adds the IAM token itself, so while the container runs, any process that reaches the port can log in as you without a password.
- `Ctrl-C` stops the proxy and revokes the token.

### Why `--tmpfs`

gcloud writes the token to `/home/app/.config/gcloud/application_default_credentials.json`. Without `--tmpfs`, this file goes to the writable layer of the container, which is a directory on the disk of the host. With rootless Docker or Podman, your host user owns that directory. Any process that runs as your user, an AI agent for example, can then read the token without `docker exec`.

With `--tmpfs`, the file stays in memory, in the mount namespace of the container. It never goes to the disk, and Docker discards it when the container stops.

`--tmpfs` does not stop a process that can run `docker exec` or `docker cp`: such a process controls the container. To protect the token from an AI agent, do not let the agent use Docker or Podman.

### The token works for one login only

In `psql` mode, the token is valid only until `psql` logs in. Cloud SQL checks the token at each login, so the container cannot revoke it earlier. A `psqlrc` file runs the revoke, because `psql` reads this file only after a successful login. The open session does not need the token again. A new login in the same container fails, for example `\c` or the reconnect after a lost connection. To connect again, start a new container.

`psql -X` does not read the `psqlrc` file. Then the token stays valid until `psql` exits, as in the `shell` and `proxy` modes. These modes open more than one connection, so they revoke the token only when they stop.

The container also revokes the token when `docker stop` stops it. It cannot revoke the token after `docker kill` (`SIGKILL`). If the revoke fails, for example without network access, the container deletes the local token and prints a warning. Then revoke the access yourself at <https://myaccount.google.com/connections>.

Each `docker run` creates a new, empty container, so it always asks for a login.

### Modes

Put the mode and its arguments after the image name:

| Arguments | What it does |
| --- | --- |
| `psql -c 'select 1'` | Opens `psql` (the default mode). Extra arguments go to `psql` |
| `shell` | Opens `bash` with the proxy running and the `PG*` variables set. `psql` uses these variables |
| `proxy` | Runs [only the proxy](#run-only-the-proxy) |

## Environment variables

| Variable | Meaning |
| --- | --- |
| `CONNECTION_NAME` | `PROJECT:REGION:INSTANCE` |
| `DB_USER` | IAM database user, usually your Google email. Not needed in `proxy` mode |
| `DB_NAME` | Database name. Not needed in `proxy` mode |
| `PRIVATE_IP` | `true` (default) adds `--private-ip`. Then the host must reach the VPC, for example through a VPN |

## Is a login before `cloud-sql-proxy` necessary?

Yes. The proxy always needs a Google credential. The proxy (v2.28.2) accepts these sources:

| Source | Works with `--auto-iam-authn` for a user account? |
| --- | --- |
| Application Default Credentials (`gcloud auth application-default login`) | Yes. This project uses this source, inside the container |
| `--gcloud-auth` (credentials from `gcloud auth login`) | No. The proxy refuses it: `cannot use --auto-iam-authn with --gcloud-auth`. The proxy also marks this flag as legacy |
| `--token` + `--login-token` | Yes, but both tokens expire after about one hour. The proxy cannot refresh them |
| `--credentials-file` / `--json-credentials` | Only for a service account key, not for your own user |
| `--impersonate-service-account` | Logs in as the service account, not as you. It also needs base credentials |

As a result, you cannot skip the login. You can only move it to a different place. This project runs the login in the container with `--no-launch-browser`. This flag prints a URL and reads the code from the terminal. For this reason, the container needs `--interactive --tty`.

The login asks only for the scopes the proxy needs: `cloud-platform` and `sqlservice.login`. gcloud refuses a login without `cloud-platform`, so the token still gives access to all of Google Cloud as you, not only to Cloud SQL. The revoke after the login limits how long a copied token is valid.

```mermaid
sequenceDiagram
    actor You
    participant C as Container (uid 10001)
    participant G as Google OAuth
    participant P as cloud-sql-proxy
    participant DB as Cloud SQL
    You->>C: docker run -it
    C->>You: login URL
    You->>G: log in with the browser
    G->>You: verification code
    You->>C: paste the code
    C->>C: store ADC in the tmpfs at /home/app/.config/gcloud
    C->>P: start in the background
    P->>DB: TLS tunnel, IAM login token as password
    C->>C: psql logs in, then reads its psqlrc
    C->>G: revoke the ADC refresh token
    C->>You: psql prompt
    You->>C: \q
    C->>P: stop
    C->>C: stop the container
```
