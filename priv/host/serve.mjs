// Serve the browser page with a disk image.
//
// Serves web/, the unkernel web SDK at /unkernel/, the loader, and the image
// at /firmware.img with Range support (the page reads the image lazily).
// Static assets go out gzipped; the image is served raw for Range reads.
import { createReadStream, readFileSync, statSync } from "node:fs";
import { createServer } from "node:http";
import { dirname, extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";
import { gzipSync } from "node:zlib";

const here = dirname(fileURLToPath(import.meta.url));
const types = {
  ".html": "text/html", ".mjs": "text/javascript", ".js": "text/javascript",
  ".wasm": "application/wasm", ".css": "text/css", ".json": "application/json",
};

export function serve({ image, host = "127.0.0.1", port = 8080, log = false }) {
  const sdk = dirname(fileURLToPath(import.meta.resolve("unkernel/web")));
  const route = (path) => {
    if (path === "/") return join(here, "web/index.html");
    if (path === "/firmware.img") return image;
    if (["/nerves-loader.mjs", "/extents.mjs", "/snapshots.mjs", "/preview.mjs"].includes(path)) return join(here, path.slice(1));
    if (path.startsWith("/unkernel/")) return join(sdk, normalize(path.slice(10)));
    return join(here, "web", normalize(path));
  };

  const gzipCache = new Map();
  const gzipped = (file, st) => {
    const key = `${file}:${st.mtimeMs}`;
    let body = gzipCache.get(key);
    if (!body) gzipCache.set(key, (body = gzipSync(readFileSync(file), { level: 6 })));
    return body;
  };

  const server = createServer((req, res) => {
    if (log) console.log(`${req.method} ${req.url} ${req.headers.range ?? ""}`);
    const file = route(decodeURIComponent(new URL(req.url, "http://x").pathname));
    let st;
    try {
      st = statSync(file);
    } catch {
      res.writeHead(404).end("not found");
      return;
    }
    const headers = {
      "Content-Type": types[extname(file)] ?? "application/octet-stream",
      "Cache-Control": "no-cache",
      "ETag": `"${st.size}-${st.mtimeMs}"`,
      "Cross-Origin-Opener-Policy": "same-origin",
      "Cross-Origin-Embedder-Policy": "credentialless",
    };
    if (file !== image && /\bgzip\b/.test(req.headers["accept-encoding"] ?? "")) {
      const body = gzipped(file, st);
      res.writeHead(200, { ...headers, "Content-Encoding": "gzip", "Content-Length": body.length, "Vary": "Accept-Encoding" });
      res.end(req.method === "HEAD" ? undefined : body);
      return;
    }
    headers["Accept-Ranges"] = "bytes";
    const m = /^bytes=(\d+)-(\d*)$/.exec(req.headers.range ?? "");
    if (m) {
      const start = Number(m[1]);
      const end = m[2] ? Math.min(Number(m[2]), st.size - 1) : st.size - 1;
      res.writeHead(206, { ...headers, "Content-Range": `bytes ${start}-${end}/${st.size}`, "Content-Length": end - start + 1 });
      if (req.method === "HEAD") return res.end();
      createReadStream(file, { start, end }).pipe(res);
    } else {
      res.writeHead(200, { ...headers, "Content-Length": st.size });
      if (req.method === "HEAD") return res.end();
      createReadStream(file).pipe(res);
    }
  });
  return new Promise((resolve) => server.listen(port, host, () => resolve(server)));
}
