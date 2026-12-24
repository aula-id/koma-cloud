# Koma Cloud

Work with an AI model on your source code, in the browser, on your own server.

- **Chat with your repository.** The model reads the code, explains it and changes it. You see
  every change before it goes to a branch.
- **Run code safely.** Each run gets a sandbox of its own (gVisor), and it is gone afterwards.
- **Check code.** Find security problems, with the place in the code and what to do.
- **Your sign-in, your model.** Works with any OpenID Connect provider and any model service
  that speaks the OpenAI interface.
- **Your server, your data.** One Linux server with Docker.

## Images

| Image | What it is |
|---|---|
| `ghcr.io/aula-id/koma-server` | Koma itself |
| `ghcr.io/aula-id/koma-runner` | runs people's code, each job in a sandbox |

For Linux on Intel and AMD. Releases here say what is new.

## Install

The images are free to download. The installation, with updates that do not stop your people's
work, comes from us: https://koma.run

## Licence

Free to use for yourself or your own organisation. **Not open source**: see
[LICENSE.md](LICENSE.md). The Koma desktop app is another program, open source, at
[aula-id/koma](https://github.com/aula-id/koma).
