# pg-cloud-sql-proxy

Open `psql` on a Cloud SQL for PostgreSQL instance with IAM database authentication. All of it runs in a rootless container.

The Google login happens inside the container. The OAuth token stays in the container's filesystem and is deleted with the container (`docker rm`, or on exit with `--rm`). Nothing is written to `~/.config/gcloud` on the host, and no volume is mounted.

## Usage

```bash
docker run -it --name my-db-access \
  --cap-drop ALL --security-opt no-new-privileges \
  -e CONNECTION_NAME='my-project:europe-west1:my-instance' \
  -e DB_USER='me@my-company.com' \
  -e DB_NAME='my-database' \
  robsonpeixoto/pg-cloud-sql-proxy
```

The image is published for `linux/amd64` and `linux/arm64`.

1. The container prints a Google sign-in URL.
2. Open it in your browser, sign in, and paste the verification code back into the terminal.
3. `cloud-sql-proxy` starts in the background, and `psql` opens.
4. Exit `psql`. The proxy and the container stop.

To connect again without a new login, restart the same container:

```bash
docker start -ai my-db-access
```

`docker run` always creates a new, empty container, so it always asks for a login, and it fails if the name `my-db-access` is already in use. `docker start` keeps the container's filesystem and its Google login. On each start, the entrypoint tries to get an access token with the stored login. If that works, it skips the login. If the login has expired or was revoked, it asks you to log in again.

To delete the container and its token:

```bash
docker rm my-db-access
```

### Modes

Put the mode and its arguments after the image name:

| Arguments | What it does |
| --- | --- |
| `psql -c 'select 1'` | Passes the extra arguments to `psql` |
| `pgcli` | Opens `pgcli` instead of `psql`, with autocompletion and syntax highlighting. Extra arguments go to `pgcli` |
| `shell` | Opens `bash` with the proxy running and `PG*` variables set. `psql` and `pgcli` both use them |
| `proxy` | Runs only the proxy, for GUI clients. Add `-p 127.0.0.1:5432:5432` to reach it from the host |

Podman accepts the same commands.

## Environment variables

| Variable | Meaning |
| --- | --- |
| `CONNECTION_NAME` | `PROJECT:REGION:INSTANCE` |
| `DB_USER` | IAM database user, usually your Google email |
| `DB_NAME` | Database name |
| `PROXY_PORT` | Port of the proxy inside the container (default `5432`) |
| `PRIVATE_IP` | `true` adds `--private-ip` (default). With it, the host must reach the VPC, for example through a VPN |

## Is a login before `cloud-sql-proxy` required?

Yes, some Google credential is always required. The proxy (v2.28.2) accepts these sources:

| Source | Works with `--auto-iam-authn` for a user account? |
| --- | --- |
| Application Default Credentials (`gcloud auth application-default login`) | Yes. This project uses it, inside the container |
| `--gcloud-auth` (credentials from `gcloud auth login`) | No. The proxy refuses it: `cannot use --auto-iam-authn with --gcloud-auth`. The flag is also marked legacy |
| `--token` + `--login-token` | Yes, but both tokens expire after about one hour, and the proxy cannot refresh them |
| `--credentials-file` / `--json-credentials` | Only for a service account key, not for your own user |
| `--impersonate-service-account` | Logs in as the service account, not as you. It also needs base credentials |

So the login cannot be skipped. It can only be moved: here it runs in the container with `--no-launch-browser`, which prints a URL and reads the code back. This is why the container needs `--interactive --tty`.

```mermaid
sequenceDiagram
    actor You
    participant C as Container (uid 10001)
    participant G as Google OAuth
    participant P as cloud-sql-proxy
    participant DB as Cloud SQL
    You->>C: docker run -it
    C->>You: sign-in URL
    You->>G: sign in in the browser
    G->>You: verification code
    You->>C: paste the code
    C->>C: store ADC in /home/app/.config/gcloud
    C->>P: start in the background
    P->>DB: TLS tunnel, IAM login token as password
    C->>You: psql prompt
    You->>C: \q
    C->>C: stop the proxy and the container
```

## Isolation

- The image runs as UID 10001, never root. It also works with rootless Docker or Podman.
- `tini` is PID 1. There is no systemd.
- The image needs no Linux capabilities, so the example `docker run` drops them all (`--cap-drop ALL`) and blocks privilege gain (`--security-opt no-new-privileges`).
- The image contains `gcloud`, `cloud-sql-proxy`, `psql` and `pgcli`, so nothing is installed at run time.

## Publishing

`.github/workflows/cd.yaml` runs ShellCheck, then builds the image for `linux/amd64` and `linux/arm64`. On a pull request it only builds. Other events push the image to Docker Hub as `robsonpeixoto/pg-cloud-sql-proxy`:

| Event | Tags |
| --- | --- |
| Push to `main` | `latest`, `sha-<short-sha>` |
| Push of tag `v1.2.3` | `1.2.3`, `1.2`, `sha-<short-sha>` |

The repository needs the `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN` secrets.

Limits of this isolation:

- A process that can use the Docker socket on your host, an AI agent included, can still run `docker exec` or `docker cp` on the running container and read the token. Do not give an agent Docker access while a session is open.
- A stopped container that you keep for `docker start` still holds the token on disk, and `docker cp` can read it. Run `docker rm` on the container when you are done.
- In `proxy` mode, any process that can reach the published port can connect as you, without a password. Publish it on `127.0.0.1` only. Use the `psql` or `shell` mode when you can.
