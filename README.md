# pg-cloud-sql-proxy

Open `psql` on a Cloud SQL for PostgreSQL instance with IAM database authentication. All the tools run in a rootless container.

You log in to Google inside the container. The OAuth token stays in the filesystem of the container. When you delete the container (`docker rm`, or `--rm` on exit), Docker deletes the token too. The container writes nothing to `~/.config/gcloud` on the host, and it uses no volume.

## Usage

```bash
docker run -it --name my-db-access \
  --cap-drop ALL --security-opt no-new-privileges \
  -e CONNECTION_NAME='my-project:europe-west1:my-instance' \
  -e DB_USER='me@my-company.com' \
  -e DB_NAME='my-database' \
  robsonpeixoto/pg-cloud-sql-proxy
```

The image is available for `linux/amd64` and `linux/arm64`.

1. The container prints a Google login URL.
2. Open the URL in your browser and log in.
3. Copy the verification code from the browser into the terminal.
4. `cloud-sql-proxy` starts in the background. Then `psql` opens.
5. Exit `psql`. The proxy and the container stop.

To connect again without a new login, restart the same container:

```bash
docker start -ai my-db-access
```

`docker run` always creates a new, empty container, so it always asks for a login. If a container with the name `my-db-access` already exists, `docker run` fails.

`docker start` keeps the filesystem of the container and its Google login. On each start, the entrypoint tries to get an access token with the stored login. If the entrypoint gets a token, it skips the login. If the login is expired or revoked, the entrypoint asks you to log in again.

To delete the container and its token:

```bash
docker rm my-db-access
```

### Modes

Put the mode and its arguments after the image name:

| Arguments | What it does |
| --- | --- |
| `psql -c 'select 1'` | Opens `psql` (the default mode). Extra arguments go to `psql` |
| `pgcli` | Opens `pgcli`, with autocompletion and syntax highlighting. Extra arguments go to `pgcli` |
| `shell` | Opens `bash` with the proxy running and the `PG*` variables set. `psql` and `pgcli` both use these variables |
| `proxy` | Runs only the proxy, for GUI clients. To connect from the host, add `-p 127.0.0.1:5432:5432` |

Podman accepts the same commands.

## Environment variables

| Variable | Meaning |
| --- | --- |
| `CONNECTION_NAME` | `PROJECT:REGION:INSTANCE` |
| `DB_USER` | IAM database user, usually your Google email |
| `DB_NAME` | Database name |
| `PROXY_PORT` | Port of the proxy inside the container (default `5432`) |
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
    C->>C: store ADC in /home/app/.config/gcloud
    C->>P: start in the background
    P->>DB: TLS tunnel, IAM login token as password
    C->>You: psql prompt
    You->>C: \q
    C->>C: stop the proxy and the container
```

## Isolation

- The container runs as UID 10001, never as root. It also works with rootless Docker or Podman.
- `tini` is PID 1. The image does not use systemd.
- The image needs no Linux capabilities. Thus the example `docker run` drops all of them (`--cap-drop ALL`).
- The example also blocks privilege escalation (`--security-opt no-new-privileges`).
- The image contains `gcloud`, `cloud-sql-proxy`, `psql` and `pgcli`. The container installs nothing at run time.

### Limits of this isolation

CAUTION: Do not give an AI agent access to Docker while a session is open. A process with access to the Docker socket can read the token with `docker exec` or `docker cp`.

CAUTION: When you are done, run `docker rm` on the container. A stopped container keeps the token on disk, and `docker cp` can read it.

CAUTION: In `proxy` mode, publish the port on `127.0.0.1` only. Any process that can reach the port can connect as you, without a password. The `psql`, `pgcli` and `shell` modes do not publish a port.

## Publishing

`.github/workflows/cd.yaml` runs ShellCheck, then builds the image for `linux/amd64` and `linux/arm64`. For a pull request, the workflow only builds the image. For other events, the workflow pushes the image to Docker Hub as `robsonpeixoto/pg-cloud-sql-proxy`:

| Event | Tags |
| --- | --- |
| Push to `main` | `latest`, `sha-<short-sha>` |
| Push of tag `v1.2.3` | `1.2.3`, `1.2`, `sha-<short-sha>` |

The repository needs the `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN` secrets.
