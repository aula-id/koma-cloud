# Koma just for you

One server of your own. You sign in with the server's user and password, and Koma gets its own HTTPS
address. No domain and no sign-in service needed.

## You need

- A server with Ubuntu 22.04 or Debian 12, or newer (x86-64). A real or virtual machine, not an LXC or
  OpenVZ container.
- 2 CPUs, 4 GB memory, 50 GB disk.
- [Docker's own packages](https://docs.docker.com/engine/install/): Engine 28 and Compose 2.24.4, or newer.
  Not Docker from snap, and not rootless.
- Ports 80 and 443 open from the internet. Check the firewall at your provider too.

## Install

The folder must be `/opt/koma`.

```sh
sudo git clone https://github.com/aula-id/koma-cloud /opt/koma
cd /opt/koma
sudo ./koma setup --standalone
```

At the end it shows your address and a code that signs you in once. After that:

1. Open the address, and sign in with the server's user and password (`root`, or a user who may use
   `sudo`). No password, or it does not work? `sudo ./koma login` shows a new code.
2. Make an API key at [koma.run](https://koma.run/dash/apikeys), and paste it in Settings, Models.

**Keep a copy of your secrets**, away from the server. Without them the stored data is lost:

```sh
sudo tar -czf koma-secrets.tar.gz secrets .env standalone.yml front
```

## Every day

In `/opt/koma`:

```sh
sudo ./koma status     # what runs, and what is wrong
sudo ./koma update     # the newest version; the update page in Koma does the same
sudo ./koma back       # one version back
sudo ./koma backup     # the database, into ./backups
```

Your own settings go into `.env`. An update writes `docker.yml` and `standalone.yml` anew.

## Your own domain

```sh
sudo ./koma address name koma.example.com
```

It shows the DNS record to make, waits for it and gets the certificate. Then open the link it shows, and
sign in at the new address within 15 minutes; else Koma goes back by itself.

## If something is wrong

- **The page does not open:** most often a firewall at your provider. Open ports 80 and 443.
- **The address starts with `http`:** no certificate came, and nothing is protected yet. Open both ports,
  then `sudo ./koma address retry`.
- **Your server knows only a private address** (`10.x`, `172.16.x`, `192.168.x`):
  `sudo ./koma address ip <public address>`.
- **Setup stopped halfway:** run `sudo ./koma setup --standalone` again. It keeps the secrets.
- **An update or a new address stopped halfway:** `sudo ./koma start`.
