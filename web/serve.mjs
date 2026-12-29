// Serves web/site over http for local use. It talks to the real account.
//
//   node web/serve.mjs [port] [folder]

import { createServer } from "node:http";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { dirname, join, normalize } from "node:path";

// The site by default; pass a folder as the second argument for another.
const here = join(dirname(fileURLToPath(import.meta.url)), process.argv[3] || "site");
const port = Number(process.argv[2] || 8787);

const TYPES = { ".html": "text/html; charset=utf-8", ".mjs": "text/javascript",
                ".js": "text/javascript", ".json": "application/json",
                ".png": "image/png", ".svg": "image/svg+xml", ".css": "text/css" };

createServer(async (req, res) => {
  const path = decodeURIComponent(new URL(req.url, "http://x").pathname);
  const file = join(here, normalize(path === "/" ? "/index.html" : path).replace(/^(\.\.[/\\])+/, ""));
  try {
    const body = await readFile(file);
    const ext = file.slice(file.lastIndexOf("."));
    // Never cache in local testing: a browser holding on to an old app.js is
    // indistinguishable from "the change did not work".
    res.writeHead(200, { "content-type": TYPES[ext] || "application/octet-stream",
                         "cache-control": "no-store, must-revalidate" });
    res.end(body);
  } catch {
    res.writeHead(404, { "content-type": "text/plain" });
    res.end("not found");
  }
}).listen(port, () => console.log(`hours web on http://localhost:${port}`));
