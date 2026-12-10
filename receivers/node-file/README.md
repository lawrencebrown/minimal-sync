# node-file receiver

The smallest Minimal Sync receiver: one file, Node only, no dependencies. It stores your samples in a JSON file on your computer. Use it to try Minimal Sync on your own network, or as a starting point for your own receiver.

It implements [`spec/RECEIVER.md`](https://github.com/lawrencebrown/minimal-sync-spec/blob/main/spec/RECEIVER.md) and passes every test vector.

## Run it

You need Node 22.18 or later. No secret is needed:

```bash
node receivers/node-file/server.ts
```

It starts **unclaimed** and prints the receiver's URL for each network interface, with a connect link for each. The link carries a claim code:

```
Minimal Sync receiver on port 7333, storing samples in …/receivers/node-file/data/samples.json
Unclaimed: open the connect link on the phone to claim it.
Reachable from other devices on your local network (requests must still be signed).

  Receiver URL (en0):  http://192.168.1.20:7333/
  Connect link:  minimalsync://connect?url=http%3A%2F%2F192.168.1.20%3A7333%2F&code=mc_…
```

Opening the link on the phone claims the receiver: the phone sends its secret, and the server saves it in `DATA_FILE` + `.secret`, readable only by you (`RECEIVER.md` section 5). After that it uses the saved secret, also after a restart, and prints the link without a code. The secret is never printed or logged.

Leave it running while the phone syncs. Each request is logged as one line, such as `204 4 upserted, 1 deleted`. Request bodies are never logged.

## Settings

| Variable | Default | Meaning |
|---|---|---|
| `MINIMAL_SYNC_CLAIM_CODE` | a new random code at each start | The claim code. Only used until the receiver is claimed. |
| `MINIMAL_SYNC_SECRET` | (unset) | The old way: use this `ms_` secret from the app, and refuse claims with `409`. |
| `PORT` | `7333` | Port to listen on. `0` lets the system pick a free one. |
| `HOST` | `0.0.0.0` | Address to listen on. `0.0.0.0` makes it reachable from your phone over Wi-Fi; `127.0.0.1` keeps it to this computer. |
| `DATA_FILE` | `receivers/node-file/data/samples.json` | Where samples are stored. The `data/` folder is ignored by git. |

## Connect your phone over Wi-Fi

1. Put the phone and the computer on the same Wi-Fi network.
2. Start the receiver. Use the URL for your Wi-Fi interface (on a Mac that's usually `en0`).
3. In the app, paste the receiver URL, or open the connect link on the phone.
4. Allow the app's **local network** permission when iOS asks, and allow incoming connections for `node` if your computer's firewall asks.

Plain `http://` is allowed only for local addresses like this (`localhost`, `*.local` and private IP ranges). The health data is still encrypted on the way.

## Use https instead

To reach the receiver from outside your network, or to use `https://`, put a tunnel in front of it. For example, with Cloudflare's `cloudflared`:

```bash
cloudflared tunnel --url http://localhost:7333
```

Give the app the `https://…` address the tunnel prints. Tunnel addresses usually change when you restart the tunnel, so you would then connect the app again.

## Your data

Samples are in `DATA_FILE`: one JSON object keyed by sample id. Each sample is stored as sent, plus `device` (which phone sent it) and `receivedAt`. A sample sent again replaces the stored copy, and samples deleted in Apple Health are removed.

The whole file is rewritten after every batch, safely: the server writes a temporary file and renames it. This is fine for personal use. For years of step data, a database-backed receiver will be faster.

To start over, stop the server and delete the data file and its `.secret` file. The next start is unclaimed again.

## Test it

The contract's test vectors and their checker live in [minimal-sync-spec](https://github.com/lawrencebrown/minimal-sync-spec). To check a copy you've changed, start it with `MINIMAL_SYNC_CLAIM_CODE=mc_AAECAwQFBgcICQoLDA0ODw` (the public test code) and a throwaway `DATA_FILE`, then run the checker from a clone of that repo:

```bash
node tools/vectors/check.ts http://localhost:7333/
```
