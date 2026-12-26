import { spawn, type ChildProcess } from "node:child_process";
import { existsSync } from "node:fs";
import http from "node:http";
import net from "node:net";
import { resolve } from "node:path";
import type { Plugin } from "vite";

export interface AerogelDevOptions {
  /** Path to the built tool binary, relative to the Vite project root. */
  binary: string;
  /** Arguments passed to the tool binary (e.g. sample dialog flags). */
  args?: string[];
  /** URL prefixes proxied to the tool's Aerogel HTTP server. Defaults to ["/_aerogel"]. */
  proxyPaths?: string[];
  /** Set to false to avoid closing Vite when the native window closes. */
  exitOnClose?: boolean;
}

interface ReadyPayload {
  origin: string;
  token: string;
}

/**
 * Vite dev-only plugin: runs the tool's native binary with `AEROGEL_DEV_URL`,
 * proxies `/_aerogel/*` (HTTP + WebSocket) to the tool's loopback server, and
 * injects the Aerogel bridge script so TSX updates via HMR without rebuilding.
 */
export function aerogelDev(options: AerogelDevOptions): Plugin {
  const proxyPaths = options.proxyPaths ?? ["/_aerogel"];
  const exitOnClose = options.exitOnClose ?? true;
  let vitePort = 0;
  let aerogelOrigin = "";
  let aerogelPort = 0;
  let bridgeToken = "";
  let child: ChildProcess | null = null;
  let closing = false;

  const stopChild = () => {
    if (!child || child.exitCode !== null || child.killed) return;
    child.kill("SIGTERM");
  };

  const matchesProxy = (urlPath: string) =>
    proxyPaths.some((prefix) => urlPath === prefix || urlPath.startsWith(`${prefix}/`) || urlPath.startsWith(`${prefix}?`));

  return {
    name: "aerogel-dev",
    apply: "serve",

    config() {
      return {
        server: {
          host: "localhost",
        },
      };
    },

    transformIndexHtml: {
      order: "pre",
      handler(html, ctx) {
        // Rewrite parent-relative module scripts (e.g. bar's ../ui/bar/bar.tsx) so Vite serves them cleanly on /<window-id>.
        const root = ctx.server?.config.root;
        const rewrittenHtml = root
          ? html.replace(/<script([^>]*\bsrc=)(["'])(\.\.[^"']+)\2/g, (_, attrs: string, q: string, rel: string) => {
              return `<script${attrs}${q}/@fs${resolve(root, rel)}${q}`;
            })
          : html;
        if (!bridgeToken) return rewrittenHtml;
        return {
          html: rewrittenHtml,
          tags: [
            { tag: "meta", attrs: { name: "aerogel-bridge-token", content: bridgeToken }, injectTo: "head-prepend" },
            { tag: "script", attrs: { src: "/_aerogel/aerogel.js" }, injectTo: "head-prepend" },
          ],
        };
      },
    },

    configureServer(server) {
      const root = server.config.root;

      server.middlewares.use("/__aerogel_ready", (req, res, next) => {
        if (req.method !== "POST") return next();
        const chunks: Buffer[] = [];
        req.on("data", (chunk: Buffer) => chunks.push(chunk));
        req.on("end", () => {
          try {
            const payload = JSON.parse(Buffer.concat(chunks).toString("utf8")) as ReadyPayload;
            const parsed = new URL(payload.origin);
            aerogelOrigin = parsed.origin;
            aerogelPort = Number(parsed.port);
            bridgeToken = payload.token;
            res.statusCode = 200;
            res.setHeader("Content-Type", "application/json");
            res.end("{}");
          } catch (err) {
            res.statusCode = 400;
            res.end(String(err));
          }
        });
      });

      server.middlewares.use((req, res, next) => {
        const reqUrl = req.url ?? "/";
        if (!aerogelPort || !matchesProxy(reqUrl)) return next();

        // Rewrite shim origin/ws URL so bridge WS and fileUrl() route through Vite's origin.
        if (reqUrl.split("?")[0] === "/_aerogel/aerogel.js") {
          const upstream = http.request(
            {
              hostname: "127.0.0.1",
              port: aerogelPort,
              path: reqUrl,
              method: req.method,
              headers: {
                ...req.headers,
                host: `localhost:${aerogelPort}`,
                origin: aerogelOrigin,
                "accept-encoding": "identity",
              },
            },
            (upRes) => {
              const bodyChunks: Buffer[] = [];
              upRes.on("data", (c: Buffer) => bodyChunks.push(c));
              upRes.on("end", () => {
                const raw = Buffer.concat(bodyChunks).toString("utf8");
                const rewritten = raw
                  .replaceAll(`ws://localhost:${aerogelPort}`, `ws://localhost:${vitePort}`)
                  .replaceAll(`http://localhost:${aerogelPort}`, `http://localhost:${vitePort}`);
                res.statusCode = upRes.statusCode ?? 200;
                res.setHeader("Content-Type", "application/javascript; charset=utf-8");
                res.setHeader("Cache-Control", "no-store");
                res.end(rewritten);
              });
            },
          );
          upstream.on("error", (err) => {
            res.statusCode = 502;
            res.end(`aerogel proxy error: ${err.message}`);
          });
          upstream.end();
          return;
        }

        const upstream = http.request(
          {
            hostname: "127.0.0.1",
            port: aerogelPort,
            path: reqUrl,
            method: req.method,
            headers: {
              ...req.headers,
              host: `localhost:${aerogelPort}`,
              origin: aerogelOrigin,
            },
          },
          (upRes) => {
            res.statusCode = upRes.statusCode ?? 502;
            for (const [key, val] of Object.entries(upRes.headers)) {
              if (val !== undefined) res.setHeader(key, val);
            }
            upRes.pipe(res);
          },
        );
        upstream.on("error", (err) => {
          if (!res.headersSent) {
            res.statusCode = 502;
            res.end(`aerogel proxy error: ${err.message}`);
          }
        });
        req.pipe(upstream);
      });

      server.httpServer?.on("upgrade", (req, socket, head) => {
        const reqUrl = req.url ?? "";
        if (!aerogelPort || !reqUrl.startsWith("/_aerogel/ws")) return;

        const upstream = net.connect(aerogelPort, "127.0.0.1", () => {
          const lines = [`${req.method ?? "GET"} ${reqUrl} HTTP/1.1`];
          let hasHost = false;
          let hasOrigin = false;
          for (let i = 0; i < req.rawHeaders.length; i += 2) {
            const name = req.rawHeaders[i];
            const val = req.rawHeaders[i + 1];
            const lower = name.toLowerCase();
            if (lower === "host") {
              lines.push(`Host: localhost:${aerogelPort}`);
              hasHost = true;
            } else if (lower === "origin") {
              lines.push(`Origin: ${aerogelOrigin}`);
              hasOrigin = true;
            } else {
              lines.push(`${name}: ${val}`);
            }
          }
          if (!hasHost) lines.push(`Host: localhost:${aerogelPort}`);
          if (!hasOrigin) lines.push(`Origin: ${aerogelOrigin}`);
          upstream.write(`${lines.join("\r\n")}\r\n\r\n`);
          if (head.length > 0) upstream.write(head);
          upstream.pipe(socket);
          socket.pipe(upstream);
        });

        upstream.on("error", () => socket.destroy());
        socket.on("error", () => upstream.destroy());
      });

      server.httpServer?.once("listening", () => {
        const addr = server.httpServer?.address();
        if (!addr || typeof addr === "string") return;
        vitePort = addr.port;

        const binPath = resolve(root, options.binary);
        if (!existsSync(binPath)) {
          server.config.logger.error(`[aerogel-dev] Missing binary: ${binPath}\nRun 'make build' first.`);
          return;
        }

        const env: NodeJS.ProcessEnv = {
          ...process.env,
          AEROGEL_DEV_URL: `http://localhost:${vitePort}`,
        };
        // Prefer installed daemon/proxy so dev windows attach to the already-running shared daemon.
        const installedBinDir = resolve(process.env.HOME ?? "", ".local/bin");
        const aerogelBinDir = resolve(root, "../aerogel/zig-out/bin");
        for (const [envKey, name] of [
          ["AEROGEL_DAEMON", "aerogel-prod"],
          ["AEROGEL_LAYER_PROXY", "md-layer-proxy"],
        ] as const) {
          if (env[envKey]) continue;
          const installed = resolve(installedBinDir, name);
          const built = resolve(aerogelBinDir, name);
          if (existsSync(installed)) env[envKey] = installed;
          else if (existsSync(built)) env[envKey] = built;
        }

        server.config.logger.info(`[aerogel-dev] Launching ${binPath} -> http://localhost:${vitePort}`);
        child = spawn(binPath, options.args ?? [], { stdio: "inherit", env });
        child.on("exit", (code) => {
          if (closing) return;
          child = null;
          if (exitOnClose) {
            closing = true;
            void server.close().finally(() => process.exit(code ?? 0));
          }
        });
      });

      server.httpServer?.once("close", () => {
        closing = true;
        stopChild();
      });

      const onSignal = () => {
        closing = true;
        stopChild();
      };
      process.once("SIGINT", onSignal);
      process.once("SIGTERM", onSignal);
    },
  };
}
