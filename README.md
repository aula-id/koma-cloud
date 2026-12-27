# Koma Cloud

Work with an AI model on your source code, in the browser, on your own server.

- **Chat with your repository.** Connect any Git server, ask, and review each change before it is
  pushed.
- **Check your code** for security problems.
- **Run code safely.** In your own browser (Python, JavaScript, PHP, Ruby, SQL and more, with a live
  preview), or builds and tests in a sandbox on the server (gVisor).
- **Your sign-in, your models, your data.** One Linux server, one database, no telemetry.

| | [Solo](#solo) | [Without downtime](#without-downtime) |
|---|---|---|
| For | you, or a small group | a company |
| What you use | a few `docker run` commands | the script `koma` and `docker.yml` |
| Updates | a few seconds of pause | no pause, and one step back |
| Runs code | in the browser | in the browser, or in a sandbox on the server |
| Server | a small one: about 100 MB of memory when idle | 4 CPUs, 16 GB memory, 50 GB disk |

**Both need** a Linux server (x86-64) with Docker, a domain name that points at it with ports 80
and 443 open, and a sign-in provider (OpenID Connect), such as Keycloak. Make a client there with the
redirect address `https://<your domain>/api/callback`, and let it send two fields with the sign-in:

| Field | What it is |
|---|---|
| `koma_model_address` | your model service, OpenAI style, as `https://api.example.com/v1` |
| `koma_model_key` | the key for it |

## Solo

**1. Your settings.** Change the first three lines, and the secret at the end.

```sh
mkdir -p ~/koma/secrets && cd ~/koma
cat > koma.env <<'EOF'
KOMA_PUBLIC_URL=https://koma.example.com
KOMA_OIDC_ISSUER=https://id.example.com
KOMA_OIDC_CLIENT_ID=koma
KOMA_MODEL_ADDRESS_FIELD=koma_model_address
KOMA_MODEL_KEY_FIELD=koma_model_key
KOMA_OIDC_CLIENT_SECRET_FILE=/secrets/oidc_client_secret
KOMA_MAIN_KEYS_FILE=/secrets/main_keys
KOMA_GIT_KEYS_FILE=/secrets/git_keys
KOMA_DATABASE_WEB_PASSWORD_FILE=/secrets/db_web_password
KOMA_DATABASE_WORK_PASSWORD_FILE=/secrets/db_work_password
KOMA_DATABASE_GIT_PASSWORD_FILE=/secrets/db_git_password
KOMA_DATABASE_LIVE_PASSWORD_FILE=/secrets/db_live_password
KOMA_TRUSTED_PROXIES=172.31.246.10
EOF
printf '%s' 'your-client-secret' > secrets/oidc_client_secret
```

**2. Start it.** Paste this as it is; only the domain in the last line is yours.

```sh
koma() { docker run --user "$(id -u):$(id -g)" --env-file koma.env -v "$PWD/secrets:/secrets" \
  -v koma-solo-socket:/run/postgresql "$@"; }
image=ghcr.io/aula-id/koma-cloud:latest
docker network create --subnet 172.31.246.0/24 koma-solo

# the passwords and keys, then the database
koma --rm $image new-secrets /secrets
docker run -d --name koma-solo-db --restart unless-stopped --network none \
  -v koma-solo-data:/var/lib/postgresql/data -v koma-solo-socket:/var/run/postgresql \
  -v "$PWD/secrets/postgres_admin_password:/admin:ro" \
  -v "$PWD/secrets/roles.sql:/docker-entrypoint-initdb.d/roles.sql:ro" \
  -e POSTGRES_PASSWORD_FILE=/admin -e POSTGRES_INITDB_ARGS=--auth-local=scram-sha-256 \
  postgres:16-alpine
koma --rm -e KOMA_DATABASE_OWNER_PASSWORD_FILE=/secrets/db_owner_password $image migrate

# Koma, and HTTPS in front of it
koma -d --name koma-solo --restart unless-stopped --network koma-solo $image
docker run -d --name koma-solo-https --restart unless-stopped --network koma-solo \
  --ip 172.31.246.10 -p 80:80 -p 443:443 -v koma-solo-certs:/data \
  caddy:2-alpine caddy reverse-proxy --to koma-solo:8080 --from koma.example.com
```

Open your domain and sign in. **Keep a copy of `~/koma/secrets`:** without it the stored data is
lost.

**Update.** In `~/koma`, with `koma` and `image` from step 2:

```sh
docker pull $image
koma --rm -e KOMA_DATABASE_OWNER_PASSWORD_FILE=/secrets/db_owner_password $image migrate
docker rm -f koma-solo
koma -d --name koma-solo --restart unless-stopped --network koma-solo $image
```

## Without downtime

Needs Docker Engine 28 and Compose 2.24 or newer.

```sh
git clone https://github.com/aula-id/koma-cloud
cd koma-cloud
sudo ./koma setup     # asks for your settings, makes the secrets, gets the images
sudo ./koma start
```

Every day:

```sh
sudo ./koma status
sudo ./koma backup
sudo ./koma update           # the newest version: nobody is cut off
sudo ./koma back             # one version back
```

`setup` takes the newest version and writes its number to `.env`. The other settings
are at the top of [docker.yml](docker.yml). **Keep a copy of `secrets/`:** without it the stored data
is lost.

**Want it done for you?** We set up Koma Cloud on your server, with the full guide, updates and
help: https://koma.run

## Images

| Image | What it is |
|---|---|
| `ghcr.io/aula-id/koma-cloud` | the program |
| `ghcr.io/aula-id/koma-code-executor` | runs people's code, each job in a sandbox |
| `ghcr.io/aula-id/koma-helper` | files for a Koma that signs in with the server's own password; never run by hand |

Each version has its own tag; `latest` is the newest.
`checksums/` holds the SHA-256 of each release since 1.0.6.

## Licence

Free to use for yourself or your own organisation. **Not open source**: this repository holds no
source code. To offer it to others as a service you need an agreement with us. See
[LICENSE.md](LICENSE.md).

The Koma desktop app and command line are open source and live in
[aula-id/koma](https://github.com/aula-id/koma).
