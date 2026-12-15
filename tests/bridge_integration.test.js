#!/usr/bin/env node
"use strict";

const assert = require("assert");
const http = require("http");
const path = require("path");
const { spawn } = require("child_process");

const BRIDGE_DIR = path.resolve(__dirname, "..", "bridge");
const BRIDGE_SCRIPT = path.join(BRIDGE_DIR, "index.js");
const { Server } = require(path.join(BRIDGE_DIR, "node_modules", "socket.io"));
const DEFAULT_TIMEOUT = 6000;

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function waitUntil(fn, label, timeout = 4000, interval = 20) {
  const started = Date.now();
  let lastError = null;
  while (Date.now() - started < timeout) {
    try {
      const value = await fn();
      if (value) return value;
    } catch (err) {
      lastError = err;
    }
    await sleep(interval);
  }
  throw new Error("waitUntil timed out: " + label + (lastError ? " (" + lastError.message + ")" : ""));
}

function summarizeMessages(messages, from, limit = 12) {
  const slice = messages.slice(from, from + limit);
  const lines = slice.map((entry, offset) => {
    const text = JSON.stringify(entry);
    return "  [" + (from + offset) + "] " + (text.length > 360 ? text.slice(0, 360) + "..." : text);
  });
  if (messages.length - from > limit) {
    lines.push("  ... and " + (messages.length - from - limit) + " more");
  }
  return lines.join("\n");
}

class BridgeClient {
  constructor() {
    this.messages = [];
    this.waiters = [];
    this.stderrChunks = [];
    this.stdoutBuffer = "";
    this.parseErrors = [];
    this.exit = null;
    this.exitPromise = new Promise((resolve) => {
      this._resolveExit = resolve;
    });
    this.child = spawn(process.execPath, [BRIDGE_SCRIPT], {
      cwd: BRIDGE_DIR,
      stdio: ["pipe", "pipe", "pipe"],
      windowsHide: true,
    });
    this.child.stdout.setEncoding("utf8");
    this.child.stderr.setEncoding("utf8");
    this.child.stdout.on("data", (chunk) => this._onStdout(chunk));
    this.child.stderr.on("data", (chunk) => this.stderrChunks.push(chunk));
    this.child.stdin.on("error", (err) => {
      this.parseErrors.push("stdin error: " + err.message);
    });
    this.child.on("exit", (code, signal) => {
      this.exit = { code, signal };
      this._resolveExit(this.exit);
      this._rejectAll(new Error("bridge exited early (code=" + code + ", signal=" + signal + ")"));
    });
    this.child.on("error", (err) => {
      this.parseErrors.push("spawn error: " + err.message);
      this.exit = { code: -1, signal: null };
      this._resolveExit(this.exit);
      this._rejectAll(err);
    });
  }

  get stderrText() {
    return this.stderrChunks.join("");
  }

  _onStdout(chunk) {
    this.stdoutBuffer += chunk;
    let newline;
    while ((newline = this.stdoutBuffer.indexOf("\n")) !== -1) {
      const line = this.stdoutBuffer.slice(0, newline).replace(/\r$/, "");
      this.stdoutBuffer = this.stdoutBuffer.slice(newline + 1);
      if (!line.trim()) continue;
      let message;
      try {
        message = JSON.parse(line);
      } catch (err) {
        this.parseErrors.push("invalid NDJSON from bridge: " + line.slice(0, 200) + " (" + err.message + ")");
        continue;
      }
      this._push(message);
    }
  }

  _push(message) {
    this.messages.push(message);
    if (this.waiters.length === 0) return;
    const remaining = [];
    for (const waiter of this.waiters) {
      let matched = false;
      for (let index = waiter.from; index < this.messages.length; index += 1) {
        if (waiter.predicate(this.messages[index])) {
          matched = true;
          clearTimeout(waiter.timer);
          waiter.resolve({ index, message: this.messages[index] });
          break;
        }
      }
      if (!matched) remaining.push(waiter);
    }
    this.waiters = remaining;
  }

  _rejectAll(err) {
    const pending = this.waiters;
    this.waiters = [];
    for (const waiter of pending) {
      clearTimeout(waiter.timer);
      waiter.reject(err);
    }
  }

  mark() {
    return this.messages.length;
  }

  send(message) {
    if (!this.child.stdin.writable) {
      throw new Error("bridge stdin is not writable");
    }
    this.child.stdin.write(JSON.stringify(message) + "\n");
    return message;
  }

  sendRaw(text) {
    this.child.stdin.write(text);
  }

  waitFor(predicate, options = {}) {
    const from = options.from || 0;
    const timeout = options.timeout || DEFAULT_TIMEOUT;
    const label = options.label || "bridge message";
    for (let index = from; index < this.messages.length; index += 1) {
      if (predicate(this.messages[index])) {
        return Promise.resolve({ index, message: this.messages[index] });
      }
    }
    if (this.exit) {
      return Promise.reject(new Error("bridge already exited while waiting for " + label));
    }
    return new Promise((resolve, reject) => {
      const waiter = {
        from,
        predicate,
        resolve,
        reject,
        timer: null,
      };
      waiter.timer = setTimeout(() => {
        const position = this.waiters.indexOf(waiter);
        if (position !== -1) this.waiters.splice(position, 1);
        reject(
          new Error(
            "Timed out after " +
              timeout +
              "ms waiting for " +
              label +
              "\nMessages since " +
              from +
              ":\n" +
              summarizeMessages(this.messages, from) +
              "\nstderr:\n" +
              (this.stderrText || "(empty)")
          )
        );
      }, timeout);
      this.waiters.push(waiter);
    });
  }

  waitExit(timeout = DEFAULT_TIMEOUT) {
    if (this.exit) return Promise.resolve(this.exit);
    return Promise.race([
      this.exitPromise,
      new Promise((_, reject) =>
        setTimeout(() => {
          reject(new Error("Timed out waiting for bridge exit\nstderr:\n" + (this.stderrText || "(empty)")));
        }, timeout)
      ),
    ]);
  }

  endStdin() {
    try {
      this.child.stdin.end();
    } catch (_) {
      /* ignore */
    }
  }

  async close() {
    if (this.exit) return this.exit;
    this.endStdin();
    try {
      return await this.waitExit(DEFAULT_TIMEOUT);
    } catch (_) {
      this.kill();
      return this.waitExit(2000).catch(() => null);
    }
  }

  kill() {
    try {
      this.child.kill("SIGKILL");
    } catch (_) {
      /* ignore */
    }
  }

  async forceClose() {
    if (!this.exit) {
      this.kill();
      await this.waitExit(2000).catch(() => null);
    }
  }
}

async function startServer(configure) {
  const httpServer = http.createServer();
  const io = new Server(httpServer, {
    cors: { origin: "*" },
  });
  const context = { io, httpServer, port: 0, url: "" };
  if (configure) configure(context);
  await new Promise((resolve, reject) => {
    httpServer.once("error", reject);
    httpServer.listen(0, "127.0.0.1", () => {
      resolve();
    });
  });
  context.port = httpServer.address().port;
  context.url = "http://127.0.0.1:" + context.port;
  context.stop = async function stop() {
    try {
      io.disconnectSockets(true);
    } catch (_) {
      /* ignore */
    }
    await new Promise((resolve) => {
      let settled = false;
      const finish = () => {
        if (!settled) {
          settled = true;
          resolve();
        }
      };
      try {
        io.close(finish);
      } catch (_) {
        finish();
      }
      setTimeout(finish, 1500).unref();
    });
    if (httpServer.listening) {
      await new Promise((resolve) => {
        try {
          httpServer.close(() => resolve());
        } catch (_) {
          resolve();
        }
      });
    }
  };
  return context;
}

let passed = 0;
let failed = 0;
const failures = [];
let activeClients = [];
let activeServers = [];

function createClient() {
  const client = new BridgeClient();
  activeClients.push(client);
  return client;
}

function createServer(configurator) {
  return startServer(configurator).then((server) => {
    activeServers.push(server);
    return server;
  });
}

function withTimeout(promise, ms, label) {
  let timer;
  return Promise.race([
    promise,
    new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error("Test timed out after " + ms + "ms: " + label)), ms);
    }),
  ]).finally(() => clearTimeout(timer));
}

async function test(name, fn) {
  activeClients = [];
  activeServers = [];
  const started = Date.now();
  try {
    await withTimeout(Promise.resolve().then(fn), 20000, name);
    for (const client of activeClients) {
      assert.deepStrictEqual(client.parseErrors, [], name + ": bridge produced protocol/parse errors: " + client.parseErrors.join("; "));
    }
    passed += 1;
    console.log("  PASS  " + name + " (" + (Date.now() - started) + "ms)");
  } catch (err) {
    failed += 1;
    failures.push({ name, err });
    console.log("  FAIL  " + name);
    console.log(String((err && err.stack) || err).split("\n").map((line) => "    " + line).join("\n"));
  } finally {
    for (const client of activeClients) {
      await client.forceClose();
    }
    for (const server of activeServers) {
      await server.stop();
    }
  }
}

async function readyClient() {
  const client = createClient();
  const from = client.mark();
  await client.waitFor((m) => m.type === "ready", { from, label: "ready handshake" });
  return client;
}

async function connectTo(client, options, label) {
  const from = client.mark();
  client.send({ cmd: "connect", id: "connect-1", options });
  const reply = await client.waitFor((m) => m.type === "reply" && m.id === "connect-1", { from, label: label + " connect reply" });
  const connected = await client.waitFor((m) => m.type === "status" && m.status === "connected", { from, label: label + " connected status" });
  return { from, reply: reply.message, status: connected.message };
}

function connectOptions(server, overrides) {
  return Object.assign(
    {
      url: server.url,
      namespace: "/",
      path: "/socket.io",
      transports: ["websocket"],
      reconnection: false,
      timeout: 4000,
      listeners: [],
      onAny: true,
    },
    overrides || {}
  );
}

async function main() {
  console.log("\n== Bridge protocol and handshake ==");

  await test("ready handshake, ping/pong, unknown command, malformed input, shutdown exit 0", async () => {
    const client = createClient();
    const readyFrom = client.mark();
    const ready = await client.waitFor((m) => m.type === "ready", { from: readyFrom, label: "ready" });
    assert.strictEqual(ready.message.protocol, 1);
    assert.strictEqual(typeof ready.message.pid, "number");
    assert.ok(ready.message.pid > 0);
    assert.ok(/^v\d+\./.test(ready.message.node), "ready should include node version");

    let from = client.mark();
    client.send({ cmd: "ping", id: "ping-1" });
    const pong = await client.waitFor((m) => m.type === "pong" && m.id === "ping-1", { from, label: "pong" });
    assert.strictEqual(typeof pong.message.ts, "number");

    from = client.mark();
    client.send({ cmd: "does_not_exist", id: "u-1" });
    const unknown = await client.waitFor((m) => m.type === "reply" && m.id === "u-1", { from, label: "unknown command reply" });
    assert.strictEqual(unknown.message.ok, false);
    assert.strictEqual(unknown.message.code, "unknown_command");
    assert.ok(unknown.message.error.includes("does_not_exist"));

    from = client.mark();
    client.sendRaw("{not valid json\n");
    const invalid = await client.waitFor((m) => m.type === "error" && m.code === "invalid_json", { from, label: "invalid_json error" });
    assert.strictEqual(invalid.message.scope, "protocol");

    from = client.mark();
    client.sendRaw("[1,2,3]\n");
    const nonObject = await client.waitFor((m) => m.type === "error" && m.code === "invalid_message", { from, label: "invalid_message error" });
    assert.strictEqual(nonObject.message.scope, "protocol");

    from = client.mark();
    client.send({ cmd: "ping", id: "ping-2" });
    await client.waitFor((m) => m.type === "pong" && m.id === "ping-2", { from, label: "pong after bad input" });

    from = client.mark();
    client.send({ cmd: "shutdown", id: "shut-1" });
    const shutdownReply = await client.waitFor((m) => m.type === "reply" && m.id === "shut-1", { from, label: "shutdown reply" });
    assert.strictEqual(shutdownReply.message.ok, true);
    const shutdown = await client.waitFor((m) => m.type === "shutdown", { from, label: "shutdown message" });
    assert.strictEqual(shutdown.message.ok, true);
    const exit = await client.waitExit();
    assert.strictEqual(exit.code, 0, "bridge should exit cleanly on shutdown");
    assert.deepStrictEqual(client.parseErrors, []);
  });

  await test("stdin EOF triggers a clean exit with code 0", async () => {
    const client = await readyClient();
    client.endStdin();
    const exit = await client.waitExit();
    assert.strictEqual(exit.code, 0);
    assert.deepStrictEqual(client.parseErrors, []);
  });

  await test("invalid connect options fail gracefully and the bridge stays usable", async () => {
    const client = await readyClient();
    let from = client.mark();
    client.send({ cmd: "connect", id: "bad-empty", options: connectOptions({ url: "" }) });
    const reply = await client.waitFor((m) => m.type === "reply" && m.id === "bad-empty", { from, label: "empty url reply" });
    assert.strictEqual(reply.message.ok, false);
    assert.ok(reply.message.error.includes("url is required"));
    const status = await client.waitFor((m) => m.type === "status" && m.status === "disconnected", { from, label: "empty url status" });
    assert.ok(status.message.error.includes("url is required"));
    const error = await client.waitFor((m) => m.type === "error" && m.scope === "connect", { from, label: "connect error event" });
    assert.strictEqual(error.message.code, "invalid_options");

    from = client.mark();
    client.send({ cmd: "connect", id: "bad-url", options: connectOptions({ url: "http://[bad" }) });
    const reply2 = await client.waitFor((m) => m.type === "reply" && m.id === "bad-url", { from, label: "bad url reply" });
    assert.strictEqual(reply2.message.ok, false);
    assert.ok(reply2.message.error.includes("Invalid URL"));

    from = client.mark();
    client.send({ cmd: "ping", id: "p" });
    await client.waitFor((m) => m.type === "pong" && m.id === "p", { from, label: "pong after errors" });
    const exit = await client.close();
    assert.strictEqual(exit.code, 0);
  });

  console.log("\n== Bridge connection lifecycle ==");

  await test("connects, reports socket identity/transport, emits, and disconnects cleanly", async () => {
    const received = [];
    let serverDisconnectReason = null;
    let serverSocket = null;
    const server = await createServer(({ io }) => {
      io.on("connection", (socket) => {
        serverSocket = socket;
        socket.on("echo", (...args) => received.push({ event: "echo", args }));
        socket.on("disconnect", (reason) => {
          serverDisconnectReason = reason;
        });
      });
    });
    const client = await readyClient();
    const session = await connectTo(client, connectOptions(server), "root");
    assert.strictEqual(session.reply.ok, true);
    assert.strictEqual(session.status.url, server.url);
    assert.strictEqual(session.status.namespace, "/");
    assert.ok(typeof session.status.socket_id === "string" && session.status.socket_id.length > 0);
    await waitUntil(() => serverSocket && serverSocket.connected, "server sees connection");
    assert.strictEqual(session.status.socket_id, serverSocket.id);

    let from = client.mark();
    client.send({ cmd: "emit", id: "em-1", event: "echo", payload: '{"text":"hi","n":1}' });
    const emitReply = await client.waitFor((m) => m.type === "reply" && m.id === "em-1", { from, label: "emit reply" });
    assert.strictEqual(emitReply.message.ok, true);
    assert.strictEqual(emitReply.message.event, "echo");
    await waitUntil(() => received.length === 1, "server received echo");
    assert.deepStrictEqual(received[0].args, [{ text: "hi", n: 1 }]);

    from = client.mark();
    client.send({ cmd: "disconnect", id: "dc-1" });
    const dcReply = await client.waitFor((m) => m.type === "reply" && m.id === "dc-1", { from, label: "disconnect reply" });
    assert.strictEqual(dcReply.message.ok, true);
    const dcStatus = await client.waitFor((m) => m.type === "status" && m.status === "disconnected", { from, label: "disconnect status" });
    assert.strictEqual(dcStatus.message.socket_id, null);
    assert.strictEqual(dcStatus.message.transport, null);
    const exit = await client.waitExit();
    assert.strictEqual(exit.code, 0);
    await waitUntil(() => serverSocket && serverSocket.disconnected, "server sees client disconnect");
    assert.ok(serverDisconnectReason, "server should receive a disconnect reason");
  });

  await test("shutdown while connected exits 0 and closes the server socket", async () => {
    let serverSocket = null;
    let disconnected = false;
    const server = await createServer(({ io }) => {
      io.on("connection", (socket) => {
        serverSocket = socket;
        socket.on("disconnect", () => {
          disconnected = true;
        });
      });
    });
    const client = await readyClient();
    await connectTo(client, connectOptions(server), "shutdown-connected");
    await waitUntil(() => serverSocket && serverSocket.connected, "server sees connection");
    const from = client.mark();
    client.send({ cmd: "shutdown", id: "shut" });
    await client.waitFor((m) => m.type === "shutdown", { from, label: "shutdown" });
    const exit = await client.waitExit();
    assert.strictEqual(exit.code, 0);
    await waitUntil(() => disconnected, "server observes disconnect on shutdown");
  });

  await test("stdin EOF while connected exits 0 and disconnects the socket", async () => {
    let serverSocket = null;
    let disconnected = false;
    const server = await createServer(({ io }) => {
      io.on("connection", (socket) => {
        serverSocket = socket;
        socket.on("disconnect", () => {
          disconnected = true;
        });
      });
    });
    const client = await readyClient();
    await connectTo(client, connectOptions(server), "eof-connected");
    await waitUntil(() => serverSocket && serverSocket.connected, "server sees connection");
    client.endStdin();
    const exit = await client.waitExit();
    assert.strictEqual(exit.code, 0);
    await waitUntil(() => disconnected, "server observes disconnect on EOF");
  });

  console.log("\n== Bridge authentication and namespaces ==");

  await test("auth token, extraHeaders, query, and namespace are sent to the server", async () => {
    const handshakes = [];
    const rootHandshakes = [];
    const server = await createServer(({ io }) => {
      io.use((socket, next) => {
        if (socket.handshake.auth && socket.handshake.auth.token === "secret-123") {
          next();
        } else {
          const err = new Error("unauthorized");
          err.data = { code: "AUTH_FAILED" };
          next(err);
        }
      });
      io.on("connection", (socket) => {
        rootHandshakes.push({
          query: socket.handshake.query,
          auth: socket.handshake.auth,
          headers: socket.handshake.headers,
        });
        socket.emit("root:hello", { seen: true });
      });
      const chat = io.of("/chat");
      chat.use((socket, next) => {
        if (socket.handshake.auth && socket.handshake.auth.token === "secret-123") {
          next();
        } else {
          next(new Error("namespace unauthorized"));
        }
      });
      chat.on("connection", (socket) => {
        handshakes.push({
          query: socket.handshake.query,
          auth: socket.handshake.auth,
          headers: socket.handshake.headers,
          id: socket.id,
        });
        socket.emit("chat:ready", { room: socket.handshake.query.room });
      });
    });

    const client = await readyClient();
    const session = await connectTo(
      client,
      connectOptions(server, {
        namespace: "chat",
        auth: { token: "secret-123" },
        query: { client: "nvim", room: "dev" },
        extraHeaders: { "x-client": "socketio-nvim" },
        transports: ["websocket", "polling"],
      }),
      "chat"
    );
    assert.strictEqual(session.status.namespace, "/chat");
    assert.strictEqual(session.status.url, server.url + "/chat");
    await waitUntil(() => handshakes.length === 1, "chat namespaced handshake");
    assert.strictEqual(handshakes[0].query.client, "nvim");
    assert.strictEqual(handshakes[0].query.room, "dev");
    assert.deepStrictEqual(handshakes[0].auth, { token: "secret-123" });
    assert.strictEqual(handshakes[0].headers["x-client"], "socketio-nvim");
    assert.strictEqual(handshakes[0].id, session.status.socket_id);

    const event = await client.waitFor((m) => m.type === "event" && m.event === "chat:ready", { from: session.from, label: "chat:ready event" });
    assert.strictEqual(event.message.namespace, "/chat");
    assert.strictEqual(event.message.count, 1);
    assert.deepStrictEqual(JSON.parse(event.message.payload), { room: "dev" });

    const rootClient = await readyClient();
    const rootSession = await connectTo(
      rootClient,
      connectOptions(server, {
        auth: { token: "secret-123" },
        query: { client: "nvim" },
        transports: ["websocket"],
      }),
      "root"
    );
    assert.strictEqual(rootSession.status.namespace, "/");
    assert.strictEqual(rootSession.status.url, server.url);
    await waitUntil(() => rootHandshakes.length === 1, "root handshake");
    assert.strictEqual(rootHandshakes[0].headers["x-client"], undefined);
    const hello = await rootClient.waitFor((m) => m.type === "event" && m.event === "root:hello", { from: rootSession.from, label: "root:hello" });
    assert.strictEqual(hello.message.namespace, "/");
    assert.deepStrictEqual(JSON.parse(hello.message.payload), { seen: true });

    assert.strictEqual((await client.close()).code, 0);
    assert.strictEqual((await rootClient.close()).code, 0);
  });

  await test("invalid auth without reconnection reports a structured connect error, then can retry", async () => {
    let connections = 0;
    const server = await createServer(({ io }) => {
      io.use((socket, next) => {
        if (socket.handshake.auth && socket.handshake.auth.token === "good-token") {
          next();
        } else {
          const err = new Error("unauthorized");
          err.data = { code: "AUTH_FAILED" };
          next(err);
        }
      });
      io.on("connection", () => {
        connections += 1;
      });
    });
    const client = await readyClient();
    const from = client.mark();
    client.send({
      cmd: "connect",
      id: "bad-auth",
      options: connectOptions(server, { auth: { token: "wrong-token" }, transports: ["websocket"] }),
    });
    const reply = await client.waitFor((m) => m.type === "reply" && m.id === "bad-auth", { from, label: "bad auth reply" });
    assert.strictEqual(reply.message.ok, true, "socket was created; failure arrives asynchronously");
    const error = await client.waitFor((m) => m.type === "error" && m.scope === "connect", { from, label: "connect_error" });
    assert.strictEqual(error.message.code, "connect_error");
    assert.ok(error.message.message.includes("unauthorized"), "error message: " + error.message.message);
    assert.deepStrictEqual(error.message.data, { code: "AUTH_FAILED" });
    const disconnected = await client.waitFor((m) => m.type === "status" && m.status === "disconnected" && m.error, {
      from,
      label: "disconnected status after auth failure",
    });
    assert.strictEqual(disconnected.message.socket_id, null);
    assert.strictEqual(connections, 0);

    const retryFrom = client.mark();
    client.send({ cmd: "connect", id: "good-auth", options: connectOptions(server, { auth: { token: "good-token" }, transports: ["websocket"] }) });
    const retryReply = await client.waitFor((m) => m.type === "reply" && m.id === "good-auth", { from: retryFrom, label: "good auth reply" });
    assert.strictEqual(retryReply.message.ok, true);
    const connected = await client.waitFor((m) => m.type === "status" && m.status === "connected", { from: retryFrom, label: "retry connected" });
    assert.ok(connected.message.error === undefined, "successful connect should not carry an error");
    await waitUntil(() => connections === 1, "valid connection accepted");
    assert.strictEqual((await client.close()).code, 0);
  });

  console.log("\n== Bridge emit and acknowledgement semantics ==");

  await test("emit spreads top-level arrays and preserves single array args, primitives, and no args", async () => {
    const received = [];
    const server = await createServer(({ io }) => {
      io.on("connection", (socket) => {
        for (const name of ["spread", "wrapped", "number", "boolean", "nullarg", "none", "empty-json"]) {
          socket.on(name, (...args) => received.push({ name, args }));
        }
      });
    });
    const client = await readyClient();
    await connectTo(client, connectOptions(server), "payloads");
    const cases = [
      { id: "p1", event: "spread", payload: '[1,{"x":2},null]', expect: [1, { x: 2 }, null] },
      { id: "p2", event: "wrapped", payload: "[[1,2,3]]", expect: [[1, 2, 3]] },
      { id: "p3", event: "number", payload: "42", expect: [42] },
      { id: "p4", event: "boolean", payload: "false", expect: [false] },
      { id: "p5", event: "nullarg", payload: "null", expect: [null] },
      { id: "p6", event: "none" },
      { id: "p7", event: "none", payload: "" },
      { id: "p8", event: "empty-json", payload: "{}", expect: [{}] },
      { id: "p9", event: "wrapped", payload: "[]", expect: [] },
    ];
    let from = client.mark();
    for (const item of cases) {
      const message = { cmd: "emit", id: item.id, event: item.event };
      if (Object.prototype.hasOwnProperty.call(item, "payload")) message.payload = item.payload;
      client.send(message);
    }
    for (const item of cases) {
      await client.waitFor((m) => m.type === "reply" && m.id === item.id && m.ok === true, { from, label: "reply " + item.id });
    }
    await waitUntil(() => received.length === cases.length, "all emits delivered");
    for (const item of cases) {
      const matches = received.filter((entry) => entry.name === item.event);
      assert.ok(matches.length >= 1, "missing server event " + item.event);
    }
    const byEvent = (name) => received.filter((entry) => entry.name === name).map((entry) => entry.args);
    assert.deepStrictEqual(byEvent("spread"), [[1, { x: 2 }, null]]);
    assert.deepStrictEqual(byEvent("wrapped"), [[[1, 2, 3]], []]);
    assert.deepStrictEqual(byEvent("number"), [[42]]);
    assert.deepStrictEqual(byEvent("boolean"), [[false]]);
    assert.deepStrictEqual(byEvent("nullarg"), [[null]]);
    assert.deepStrictEqual(byEvent("none"), [[], []]);
    assert.deepStrictEqual(byEvent("empty-json"), [[{}]]);

    from = client.mark();
    client.send({ cmd: "emit", id: "bad-json", event: "spread", payload: "{bad json" });
    const badJson = await client.waitFor((m) => m.type === "reply" && m.id === "bad-json", { from, label: "bad json reply" });
    assert.strictEqual(badJson.message.ok, false);
    assert.strictEqual(badJson.message.code, "invalid_json");

    from = client.mark();
    client.send({ cmd: "emit", id: "bad-event", event: "   ", payload: "{}" });
    const badEvent = await client.waitFor((m) => m.type === "reply" && m.id === "bad-event", { from, label: "bad event reply" });
    assert.strictEqual(badEvent.message.ok, false);
    assert.strictEqual(badEvent.message.code, "invalid_event");

    assert.strictEqual((await client.close()).code, 0);
  });

  await test("incoming events forward single args, multiple args, and zero args", async () => {
    const server = await createServer(({ io }) => {
      io.on("connection", (socket) => {
        socket.on("trigger", (mode) => {
          if (mode === "single") {
            socket.emit("one", { a: 1, b: "two" });
          } else if (mode === "multi") {
            socket.emit("many", { a: 1 }, "two", 3, null);
          } else if (mode === "empty") {
            socket.emit("nothing");
          }
        });
      });
    });
    const client = await readyClient();
    const session = await connectTo(client, connectOptions(server), "incoming", {});
    assert.ok(session.from >= 0);
    let from = client.mark();
    client.send({ cmd: "emit", id: "t1", event: "trigger", payload: '"single"' });
    const single = await client.waitFor((m) => m.type === "event" && m.event === "one", { from, label: "one event" });
    assert.strictEqual(single.message.count, 1);
    assert.deepStrictEqual(single.message.args, [{ a: 1, b: "two" }]);
    assert.deepStrictEqual(JSON.parse(single.message.payload), { a: 1, b: "two" });
    assert.strictEqual(typeof single.message.ts, "number");

    from = client.mark();
    client.send({ cmd: "emit", id: "t2", event: "trigger", payload: '"multi"' });
    const many = await client.waitFor((m) => m.type === "event" && m.event === "many", { from, label: "many event" });
    assert.strictEqual(many.message.count, 4);
    assert.deepStrictEqual(many.message.args, [{ a: 1 }, "two", 3, null]);
    assert.deepStrictEqual(JSON.parse(many.message.payload), [{ a: 1 }, "two", 3, null]);

    from = client.mark();
    client.send({ cmd: "emit", id: "t3", event: "trigger", payload: '"empty"' });
    const nothing = await client.waitFor((m) => m.type === "event" && m.event === "nothing", { from, label: "nothing event" });
    assert.strictEqual(nothing.message.count, 0);
    assert.deepStrictEqual(nothing.message.args, []);
    assert.strictEqual(nothing.message.payload, "null");

    assert.strictEqual((await client.close()).code, 0);
  });

  await test("acknowledgements return values, support multiple args, and report timeouts", async () => {
    let hangDelivered = false;
    const server = await createServer(({ io }) => {
      io.on("connection", (socket) => {
        socket.on("ack:ping", (payload, cb) => {
          if (typeof cb === "function") cb({ ok: true, echo: payload });
        });
        socket.on("ack:multi", (a, b, cb) => {
          if (typeof cb === "function") cb("got", a + b);
        });
        socket.on("ack:empty", (...args) => {
          const cb = args[args.length - 1];
          if (typeof cb === "function") cb();
        });
        socket.on("no:ack", () => {});
        socket.on("hang", (...args) => {
          const cb = args[args.length - 1];
          if (typeof cb === "function") hangDelivered = true;
        });
      });
    });
    const client = await readyClient();
    await connectTo(client, connectOptions(server), "acks");

    let from = client.mark();
    client.send({ cmd: "emit", id: "ack-1", event: "ack:ping", payload: '{"n":7}', ack: true, timeout: 1000 });
    const ack = await client.waitFor((m) => m.type === "ack" && m.request_id === "ack-1", { from, label: "ack:ping result" });
    assert.strictEqual(ack.message.ok, true);
    assert.strictEqual(ack.message.event, "ack:ping");
    assert.strictEqual(ack.message.count, 1);
    assert.deepStrictEqual(ack.message.args, [{ ok: true, echo: { n: 7 } }]);
    assert.deepStrictEqual(JSON.parse(ack.message.payload), { ok: true, echo: { n: 7 } });
    assert.strictEqual(
      client.messages.slice(from).some((m) => m.type === "reply" && m.id === "ack-1"),
      false,
      "ack emits should complete with an ack message, not a reply"
    );

    from = client.mark();
    client.send({ cmd: "emit", id: "ack-2", event: "ack:multi", payload: "[2,3]", ack: true, timeout: 1000 });
    const multiAck = await client.waitFor((m) => m.type === "ack" && m.request_id === "ack-2", { from, label: "ack:multi result" });
    assert.strictEqual(multiAck.message.ok, true);
    assert.strictEqual(multiAck.message.count, 2);
    assert.deepStrictEqual(multiAck.message.args, ["got", 5]);
    assert.deepStrictEqual(JSON.parse(multiAck.message.payload), ["got", 5]);

    from = client.mark();
    client.send({ cmd: "emit", id: "ack-3", event: "ack:empty", ack: true, timeout: 1000 });
    const emptyAck = await client.waitFor((m) => m.type === "ack" && m.request_id === "ack-3", { from, label: "ack:empty result" });
    assert.strictEqual(emptyAck.message.ok, true);
    assert.strictEqual(emptyAck.message.count, 0);
    assert.strictEqual(emptyAck.message.payload, "null");

    from = client.mark();
    client.send({ cmd: "emit", id: "ack-timeout", event: "no:ack", payload: '"x"', ack: true, timeout: 160 });
    const timeoutAck = await client.waitFor((m) => m.type === "ack" && m.request_id === "ack-timeout", { from, label: "ack timeout" });
    assert.strictEqual(timeoutAck.message.ok, false);
    assert.strictEqual(timeoutAck.message.code, "ack_timeout");
    assert.strictEqual(timeoutAck.message.error, "ack timeout after 160ms");

    from = client.mark();
    client.send({ cmd: "emit", id: "ack-bad-json", event: "ack:ping", payload: "{oops", ack: true, timeout: 500 });
    const badJsonAck = await client.waitFor((m) => m.type === "ack" && m.request_id === "ack-bad-json", { from, label: "ack invalid json" });
    assert.strictEqual(badJsonAck.message.ok, false);
    assert.strictEqual(badJsonAck.message.code, "invalid_json");

    from = client.mark();
    client.send({ cmd: "emit", id: "ack-hang", event: "hang", ack: true, timeout: 5000 });
    await waitUntil(() => hangDelivered, "hang handler invoked");
    const disconnectFrom = client.mark();
    client.send({ cmd: "disconnect", id: "dc-ack" });
    const aborted = await client.waitFor((m) => m.type === "ack" && m.request_id === "ack-hang", { from: disconnectFrom, label: "ack aborted by disconnect" });
    assert.strictEqual(aborted.message.ok, false);
    assert.strictEqual(aborted.message.code, "disconnected");
    assert.ok(aborted.message.error.includes("disconnected"), aborted.message.error);
    assert.strictEqual((await client.waitExit()).code, 0);
  });

  await test("emit before connecting reports not_connected and stays usable", async () => {
    const server = await createServer(({ io }) => {
      io.on("connection", (socket) => {
        socket.on("later", (payload) => socket.emit("later:result", payload));
      });
    });
    const client = await readyClient();
    let from = client.mark();
    client.send({ cmd: "emit", id: "nc-1", event: "later", payload: "1" });
    const reply = await client.waitFor((m) => m.type === "reply" && m.id === "nc-1", { from, label: "not connected reply" });
    assert.strictEqual(reply.message.ok, false);
    assert.strictEqual(reply.message.code, "not_connected");
    from = client.mark();
    client.send({ cmd: "emit", id: "nc-2", event: "later", payload: "1", ack: true, timeout: 500 });
    const ack = await client.waitFor((m) => m.type === "ack" && m.request_id === "nc-2", { from, label: "not connected ack" });
    assert.strictEqual(ack.message.ok, false);
    assert.strictEqual(ack.message.code, "not_connected");

    await connectTo(client, connectOptions(server), "after-not-connected");
    from = client.mark();
    client.send({ cmd: "emit", id: "nc-3", event: "later", payload: '"now"' });
    const ok = await client.waitFor((m) => m.type === "reply" && m.id === "nc-3", { from, label: "emit reply after connect" });
    assert.strictEqual(ok.message.ok, true);
    const echoed = await client.waitFor((m) => m.type === "event" && m.event === "later:result", { from, label: "later:result" });
    assert.deepStrictEqual(JSON.parse(echoed.message.payload), "now");
    assert.strictEqual((await client.close()).code, 0);
  });

  console.log("\n== Bridge listeners and onAny ==");

  await test("onAny and named listeners toggle without duplicates", async () => {
    const server = await createServer(({ io }) => {
      io.on("connection", (socket) => {
        socket.on("trigger", (mode) => {
          if (mode === "alpha-beta" || mode === "all") {
            socket.emit("alpha", { mode });
            socket.emit("beta", { mode });
          }
        });
      });
    });
    const client = await readyClient();
    const session = await connectTo(client, connectOptions(server, { listeners: ["alpha"], onAny: true }), "onAny");
    assert.ok(session.from >= 0);

    const emitTrigger = async (id, mode) => {
      const start = client.mark();
      client.send({ cmd: "emit", id, event: "trigger", payload: JSON.stringify(mode) });
      await client.waitFor((m) => m.type === "reply" && m.id === id, { from: start, label: "trigger reply " + id });
      return start;
    };
    const eventsSince = (from, name) => client.messages.slice(from).filter((m) => m.type === "event" && m.event === name);

    let start = await emitTrigger("tr-1", "alpha-beta");
    await client.waitFor((m) => m.type === "event" && m.event === "beta", { from: start, label: "beta with onAny" });
    await sleep(80);
    assert.strictEqual(eventsSince(start, "alpha").length, 1, "alpha should be delivered exactly once with onAny=true");
    assert.strictEqual(eventsSince(start, "beta").length, 1, "beta should be delivered with onAny=true even if not listed");

    let from = client.mark();
    client.send({ cmd: "set_on_any", id: "oa-false", enabled: false });
    const offReply = await client.waitFor((m) => m.type === "reply" && m.id === "oa-false", { from, label: "set_on_any false reply" });
    assert.strictEqual(offReply.message.onAny, false);

    start = await emitTrigger("tr-2", "alpha-beta");
    await client.waitFor((m) => m.type === "event" && m.event === "alpha", { from: start, label: "alpha with onAny=false" });
    await sleep(150);
    assert.strictEqual(eventsSince(start, "alpha").length, 1);
    assert.strictEqual(eventsSince(start, "beta").length, 0, "unlisted event must not be forwarded when onAny=false");

    from = client.mark();
    client.send({ cmd: "listen", id: "listen-beta", event: "beta" });
    const listenReply = await client.waitFor((m) => m.type === "reply" && m.id === "listen-beta", { from, label: "listen reply" });
    assert.strictEqual(listenReply.message.ok, true);
    start = await emitTrigger("tr-3", "alpha-beta");
    await client.waitFor((m) => m.type === "event" && m.event === "beta", { from: start, label: "beta after listen" });
    await sleep(80);
    assert.strictEqual(eventsSince(start, "alpha").length, 1);
    assert.strictEqual(eventsSince(start, "beta").length, 1);

    from = client.mark();
    client.send({ cmd: "unlisten", id: "unlisten-alpha", event: "alpha" });
    const unlistenReply = await client.waitFor((m) => m.type === "reply" && m.id === "unlisten-alpha", { from, label: "unlisten reply" });
    assert.strictEqual(unlistenReply.message.ok, true);
    start = await emitTrigger("tr-4", "alpha-beta");
    await client.waitFor((m) => m.type === "event" && m.event === "beta", { from: start, label: "beta after unlisten alpha" });
    await sleep(150);
    assert.strictEqual(eventsSince(start, "alpha").length, 0, "unlistened event must not be forwarded");
    assert.strictEqual(eventsSince(start, "beta").length, 1);

    from = client.mark();
    client.send({ cmd: "set_on_any", id: "oa-true", enabled: true });
    const onReply = await client.waitFor((m) => m.type === "reply" && m.id === "oa-true", { from, label: "set_on_any true reply" });
    assert.strictEqual(onReply.message.onAny, true);
    start = await emitTrigger("tr-5", "alpha-beta");
    await client.waitFor((m) => m.type === "event" && m.event === "beta", { from: start, label: "beta with onAny back on" });
    await sleep(80);
    assert.strictEqual(eventsSince(start, "alpha").length, 1, "alpha must appear exactly once after re-enabling onAny");
    assert.strictEqual(eventsSince(start, "beta").length, 1, "beta must appear exactly once after re-enabling onAny");

    from = client.mark();
    client.send({ cmd: "listen", id: "listen-empty", event: "   " });
    const invalidListen = await client.waitFor((m) => m.type === "reply" && m.id === "listen-empty", { from, label: "invalid listen reply" });
    assert.strictEqual(invalidListen.message.ok, false);
    assert.ok(invalidListen.message.error.includes("non-empty"));
    from = client.mark();
    client.send({ cmd: "unlisten", id: "unlisten-empty", event: "" });
    const invalidUnlisten = await client.waitFor((m) => m.type === "reply" && m.id === "unlisten-empty", { from, label: "invalid unlisten reply" });
    assert.strictEqual(invalidUnlisten.message.ok, false);

    assert.strictEqual((await client.close()).code, 0);
  });

  await test("connecting with onAny disabled only receives listed events", async () => {
    const server = await createServer(({ io }) => {
      io.on("connection", (socket) => {
        socket.on("trigger", () => {
          socket.emit("alpha", 1);
          socket.emit("beta", 2);
        });
      });
    });
    const client = await readyClient();
    const session = await connectTo(client, connectOptions(server, { listeners: ["alpha"], onAny: false }), "named-only");
    assert.ok(session.from >= 0);
    const from = client.mark();
    client.send({ cmd: "emit", id: "tr", event: "trigger" });
    await client.waitFor((m) => m.type === "event" && m.event === "alpha", { from, label: "alpha event" });
    await sleep(150);
    const forwarded = client.messages.slice(from).filter((m) => m.type === "event");
    assert.deepStrictEqual(
      forwarded.map((m) => m.event),
      ["alpha"]
    );
    assert.strictEqual(JSON.parse(forwarded[0].payload), 1);
    assert.strictEqual((await client.close()).code, 0);
  });

  console.log("\nBridge integration: " + passed + " passed, " + failed + " failed");
  if (failed > 0) {
    for (const failure of failures) {
      console.log("\nFAILURE: " + failure.name + "\n" + String((failure.err && failure.err.stack) || failure.err));
    }
    process.exitCode = 1;
  }
}

main().catch((err) => {
  console.error("Bridge test runner crashed:", err);
  process.exitCode = 1;
});
