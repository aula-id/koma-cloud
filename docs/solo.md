# Koma on a small server

For you, or a small group: a few `docker run` commands in place of the script `koma`. An update pauses
Koma for a few seconds, and code runs in your browser, not on the server. Koma needs about 100 MB of
memory when idle.

You need the same things as in the [README](../README.md#what-you-need). The script `koma` is not needed.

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
