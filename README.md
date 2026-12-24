# Koma Cloud

Work with an AI model on your source code, in the browser, on your own server.

- **Chat with your repository.** Connect any Git server, ask, and review each change before it is
  pushed.
- **Run code safely.** Builds and tests run in a sandbox of their own (gVisor), away from the
  server and from other people.
- **Check your code** for security problems.
- **Your sign-in, your models.** People sign in with your OpenID Connect provider. Each person
  uses the model address and key that you give them.
- **Your data stays with you.** One Linux server, one database, no telemetry.

## Images

| Image | What it is |
|---|---|
| `ghcr.io/aula-id/koma-server` | the program |
| `ghcr.io/aula-id/koma-runner` | runs people's code, each job in a sandbox |

For Linux on x86-64. Each version and its checksums are under Releases.

## Set it up

We deliver Koma Cloud ready to run: the setup for your server, the guide, updates without a stop,
and help. Write to us at https://koma.run.

## Licence

Free to use for yourself or your own organisation. **Not open source**: this repository holds no
source code. To offer it to others as a service you need an agreement with us. See
[LICENSE.md](LICENSE.md).

The Koma desktop app and command line are open source and live in
[aula-id/koma](https://github.com/aula-id/koma).
