# Koma on a small server

For a small group with a sign-in service: one file, one command. Only you? Take
[Koma just for you](standalone.md). Code runs in your browser, not on the server, and an
update pauses Koma for a few seconds.

You need the same things as in the [README](../README.md#for-a-team).

**Start.** Get the file, and change the four values at its top:

```sh
mkdir -p ~/koma && cd ~/koma
curl -fsSLO https://raw.githubusercontent.com/aula-id/koma-cloud/main/solo/compose.yml
nano compose.yml
docker compose up -d
```

Open your address and sign in. **Keep a copy of `~/koma/secrets`** (`sudo cp -a`): without it the
stored data is lost.

**Update.** In `~/koma`:

```sh
docker compose pull && docker compose up -d
```

**Something is wrong?** `docker compose logs koma` says what.

**Did you start Koma with the older `docker run` commands?** Your data stays. In `~/koma`, get the new
file and change its four values, then:

```sh
docker rm -f koma-solo koma-solo-https koma-solo-db && docker network rm koma-solo
docker compose up -d
```

Three warnings that a volume "already exists" are normal here.
