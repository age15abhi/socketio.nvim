#!/usr/bin/env node
"use strict";

const readline = require("readline");
const { io } = require("socket.io-client");

const PROTOCOL_VERSION = 1;
const DEFAULT_ACK_TIMEOUT = 5000;

let socket = null;
let manager = null;
let currentTarget = null;
let currentNamespace = "/";
let listeners = new Set();
let onAny = true;
let intentionalDisconnect = false;
let shuttingDown = false;
let lastConnectError = null;
let statusKey = null;

const namedHandlers = new Map();
const pendingAcks = new Map();

function logDiag(...args) {
  try {
    console.error("[socketio-bridge]", ...args);
  } catch (_) {
    /* ignore */
  }
}

function send(message) {
  if (shuttingDown && message && message.type !== "reply" && message.type !== "status" && message.type !== "shutdown" && message.type !== "pong") {
    return;
  }
  let line;
  try {
    line = JSON.stringify(message);
  } catch (err) {
    logDiag("failed to serialize message", err);
    line = JSON.stringify({
      type: "error",
      scope: "protocol",
      code: "serialize_error",
      message: "Failed to serialize message: " + errMessage(err),
      ts: Date.now(),
    });
  }
  try {
    process.stdout.write(line + "\n");
  } catch (err) {
    logDiag("failed to write stdout", err);
  }
}

function errMessage(err) {
  if (!err) return "Unknown error";
  if (typeof err === "string") return err;
  if (err.message) return String(err.message);
  try {
    return JSON.stringify(err);
  } catch (_) {
    return String(err);
  }
}

function now() {
  return Date.now();
}

function normalizeNamespace(ns) {
  let value = typeof ns === "string" ? ns.trim() : "";
  if (!value) return "/";
  if (!value.startsWith("/")) value = "/" + value;
  if (value.length > 1) value = value.replace(/\/+$/, "");
  return value || "/";
}

function resolveTarget(url, namespace) {
  let raw = typeof url === "string" ? url.trim() : "";
  if (!raw) throw new Error("url is required");
  if (!/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(raw)) raw = "http://" + raw;
  let parsed;
  try {
    parsed = new URL(raw);
  } catch (_) {
    throw new Error("Invalid URL: " + url);
  }
  const ns = normalizeNamespace(namespace);
  if (ns !== "/") {
    const clean = ns.replace(/\/+$/, "");
    const existing = parsed.pathname.replace(/\/+$/, "");
    if (existing !== clean) parsed.pathname = clean;
  }
  let result = parsed.toString();
  if (result.endsWith("/") && parsed.pathname === "/" && !parsed.search && !parsed.hash) {
    result = result.slice(0, -1);
  }
  return result;
}

function safeStringify(value) {
  if (value === undefined) return "null";
  try {
    const out = JSON.stringify(value);
    return out === undefined ? "null" : out;
  } catch (err) {
    try {
      return JSON.stringify(String(value));
    } catch (_) {
      return "null";
    }
  }
}

function payloadFromArgs(args) {
  if (!Array.isArray(args) || args.length === 0) return "null";
  if (args.length === 1) return safeStringify(args[0]);
  return safeStringify(args);
}

function transportName() {
  try {
    if (socket && socket.io && socket.io.engine && socket.io.engine.transport) {
      return socket.io.engine.transport.name || null;
    }
  } catch (_) {
    /* ignore */
  }
  return null;
}

function resolveNamespace() {
  try {
    if (socket && socket.nsp) return socket.nsp;
  } catch (_) {
    /* ignore */
  }
  return currentNamespace;
}

function sendStatus(status, extra) {
  const connected = status === "connected" && socket && socket.connected;
  const message = {
    type: "status",
    status,
    socket_id: connected ? socket.id || null : null,
    transport: connected ? transportName() : null,
    url: currentTarget,
    namespace: resolveNamespace(),
    ts: now(),
  };
  if (extra && typeof extra === "object") {
    for (const key of Object.keys(extra)) {
      if (extra[key] !== undefined) message[key] = extra[key];
    }
  }
  const key = [message.status, message.socket_id, message.transport, message.error || "", message.reason || ""].join("|");
  if (key === statusKey) return;
  statusKey = key;
  send(message);
}

function markConnected() {
  if (!socket || !socket.connected) return;
  lastConnectError = null;
  sendStatus("connected");
}

function attachEngineHooks(targetSocket) {
  try {
    const engine = targetSocket && targetSocket.io && targetSocket.io.engine;
    if (!engine || engine.__socketioNvimHooked) return;
    engine.__socketioNvimHooked = true;
    engine.on("upgrade", () => {
      if (targetSocket === socket) {
        statusKey = null;
        sendStatus("connected");
      }
    });
    engine.on("error", (err) => {
      if (targetSocket !== socket) return;
      send({
        type: "error",
        scope: "engine",
        code: "engine_error",
        message: errMessage(err),
        ts: now(),
      });
    });
  } catch (err) {
    logDiag("failed to attach engine hooks", err);
  }
}

function forwardEvent(event, args) {
  send({
    type: "event",
    event,
    args,
    count: args.length,
    payload: payloadFromArgs(args),
    namespace: resolveNamespace(),
    ts: now(),
  });
}

function anyEventHandler(event, ...args) {
  forwardEvent(event, args);
}

function detachEventHandlers() {
  if (!socket) {
    namedHandlers.clear();
    return;
  }
  try {
    if (typeof socket.offAny === "function") socket.offAny(anyEventHandler);
  } catch (err) {
    logDiag("offAny failed", err);
  }
  for (const [name, handler] of namedHandlers.entries()) {
    try {
      socket.off(name, handler);
    } catch (err) {
      logDiag("off failed for " + name, err);
    }
  }
  namedHandlers.clear();
}

function attachNamedHandler(name) {
  if (!socket || onAny || namedHandlers.has(name)) return;
  const handler = (...args) => {
    if (socket) forwardEvent(name, args);
  };
  namedHandlers.set(name, handler);
  try {
    socket.on(name, handler);
  } catch (err) {
    namedHandlers.delete(name);
    logDiag("on failed for " + name, err);
  }
}

function attachEventHandlers() {
  if (!socket) return;
  detachEventHandlers();
  if (onAny) {
    try {
      socket.onAny(anyEventHandler);
    } catch (err) {
      logDiag("onAny failed", err);
    }
  } else {
    for (const name of listeners) attachNamedHandler(name);
  }
}

function attachManagerHooks(mgr) {
  if (!mgr) return;
  mgr.on("reconnect_attempt", () => {
    if (intentionalDisconnect) return;
    sendStatus("reconnecting");
  });
  mgr.on("reconnect_error", (err) => {
    if (intentionalDisconnect) return;
    const message = errMessage(err);
    sendStatus("reconnecting", { error: message });
  });
  mgr.on("reconnect_failed", () => {
    if (intentionalDisconnect) return;
    sendStatus("disconnected", { error: "Reconnection failed" });
    send({
      type: "error",
      scope: "reconnect",
      code: "reconnect_failed",
      message: "Reconnection failed",
      ts: now(),
    });
  });
  mgr.on("open", () => {
    if (socket) attachEngineHooks(socket);
  });
}

function failPendingAcks(message, code) {
  if (pendingAcks.size === 0) return;
  const entries = Array.from(pendingAcks.entries());
  pendingAcks.clear();
  for (const [requestId, entry] of entries) {
    send({
      type: "ack",
      request_id: requestId,
      event: entry.event,
      ok: false,
      error: message,
      code,
      ts: now(),
    });
  }
}

function cleanupSocket() {
  const old = socket;
  socket = null;
  manager = null;
  namedHandlers.clear();
  if (!old) return;
  try {
    old.removeAllListeners();
  } catch (err) {
    logDiag("removeAllListeners failed", err);
  }
  try {
    if (typeof old.offAny === "function") old.offAny();
  } catch (_) {
    /* ignore */
  }
  try {
    old.disconnect();
  } catch (_) {
    /* ignore */
  }
  try {
    old.close();
  } catch (_) {
    /* ignore */
  }
}

function sendReply(id, payload) {
  if (id === undefined || id === null) return;
  const message = Object.assign({ type: "reply", id, ok: true }, payload || {});
  send(message);
}

function sendReplyError(message, code) {
  if (message.id === undefined || message.id === null) {
    send({
      type: "error",
      scope: "protocol",
      code,
      message,
      ts: now(),
    });
    return;
  }
  send({
    type: "reply",
    id: message.id,
    ok: false,
    error: code || "error",
    ts: now(),
  });
}

function buildClientOptions(raw) {
  const opts = {
    path: raw.path || "/socket.io",
    reconnection: raw.reconnection !== false,
    autoConnect: true,
    forceNew: true,
    timeout: Number.isFinite(raw.timeout) && raw.timeout > 0 ? raw.timeout : 10000,
  };
  if (Array.isArray(raw.transports) && raw.transports.length > 0) {
    opts.transports = raw.transports.filter((t) => t === "websocket" || t === "polling");
  }
  if (raw.auth && typeof raw.auth === "object" && !Array.isArray(raw.auth)) opts.auth = raw.auth;
  if (raw.extraHeaders && typeof raw.extraHeaders === "object" && !Array.isArray(raw.extraHeaders)) {
    opts.extraHeaders = raw.extraHeaders;
  }
  if (raw.query && typeof raw.query === "object" && !Array.isArray(raw.query)) opts.query = raw.query;
  for (const key of ["reconnectionAttempts", "reconnectionDelay", "reconnectionDelayMax", "randomizationFactor"]) {
    if (Number.isFinite(raw[key])) opts[key] = raw[key];
  }
  if (typeof raw.withCredentials === "boolean") opts.withCredentials = raw.withCredentials;
  return opts;
}

function handleConnect(msg) {
  const raw = msg.options && typeof msg.options === "object" ? msg.options : {};
  const ns = normalizeNamespace(raw.namespace || "/");
  let target;
  try {
    target = resolveTarget(raw.url, ns);
  } catch (err) {
    const text = errMessage(err);
    sendStatusForFailure(text);
    sendReply(msg.id, { ok: false, error: text });
    send({ type: "error", scope: "connect", code: "invalid_options", message: text, ts: now() });
    return;
  }

  intentionalDisconnect = false;
  failPendingAcks("Socket replaced before acknowledgement", "disconnected");
  cleanupSocket();
  statusKey = null;
  lastConnectError = null;

  currentTarget = target;
  currentNamespace = ns;
  listeners = new Set(
    Array.isArray(raw.listeners) ? raw.listeners.filter((name) => typeof name === "string" && name.length > 0) : []
  );
  onAny = raw.onAny !== false;

  const clientOptions = buildClientOptions(raw);
  sendStatus("connecting");

  let newSocket;
  try {
    newSocket = io(target, clientOptions);
  } catch (err) {
    const text = errMessage(err);
    sendStatus("disconnected", { error: text });
    send({ type: "error", scope: "connect", code: "connect_error", message: text, ts: now() });
    sendReply(msg.id, { ok: false, error: text });
    return;
  }

  socket = newSocket;
  manager = newSocket.io;
  attachManagerHooks(manager);

  newSocket.on("connect", () => {
    if (newSocket !== socket) return;
    attachEngineHooks(newSocket);
    markConnected();
  });

  newSocket.on("disconnect", (reason) => {
    if (newSocket !== socket) return;
    failPendingAcks("Socket disconnected before acknowledgement", "disconnected");
    if (intentionalDisconnect) {
      sendStatus("disconnected", { reason });
      return;
    }
    const retrying = !!newSocket.active;
    if (retrying) {
      sendStatus("reconnecting", { reason, error: "disconnected: " + reason });
    } else {
      sendStatus("disconnected", {
        reason,
        error: reason === "io server disconnect" ? "Disconnected by server (io server disconnect)" : undefined,
      });
    }
  });

  newSocket.on("connect_error", (err) => {
    if (newSocket !== socket) return;
    const message = errMessage(err);
    const retrying = !!newSocket.active;
    sendStatus(retrying ? "reconnecting" : "disconnected", { error: message });
    if (message !== lastConnectError) {
      lastConnectError = message;
      const payload = {
        type: "error",
        scope: "connect",
        code: "connect_error",
        message,
        ts: now(),
      };
      if (err && err.data !== undefined) payload.data = err.data;
      send(payload);
    }
  });

  attachEventHandlers();
  sendReply(msg.id, {});
}

function sendStatusForFailure(message) {
  currentTarget = currentTarget || null;
  send({
    type: "status",
    status: "disconnected",
    socket_id: null,
    transport: null,
    url: currentTarget,
    namespace: currentNamespace,
    error: message,
    ts: now(),
  });
}

function handleEmit(msg) {
  const event = typeof msg.event === "string" ? msg.event.trim() : "";
  const wantsAck = !!msg.ack;
  const requestId = msg.id;

  if (!event) {
    replyEmitFailure(msg, wantsAck, "invalid_event", "Event name must be a non-empty string");
    return;
  }

  let args = [];
  if (msg.payload !== undefined && msg.payload !== null) {
    if (typeof msg.payload === "string") {
      if (msg.payload.trim() === "") {
        args = [];
      } else {
        try {
          const parsed = JSON.parse(msg.payload);
          args = Array.isArray(parsed) ? parsed : [parsed];
        } catch (err) {
          replyEmitFailure(msg, wantsAck, "invalid_json", "Invalid JSON payload: " + errMessage(err));
          return;
        }
      }
    } else if (Array.isArray(msg.payload)) {
      args = msg.payload;
    } else {
      args = [msg.payload];
    }
  }

  if (!socket || !socket.connected) {
    replyEmitFailure(msg, wantsAck, "not_connected", "Not connected to a Socket.IO server");
    return;
  }

  if (!wantsAck) {
    try {
      socket.emit(event, ...args);
    } catch (err) {
      if (requestId !== undefined && requestId !== null) {
        send({ type: "reply", id: requestId, ok: false, error: errMessage(err), code: "emit_error", ts: now() });
      } else {
        send({ type: "error", scope: "emit", code: "emit_error", message: errMessage(err), ts: now() });
      }
      return;
    }
    sendReply(requestId, { event });
    return;
  }

  const timeoutMs = Number.isFinite(msg.timeout) && msg.timeout > 0 ? msg.timeout : DEFAULT_ACK_TIMEOUT;
  const key = requestId !== undefined && requestId !== null ? String(requestId) : "ack-" + now() + "-" + Math.random();
  pendingAcks.set(key, { event });

  try {
    socket.timeout(timeoutMs).emit(event, ...args, (err, ...responses) => {
      if (!pendingAcks.has(key)) return;
      pendingAcks.delete(key);
      if (err) {
        const rawMessage = errMessage(err);
        let code = "ack_error";
        let text = rawMessage;
        if (/timed out/i.test(rawMessage)) {
          code = "ack_timeout";
          text = "ack timeout after " + timeoutMs + "ms";
        }
        send({
          type: "ack",
          request_id: requestId,
          event,
          ok: false,
          error: text,
          code,
          ts: now(),
        });
        return;
      }
      send({
        type: "ack",
        request_id: requestId,
        event,
        ok: true,
        args: responses,
        count: responses.length,
        payload: payloadFromArgs(responses),
        ts: now(),
      });
    });
  } catch (err) {
    pendingAcks.delete(key);
    send({
      type: "ack",
      request_id: requestId,
      event,
      ok: false,
      error: errMessage(err),
      code: "emit_error",
      ts: now(),
    });
  }
}

function replyEmitFailure(msg, wantsAck, code, message) {
  if (wantsAck) {
    send({
      type: "ack",
      request_id: msg.id,
      event: msg.event,
      ok: false,
      error: message,
      code,
      ts: now(),
    });
    return;
  }
  if (msg.id !== undefined && msg.id !== null) {
    send({ type: "reply", id: msg.id, ok: false, error: message, code, ts: now() });
  } else {
    send({ type: "error", scope: "emit", code, message, ts: now() });
  }
}

function handleListen(msg) {
  const event = typeof msg.event === "string" ? msg.event.trim() : "";
  if (!event) {
    sendReply(msg.id, { ok: false, error: "Event name must be a non-empty string" });
    return;
  }
  listeners.add(event);
  if (!onAny) attachNamedHandler(event);
  sendReply(msg.id, { event });
}

function handleUnlisten(msg) {
  const event = typeof msg.event === "string" ? msg.event.trim() : "";
  if (!event) {
    sendReply(msg.id, { ok: false, error: "Event name must be a non-empty string" });
    return;
  }
  listeners.delete(event);
  const handler = namedHandlers.get(event);
  if (handler && socket) {
    try {
      socket.off(event, handler);
    } catch (err) {
      logDiag("off failed for " + event, err);
    }
    namedHandlers.delete(event);
  }
  sendReply(msg.id, { event });
}

function handleSetOnAny(msg) {
  onAny = msg.enabled !== false;
  if (socket) attachEventHandlers();
  sendReply(msg.id, { onAny });
}

function shutdown(code) {
  if (shuttingDown) return;
  shuttingDown = true;
  intentionalDisconnect = true;
  try {
    failPendingAcks("Bridge is shutting down", "disconnected");
  } catch (err) {
    logDiag("failPendingAcks failed during shutdown", err);
  }
  try {
    cleanupSocket();
  } catch (err) {
    logDiag("cleanupSocket failed during shutdown", err);
  }
  try {
    if (rl) rl.close();
  } catch (_) {
    /* ignore */
  }
  try {
    process.stdin.pause();
  } catch (_) {
    /* ignore */
  }
  try {
    process.stdin.destroy();
  } catch (_) {
    /* ignore */
  }
  process.exitCode = code || 0;
  const guard = setTimeout(() => process.exit(code || 0), 750);
  if (typeof guard.unref === "function") guard.unref();
}

function handleDisconnect(msg) {
  intentionalDisconnect = true;
  failPendingAcks("Socket disconnected before acknowledgement", "disconnected");
  cleanupSocket();
  statusKey = null;
  sendStatus("disconnected", { reason: "io client disconnect" });
  sendReply(msg.id, {});
  shutdown(0);
}

function handleMessage(msg) {
  if (!msg || typeof msg !== "object" || Array.isArray(msg)) {
    send({
      type: "error",
      scope: "protocol",
      code: "invalid_message",
      message: "Message must be a JSON object",
      ts: now(),
    });
    return;
  }
  const cmd = msg.cmd;
  const id = msg.id;
  try {
    switch (cmd) {
      case "connect":
        handleConnect(msg);
        break;
      case "disconnect":
        handleDisconnect(msg);
        break;
      case "emit":
        handleEmit(msg);
        break;
      case "listen":
        handleListen(msg);
        break;
      case "unlisten":
        handleUnlisten(msg);
        break;
      case "set_on_any":
        handleSetOnAny(msg);
        break;
      case "ping":
        send({ type: "pong", id, ts: now() });
        break;
      case "shutdown":
        sendReply(id, {});
        send({ type: "shutdown", ok: true, ts: now() });
        shutdown(0);
        break;
      default:
        send({
          type: "reply",
          id,
          ok: false,
          error: "unknown command: " + String(cmd),
          code: "unknown_command",
          ts: now(),
        });
    }
  } catch (err) {
    logDiag("command failed", cmd, err);
    if (msg.ack) {
      send({
        type: "ack",
        request_id: id,
        event: msg.event,
        ok: false,
        error: errMessage(err),
        code: "internal_error",
        ts: now(),
      });
    } else {
      send({
        type: "reply",
        id,
        ok: false,
        error: errMessage(err),
        code: "internal_error",
        ts: now(),
      });
      send({ type: "error", scope: "bridge", code: "internal_error", message: errMessage(err), ts: now() });
    }
  }
}

process.stdout.on("error", (err) => {
  if (err && (err.code === "EPIPE" || err.code === "ERR_STREAM_DESTROYED")) {
    process.exit(0);
  }
  logDiag("stdout error", err);
});

process.stderr.on("error", () => {
  /* ignore */
});

const rl = readline.createInterface({
  input: process.stdin,
  crlfDelay: Infinity,
  terminal: false,
});

let lineQueue = Promise.resolve();
rl.on("line", (line) => {
  lineQueue = lineQueue.then(() => {
    const trimmed = line.trim();
    if (!trimmed) return;
    let msg;
    try {
      msg = JSON.parse(trimmed);
    } catch (err) {
      send({
        type: "error",
        scope: "protocol",
        code: "invalid_json",
        message: "Invalid NDJSON input: " + errMessage(err),
        ts: now(),
      });
      return;
    }
    handleMessage(msg);
  }).catch((err) => {
    logDiag("line handler failed", err);
  });
});

rl.on("close", () => {
  shutdown(0);
});

process.on("SIGINT", () => shutdown(0));
process.on("SIGTERM", () => shutdown(0));

process.on("uncaughtException", (err) => {
  logDiag("uncaught exception", err);
  send({
    type: "error",
    scope: "bridge",
    code: "uncaught_exception",
    message: errMessage(err),
    ts: now(),
  });
  shutdown(1);
});

process.on("unhandledRejection", (reason) => {
  logDiag("unhandled rejection", reason);
  send({
    type: "error",
    scope: "bridge",
    code: "unhandled_rejection",
    message: errMessage(reason),
    ts: now(),
  });
});

send({
  type: "ready",
  protocol: PROTOCOL_VERSION,
  pid: process.pid,
  node: process.version,
  ts: now(),
});
