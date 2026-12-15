#!/usr/bin/env node
"use strict";

const http = require("http");
const path = require("path");
const readline = require("readline");

const BRIDGE_DIR = path.resolve(__dirname, "..", "bridge");
const { Server } = require(path.join(BRIDGE_DIR, "node_modules", "socket.io"));

const EXPECTED_TOKEN = process.env.SOCKETIO_E2E_TOKEN || "e2e-secret";
const httpServer = http.createServer();
const io = new Server(httpServer, {
  cors: { origin: "*" },
});

io.use((socket, next) => {
  const token = socket.handshake.auth && socket.handshake.auth.token;
  if (token === EXPECTED_TOKEN) {
    next();
  } else {
    const err = new Error("unauthorized");
    err.data = { code: "AUTH_FAILED" };
    next(err);
  }
});

io.on("connection", (socket) => {
  socket.emit("server:hello", {
    id: socket.id,
    namespace: socket.nsp.name,
    client: socket.handshake.query.client || null,
  });

  socket.on("echo", (...args) => {
    const reply = args.length === 1 ? args[0] : args;
    socket.emit("echo:reply", { echoed: true, payload: reply });
  });

  socket.on("ack:ping", (...args) => {
    const callback = args[args.length - 1];
    if (typeof callback !== "function") return;
    const payload = args.length > 1 ? args[0] : undefined;
    callback({ ok: true, pong: payload });
  });

  socket.on("no:ack", () => {
    /* intentionally never acknowledges */
  });

  socket.on("trigger", (name, payload) => {
    if (typeof name === "string" && name.length > 0) {
      socket.emit(name, payload);
    }
  });
});

let shuttingDown = false;
function shutdown(code) {
  if (shuttingDown) return;
  shuttingDown = true;
  try {
    io.disconnectSockets(true);
  } catch (_) {
    /* ignore */
  }
  const finish = () => {
    if (process.exitCode === undefined || process.exitCode === null) {
      process.exitCode = code || 0;
    }
    process.exit(code || 0);
  };
  const guard = setTimeout(finish, 1200);
  if (typeof guard.unref === "function") guard.unref();
  try {
    io.close(() => {
      if (httpServer.listening) {
        httpServer.close(finish);
      } else {
        finish();
      }
    });
  } catch (_) {
    finish();
  }
}

const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity, terminal: false });
rl.on("line", (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;
  let message;
  try {
    message = JSON.parse(trimmed);
  } catch (_) {
    return;
  }
  if (message && message.cmd === "shutdown") {
    try {
      process.stdout.write(JSON.stringify({ type: "shutdown", ok: true }) + "\n");
    } catch (_) {
      /* ignore */
    }
    shutdown(0);
  }
});
rl.on("close", () => shutdown(0));
process.on("SIGINT", () => shutdown(0));
process.on("SIGTERM", () => shutdown(0));

httpServer.on("error", (err) => {
  process.stderr.write("[e2e-server] " + (err && err.stack ? err.stack : String(err)) + "\n");
  process.exit(1);
});

httpServer.listen(0, "127.0.0.1", () => {
  const address = httpServer.address();
  process.stdout.write(JSON.stringify({ type: "port", port: address.port, pid: process.pid, tokenRequired: true }) + "\n");
});
