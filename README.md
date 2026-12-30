# Koma Cloud

Work with an AI model on your source code, in the browser, on your own server.

- **Chat with your repository.** Connect any Git server, ask, and review each change before it is pushed.
- **Check your code** for security problems.
- **Run code safely**, in a sandbox on the server or in your own browser.
- **Your sign-in, your models, your data.** One Linux server, one database, no telemetry.

## Just for you

A server with Ubuntu or Debian and Docker is enough. You sign in with the server's own password:

```sh
sudo git clone https://github.com/aula-id/koma-cloud /opt/koma
cd /opt/koma
sudo ./koma setup --standalone
```

**[The guide for one person](docs/standalone.md)** has the rest, in one page.

## For a team

You need:

1. **A Linux server** (x86-64) with 2 CPUs, 2 GB memory and 40 GB disk, Docker Engine 28 and Compose
   2.24 or newer. Take more memory if people run big builds on the server.
2. **A domain name** that points at it, with ports 80 and 443 open. Koma gets its own HTTPS certificate.
3. **A sign-in service** with OpenID Connect, yours or a product. Make a client with the redirect address
   `https://<your domain>/api/callback`.
4. **An AI model service** with an OpenAI-style API.

Your sign-in service sends two fields with each sign-in, so each person uses their own key:

| Field | What it is |
|---|---|
| `koma_model_address` | your model service, as `https://api.example.com/v1` |
| `koma_model_key` | the API key or token of this person |

**[Koma sign-in guide (PDF)](docs/koma-sign-in.pdf)** explains all of it: every endpoint with examples,
three ways to give each person a key, and tests to run.

### Install

```sh
git clone https://github.com/aula-id/koma-cloud
cd koma-cloud
sudo ./koma setup     # asks for your settings, makes the secrets, gets the images
sudo ./koma start
```

Open your domain and sign in. **Keep a copy of `secrets/`:** without it the stored data is lost.

### Every day

```sh
sudo ./koma status    # what runs, and what is wrong
sudo ./koma backup    # the database, into ./backups
sudo ./koma update    # the newest version, nobody is cut off
sudo ./koma back      # one version back
```

All settings are at the top of [docker.yml](docker.yml).

## More

- **A small group with a sign-in service:** [one file and `docker compose up -d`](docs/solo.md).
- **Want it done for you?** We set up Koma Cloud on your server, with updates and help: https://koma.run
- **Images:** `ghcr.io/aula-id/koma-cloud` (the program), `koma-code-executor` (runs code in a sandbox)
  and `koma-helper` (only for a Koma that signs in with the server's own password). Each version has its
  own tag, and [checksums/](checksums) holds the SHA-256 of each release since 1.0.6.

## Licence

Free to use for yourself or your own organisation. **Not open source**: this repository holds no source
code. To offer it to others as a service you need an agreement with us. See [LICENSE.md](LICENSE.md).

The Koma desktop app and command line are open source: [aula-id/koma](https://github.com/aula-id/koma).
