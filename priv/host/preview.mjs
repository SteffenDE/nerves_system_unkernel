// SPDX-License-Identifier: MIT
// Copyright (C) 2026 Pooya Parsa <pooya@pi0.io>
// Adapted for nerves_system_unkernel from unkernel's web/src/preview.ts,
// preview-ws.ts and sw.ts (https://github.com/pithings/unkernel, MIT).
//
// The preview of web servers in the device (Phoenix, Livebook, ...), the
// page's side. The service worker web/vm-sw.js (scope <base>vm/) relays
// requests for <base>vm/<vmId>/<port>/<path> here; this page answers the
// ones for its vmId (random per boot) with vm.fetch() on the guest's
// 127.0.0.1:<port> and streams the body back in chunks. WebSockets reach
// this page from the shim web/vm-ws.js over a BroadcastChannel and go to the
// guest with websocketOver() over vm.connect(). Service workers need a
// secure context (https or localhost).
//
// Trust: preview documents are same-origin with this page, so they can reach
// it (its IndexedDB, its device). Preview only servers you trust.

const MAX_ACTIVE = 8; // relayed requests at once; each guest connection forks a server process
const CREDITS = 4; // chunks sent ahead of the service worker's asking
const SKIP = new Set(["host", "connection", "keep-alive", "transfer-encoding", "upgrade", "content-length", "accept-encoding"]);
const MAX_SOCKETS = 32;
const WS_CREDITS = 16;
const HANDSHAKE_MS = 30000;

export const previewSupported = () => "serviceWorker" in navigator && isSecureContext;

/**
 * Serve previews for this page's device. `getVm` returns the kernel handle
 * (null once it stopped); `sdk` provides websocketOver. Resolves with
 * { url(port, path) } once the service worker is active.
 */
export async function startPreview({ sdk, getVm, log = console.warn }) {
  if (!previewSupported()) throw new Error("The preview needs a secure context (https or localhost): it runs on a service worker.");
  const vmId = Array.from(crypto.getRandomValues(new Uint8Array(6)), (b) => b.toString(16).padStart(2, "0")).join("");
  const scope = new URL("vm/", location.href).pathname;
  serveWebSockets(sdk, vmId, getVm);
  navigator.serviceWorker.addEventListener("message", (e) => onRelay(e, vmId, getVm));
  navigator.serviceWorker.startMessages(); // this page itself is outside the scope
  await register(scope).catch((e) => { log(`[preview] the service worker failed: ${e.message}`); throw e; });
  return { vmId, url: (port, path = "/") => `${scope}${vmId}/${port}${path}` };
}

async function register(scope) {
  const r = await navigator.serviceWorker.register(new URL("vm-sw.js", location.href).pathname, { scope, updateViaCache: "none" });
  if (r.active) { r.update().catch(() => {}); return r; }
  const w = r.installing ?? r.waiting;
  if (!w) throw new Error("the service worker did not install");
  await new Promise((resolve, reject) => {
    const check = () => {
      if (w.state === "activated") resolve();
      else if (w.state === "redundant") reject(new Error("the service worker failed to install"));
    };
    w.addEventListener("statechange", check);
    check();
  });
  return r;
}

// --- Cookies --------------------------------------------------------------
// Browsers ignore Set-Cookie in responses a service worker builds, and the
// shim's WebSockets carry no cookies, so the page keeps the device's cookies
// itself: per guest port, name -> value, for as long as the page runs. They
// go with every relayed request and WebSocket handshake to that port (a
// Phoenix LiveView socket needs the session cookie). Path and domain are
// ignored: one server per port.
const jars = new Map();
const jar = (port) => { let j = jars.get(port); if (!j) jars.set(port, (j = new Map())); return j; };

function storeCookies(port, res) {
  // The SDK keeps the raw values on res.setCookie (browsers drop Set-Cookie from constructed responses).
  const lines = Array.isArray(res.setCookie) ? res.setCookie : typeof res.headers.getSetCookie === "function" ? res.headers.getSetCookie() : [];
  for (const line of lines) {
    const [pair, ...attrs] = line.split(";");
    const eq = pair.indexOf("=");
    if (eq <= 0) continue;
    const name = pair.slice(0, eq).trim(), value = pair.slice(eq + 1).trim();
    const expired = attrs.some((a) => {
      const [k, v = ""] = a.split("=").map((x) => x.trim());
      if (/^max-age$/i.test(k)) return Number(v) <= 0;
      if (/^expires$/i.test(k)) return Date.parse(v) < Date.now();
      return false;
    });
    if (expired) jar(port).delete(name);
    else jar(port).set(name, value);
  }
}

function cookieHeader(port, sent) {
  const j = jar(port);
  const parts = [...j].map(([k, v]) => `${k}=${v}`);
  // Cookies the browser sent for this origin itself, unless the device set the same name.
  for (const c of (sent ?? "").split(";").map((x) => x.trim()).filter(Boolean)) {
    if (!j.has(c.split("=")[0])) parts.push(c);
  }
  return parts.join("; ");
}

// --- HTTP -----------------------------------------------------------------

let active = 0;
const waiting = [];
const slot = () => active < MAX_ACTIVE ? (active++, Promise.resolve()) : new Promise((r) => waiting.push(() => { active++; r(); }));
const release = () => { active--; waiting.shift()?.(); };

function onRelay(e, vmId, getVm) {
  const d = e.data, port = e.ports[0];
  if (!port || d?.t !== "nerves-vm-fetch" || d.vmId !== vmId) return; // another page's device
  port.postMessage({ t: "accept" });
  serve(d, port, getVm);
}

async function serve(r, port, getVm) {
  const abort = new AbortController();
  let cancelled = false, credits = CREDITS, wake = null;
  port.onmessage = (e) => {
    if (e.data?.t === "more") credits++;
    else if (e.data?.t === "cancel") { cancelled = true; abort.abort(); }
    const w = wake; wake = null; w?.();
  };
  await slot();
  try {
    if (cancelled) return;
    const vm = getVm();
    if (!vm) { port.postMessage({ t: "error", status: 503, message: "The device is not running: reload the page." }); return; }
    const headers = new Headers();
    for (const [k, v] of r.headers) {
      if (SKIP.has(k.toLowerCase())) continue;
      try { headers.append(k, v); } catch { /* a value Headers refuses */ }
    }
    headers.set("accept-encoding", "identity"); // a synthesized response is not decoded by the browser
    const cookie = cookieHeader(r.port, headers.get("cookie"));
    if (cookie) headers.set("cookie", cookie);
    else headers.delete("cookie");
    const guest = `http://localhost:${r.port}`;
    if (headers.has("origin")) headers.set("origin", guest); // as the guest's server sees itself (CSRF checks)
    let res;
    try {
      res = await vm.fetch(guest + r.path, { method: r.method, headers, body: r.body, redirect: "manual", signal: abort.signal });
    } catch (e) {
      if (!cancelled) port.postMessage({ t: "error", status: 502, message: `Nothing answered on the device's port ${r.port} (${e?.message ?? e}). Is a server listening there?` });
      return;
    }
    storeCookies(r.port, res);
    port.postMessage({ t: "head", status: res.status, statusText: res.statusText, headers: [...res.headers] });
    const reader = res.body?.getReader();
    if (reader) {
      for (;;) {
        while (credits <= 0 && !cancelled) await new Promise((w) => { wake = w; });
        if (cancelled) { reader.cancel().catch(() => {}); return; }
        const { done, value } = await reader.read();
        if (done) break;
        if (!value?.byteLength) continue;
        const copy = value.slice(); // its own ArrayBuffer to transfer
        credits--;
        port.postMessage({ t: "chunk", data: copy.buffer }, [copy.buffer]);
      }
    }
    if (!cancelled) port.postMessage({ t: "end" });
  } catch (e) {
    if (!cancelled) port.postMessage({ t: "error", status: 502, message: `The device's response failed: ${e?.message ?? e}` });
  } finally {
    release();
    port.close();
  }
}

// --- WebSockets -----------------------------------------------------------

function serveWebSockets(sdk, vmId, getVm) {
  if (typeof BroadcastChannel !== "function") return;
  const chan = new BroadcastChannel(`nerves-vm-${vmId}`);
  const socks = new Map();
  const post = (m) => { try { chan.postMessage(m); } catch { /* closed */ } };
  const wake = (s) => { const w = s.wake; s.wake = null; w?.(); };
  const drop = (s) => {
    if (s.dropped) return;
    s.dropped = true;
    wake(s);
    if (s.ws) s.ws.close();
    else s.abort.abort();
  };
  // Held while this page runs: documents waiting for it learn that it is gone.
  navigator.locks?.request(`nerves-vm-${vmId}`, () => new Promise(() => {})).catch(() => {});

  chan.onmessage = (e) => {
    const d = e.data;
    if (!d || typeof d.id !== "string") return;
    const s = socks.get(d.id);
    if (d.t === "ws-open" && !s) open(d);
    else if (d.t === "ws-send" && s?.ws) {
      const n = typeof d.data === "string" ? new TextEncoder().encode(d.data).length : d.data.byteLength;
      s.ws.send(typeof d.data === "string" ? d.data : new Uint8Array(d.data)).then(() => post({ t: "ws-sent", id: d.id, n }));
    } else if (d.t === "ws-ack" && s) { s.credits++; wake(s); }
    else if (d.t === "ws-close" && s) {
      if (s.ws && d.code !== undefined && !s.dropped) { try { s.ws.close(d.code, d.reason ?? ""); } catch { s.ws.close(); } }
      else if (s.ws && !s.dropped) s.ws.close();
      else drop(s);
    }
  };

  async function open(d) {
    const { id } = d;
    const vm = getVm();
    const fail = (message) => post({ t: "ws-error", id, message });
    if (!Number.isInteger(d.port) || d.port < 1 || d.port > 65535 || typeof d.path !== "string" || !d.path.startsWith("/")) return fail("a bad WebSocket request");
    if (!vm) return fail("the device is not running: reload the page");
    if (socks.size >= MAX_SOCKETS) return fail(`too many WebSockets into the device (at most ${MAX_SOCKETS} at once)`);
    const s = { abort: new AbortController(), ws: null, credits: WS_CREDITS, wake: null, dropped: false };
    socks.set(id, s);
    post({ t: "ws-accept", id });
    // Granted once the document lets go of it: it closed the socket, or it is gone.
    navigator.locks?.request(`nerves-ws-${id}`, () => drop(s)).catch(() => {});
    let ws;
    try {
      ws = await sdk.websocketOver((port, o) => vm.connect(port, o), `ws://localhost:${d.port}${d.path}`, {
        protocols: Array.isArray(d.protocols) ? d.protocols.map(String) : [],
        // As the guest's server sees itself, with the device's cookies (a LiveView socket's session).
        headers: { origin: `http://localhost:${d.port}`, ...(jar(d.port).size ? { cookie: cookieHeader(d.port) } : {}) },
        signal: AbortSignal.any([s.abort.signal, AbortSignal.timeout(HANDSHAKE_MS)]),
      });
    } catch (e) {
      socks.delete(id);
      if (!s.dropped) fail(`${e?.message ?? e}`.replace(/^websocketOver: /, "") + ` (the device's port ${d.port})`);
      return;
    }
    if (s.dropped) { ws.close(); socks.delete(id); return; }
    s.ws = ws;
    post({ t: "ws-opened", id, protocol: ws.protocol });
    const reader = ws.messages.getReader();
    try {
      for (;;) {
        while (s.credits <= 0 && !s.dropped) await new Promise((r) => { s.wake = r; });
        if (s.dropped) break;
        const { done, value } = await reader.read();
        if (done) break;
        s.credits--;
        const data = typeof value === "string" ? value
          : value.byteOffset === 0 && value.byteLength === value.buffer.byteLength ? value.buffer : value.slice().buffer;
        post({ t: "ws-msg", id, data });
      }
    } catch { /* a closed stream ends the loop */ }
    const c = await ws.closed;
    if (socks.get(id) === s) socks.delete(id);
    if (!s.dropped) post({ t: "ws-closed", id, ...c });
  }
}

// --- servers in the device ------------------------------------------------

/**
 * TCP ports the device listens on, from /proc/net/tcp through the guest
 * agent, without ports that are not web servers (epmd 4369 and the Erlang
 * distribution's ephemeral ones are left to the caller's judgement).
 */
export async function listeningPorts(vm) {
  const r = await vm.exec("cat", ["/proc/net/tcp"]);
  const ports = new Set();
  for (const line of r.stdout.split("\n").slice(1)) {
    const f = line.trim().split(/\s+/);
    if (f.length < 4 || f[3] !== "0A") continue; // 0A: LISTEN
    const [addr, port] = f[1].split(":");
    // 0100007F is 127.0.0.1, 00000000 any address: both reachable through vm.fetch().
    if (addr === "00000000" || addr === "0100007F") ports.add(parseInt(port, 16));
  }
  return [...ports].sort((a, b) => a - b);
}
