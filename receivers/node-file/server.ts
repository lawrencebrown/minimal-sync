// Minimal Sync reference receiver: Node 22.18+, no dependencies, stores samples in a JSON file.
// Implements spec/RECEIVER.md. Run:
//   node receivers/node-file/server.ts
// It starts unclaimed and prints a connect link with a claim code; opening the link on the phone
// claims it, and the secret is saved in DATA_FILE + ".secret" (mode 600), never printed.
// Optional: PORT (default 7333), HOST (default 0.0.0.0), DATA_FILE (default ./data/samples.json),
// MINIMAL_SYNC_CLAIM_CODE (default: a new random code each start while unclaimed),
// MINIMAL_SYNC_SECRET (the old way: use this secret, and answer 409 to claims).

import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { randomBytes } from "node:crypto";
import { networkInterfaces } from "node:os";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const PORT = Number(process.env.PORT ?? 7333);
const HOST = process.env.HOST ?? "0.0.0.0";
const DATA_FILE = resolve(process.env.DATA_FILE ?? fileURLToPath(new URL("./data/samples.json", import.meta.url)));
const SECRET_FILE = `${DATA_FILE}.secret`;
const MAX_BODY = 1024 * 1024; // the app sends at most 1 MB

const utf8 = new TextEncoder();
const b64 = (s: string) => {
  const std = s.replace(/-/g, "+").replace(/_/g, "/");
  return Uint8Array.from(atob(std.padEnd(Math.ceil(std.length / 4) * 4, "=")), (c) => c.charCodeAt(0));
};

// ---- secret: from MINIMAL_SYNC_SECRET, or saved by a claim (RECEIVER.md section 5) ----
type Keys = { sign: CryptoKey; enc: CryptoKey };
const SECRET_SHAPE = /^ms_[A-Za-z0-9_-]{43}$/;
async function deriveKeys(secret: string): Promise<Keys> {
  const raw = SECRET_SHAPE.test(secret) ? b64(secret.slice(3)) : new Uint8Array();
  if (raw.length !== 32) throw new Error("not a valid ms_ secret");
  const ikm = await crypto.subtle.importKey("raw", raw, "HKDF", false, ["deriveBits"]);
  const derive = (info: string) => crypto.subtle.deriveBits(
    { name: "HKDF", hash: "SHA-256", salt: new Uint8Array(), info: utf8.encode(info) }, ikm, 256);
  return {
    sign: await crypto.subtle.importKey("raw", await derive("minimal-sync sign v1"), { name: "HMAC", hash: "SHA-256" }, false, ["verify"]),
    enc: await crypto.subtle.importKey("raw", await derive("minimal-sync enc v1"), "AES-GCM", false, ["decrypt"]),
  };
}

const envSecret = process.env.MINIMAL_SYNC_SECRET || undefined;
if (envSecret && !SECRET_SHAPE.test(envSecret)) {
  console.error("MINIMAL_SYNC_SECRET is not a valid ms_ secret. Leave it unset to pair by claim instead.");
  process.exit(1);
}
let secret: string | null = envSecret ?? null;
if (!secret) {
  try { secret = (await readFile(SECRET_FILE, "utf8")).trim() || null; } catch (e: any) { if (e.code !== "ENOENT") throw e; }
}
let keys: Keys | null = secret ? await deriveKeys(secret) : null;
const claimCode = process.env.MINIMAL_SYNC_CLAIM_CODE || "mc_" + randomBytes(16).toString("base64url");

function sameString(a: string, b: string): boolean {
  const x = utf8.encode(a), y = utf8.encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diff === 0;
}

async function verify(key: CryptoKey, id: string, ts: string, sigs: string, body: Uint8Array): Promise<boolean> {
  const prefix = utf8.encode(`${id}.${ts}.`);
  const signed = new Uint8Array(prefix.length + body.length);
  signed.set(prefix);
  signed.set(body, prefix.length);
  for (const part of sigs.split(" ")) {
    const [version, sig] = part.split(",");
    if (version !== "v1" || !sig) continue;
    try { if (await crypto.subtle.verify("HMAC", key, b64(sig), signed)) return true; } catch { /* bad base64 */ }
  }
  return false;
}

// ---- storage: one JSON object keyed by sample id, rewritten atomically ----
type Stored = Record<string, unknown>;
let samples: Record<string, Stored> = {};
try { samples = JSON.parse(await readFile(DATA_FILE, "utf8")); } catch (e: any) { if (e.code !== "ENOENT") throw e; }
let writing = Promise.resolve();
function save(): Promise<void> {
  writing = writing.then(async () => {
    await mkdir(dirname(DATA_FILE), { recursive: true });
    const tmp = `${DATA_FILE}.${process.pid}.tmp`;
    await writeFile(tmp, JSON.stringify(samples, null, 2) + "\n");
    await rename(tmp, DATA_FILE);
  });
  return writing;
}

// ---- one request ----
async function handle(headers: IncomingMessage["headers"], body: Uint8Array): Promise<[number, string?, string?]> {
  const id = String(headers["webhook-id"] ?? "");
  const ts = String(headers["webhook-timestamp"] ?? "");
  const sigs = String(headers["webhook-signature"] ?? "");

  // 1. Timestamp within 5 minutes
  if (!id || !/^\d+$/.test(ts) || Math.abs(Date.now() / 1000 - Number(ts)) > 300) return [401, undefined, "bad timestamp"];

  let json: any = null;
  try { json = JSON.parse(new TextDecoder().decode(body)); } catch { /* not JSON: checked below */ }

  // 2. Claim: plain JSON, signed with keys derived from the secret it carries
  if (json && json.kind === "claim" && !("alg" in json)) {
    if (envSecret) return [409, undefined, "claim refused: MINIMAL_SYNC_SECRET is set"];
    if (typeof json.code !== "string" || !sameString(json.code, claimCode)) return [403, undefined, "claim: wrong code"];
    let claimKeys: Keys;
    try {
      if (json.schema !== 1 || typeof json.secret !== "string") throw new Error("bad claim");
      claimKeys = await deriveKeys(json.secret);
    } catch {
      return [400, undefined, "claim: bad body"];
    }
    if (!(await verify(claimKeys.sign, id, ts, sigs, body))) return [401, undefined, "claim: bad signature"];
    if (secret !== null) return sameString(secret, json.secret) ? [200, undefined, "claim: already claimed by this phone"] : [409, undefined, "claim: already claimed"];
    await mkdir(dirname(SECRET_FILE), { recursive: true });
    await writeFile(SECRET_FILE, json.secret + "\n", { mode: 0o600, flag: "wx" }).catch((e) => { if (e.code !== "EEXIST") throw e; });
    secret = (await readFile(SECRET_FILE, "utf8")).trim();   // the first saved claim wins, even across processes
    if (!sameString(secret, json.secret)) return [409, undefined, "claim: already claimed"];
    keys = claimKeys;
    return [200, undefined, "claimed"];
  }

  // 3. Signature with the saved secret. Unclaimed: everything but a claim gets 401.
  if (!keys) return [401, undefined, "not claimed yet"];
  if (!(await verify(keys.sign, id, ts, sigs, body))) return [401, undefined, "bad signature"];

  // 4. Decrypt: every body except a claim is an encrypted envelope; anything else gets 400
  let payload: any;
  try {
    if (json === null || json.v !== 1 || json.alg !== "A256GCM") throw new Error("not an encrypted envelope");
    const plain = await crypto.subtle.decrypt(
      { name: "AES-GCM", iv: b64(json.nonce), additionalData: utf8.encode(id), tagLength: 128 }, keys.enc, b64(json.ct));
    payload = JSON.parse(new TextDecoder().decode(plain));
    if (payload.schema !== 1) throw new Error("unsupported schema");
  } catch {
    return [400, undefined, "bad body"];
  }

  // 5. Ping: echo the challenge, store nothing
  if (payload.kind === "ping") return [200, JSON.stringify({ challenge: payload.challenge }), "ping"];

  // 6. Samples: upserts first, then deletes. Other kinds are ignored.
  if (payload.kind === "samples") {
    const receivedAt = new Date().toISOString();
    for (const s of payload.samples) samples[s.id] = { ...s, device: payload.device, receivedAt };
    for (const gone of payload.deleted) delete samples[gone];
    await save();
    return [204, undefined, `${payload.samples.length} upserted, ${payload.deleted.length} deleted`];
  }
  return [204, undefined, `ignored kind ${payload.kind}`];
}

// ---- HTTP ----
const server = createServer(async (req: IncomingMessage, res: ServerResponse) => {
  const reply = (status: number, body?: string, note = "") => {
    res.writeHead(status, body ? { "content-type": "application/json" } : {});
    res.end(body);
    console.log(`${new Date().toISOString()} ${status} ${note}`); // never log bodies: they hold health data
  };
  if (req.method !== "POST") return reply(405, undefined, `${req.method} not allowed`);

  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size <= MAX_BODY) chunks.push(chunk);
  }
  if (size > MAX_BODY) return reply(413, undefined, `body ${size} bytes`);

  try {
    const [status, body, note] = await handle(req.headers, new Uint8Array(Buffer.concat(chunks)));
    reply(status, body, note);
  } catch (e) {
    reply(500, undefined, `error: ${(e as Error).message}`);
  }
});

server.listen(PORT, HOST, () => {
  const port = (server.address() as { port: number }).port;
  // [interface name, address]; on a Mac, en0 is usually Wi-Fi.
  const hosts: [string, string][] = HOST === "0.0.0.0"
    ? Object.entries(networkInterfaces()).flatMap(([name, addrs]) =>
        (addrs ?? []).filter((a) => a.family === "IPv4" && !a.internal).map((a): [string, string] => [name, a.address]))
    : [["", HOST]];
  console.log(`Minimal Sync receiver on port ${port}, storing samples in ${DATA_FILE}`);
  console.log(envSecret ? "Using MINIMAL_SYNC_SECRET; claims are refused." : secret ? "Claimed: using the saved secret." : "Unclaimed: open the connect link on the phone to claim it.");
  if (HOST === "0.0.0.0") console.log("Reachable from other devices on your local network (requests must still be signed).");
  for (const [name, h] of hosts) {
    const url = `http://${h}:${port}/`;
    const code = secret ? "" : `&code=${claimCode}`;
    console.log(`\n  Receiver URL${name ? ` (${name})` : ""}:  ${url}\n  Connect link:  minimalsync://connect?url=${encodeURIComponent(url)}${code}`);
  }
  console.log("");
});
