import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { WebSocketServer, WebSocket } from 'ws';

const __dirname = path.dirname(fileURLToPath(import.meta.url));

const PORT = Number(process.env.PORT || 8787);
const HA_TOKEN = process.env.HA_TOKEN || '';
const STATIC_DIR = process.env.STATIC_DIR || path.join(__dirname, '..', 'web');

if (!HA_TOKEN) {
  console.error('Set HA_TOKEN (long-lived access token) and HA_URL before starting.');
  process.exit(1);
}

// Accept http(s) URLs and normalize them to the websocket endpoint.
// HA (or a reverse proxy in front of it) may answer plain http with a 301
// redirect to https, which the ws client reports as "Unexpected server
// response: 301" — so map the scheme up front and follow redirects.
function resolveWsUrl(raw) {
  let u;
  try { u = new URL(raw); } catch { throw new Error(`HA_URL is not a valid URL: ${raw}`); }
  if (u.protocol === 'http:') u.protocol = 'ws:';
  else if (u.protocol === 'https:') u.protocol = 'wss:';
  else if (u.protocol !== 'ws:' && u.protocol !== 'wss:') {
    throw new Error(`HA_URL must be http(s) or ws(s), got: ${raw}`);
  }
  if (u.pathname === '/' || u.pathname === '') u.pathname = '/api/websocket';
  return u.toString();
}

const HA_URL = resolveWsUrl(process.env.HA_URL || 'http://homeassistant.local:8123');

// ---------------------------------------------------------------------------
// Home Assistant upstream connection
// ---------------------------------------------------------------------------

let ha = null; // { ws, msgId, pending: Map<id, {resolve,reject}>, subscribed }

function haConnect(attempt = 0) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(HA_URL, {
      // Follow 301/302/307/308 redirects (e.g. http -> https on a reverse proxy).
      followRedirects: true,
      handshakeTimeout: 10000,
    });
    const state = { ws, msgId: 1, pending: new Map(), subscribed: false, ready: false };

    ws.on('message', (data) => {
      let msg;
      try { msg = JSON.parse(data.toString()); } catch { return; }

      if (msg.type === 'auth_required') {
        ws.send(JSON.stringify({ type: 'auth', access_token: HA_TOKEN }));
        return;
      }
      if (msg.type === 'auth_ok') {
        state.ready = true;
        resolve(state);
        return;
      }
      if (msg.type === 'auth_invalid') {
        const hint = HA_TOKEN.length > 60
          ? ` (token looks like ${HA_TOKEN.length} chars — long-lived tokens are ~268 chars starting with "eyJ"; check for truncation or extra whitespace)`
          : '';
        reject(new Error(`HA auth invalid: ${msg.message}${hint}`));
        return;
      }
      if (msg.type === 'result') {
        // HA sends unsolicited results (e.g. for subscribe_events) with no
        // matching pending request — ignore those instead of erroring.
        const entry = state.pending.get(msg.id);
        if (!entry) return;
        state.pending.delete(msg.id);
        if (msg.success) entry.resolve(msg.result);
        else entry.reject(new Error(msg.error ? msg.error.message : JSON.stringify(msg)));
        return;
      }
      if (msg.type === 'event') {
        broadcastHaEvent(msg.event);
      }
    });

    ws.on('error', (err) => {
      if (!state.ready) {
        reject(new Error(`${err.message} (url: ${HA_URL})`));
      }
    });
    ws.on('unexpected-response', (req, res) => {
      if (!state.ready) {
        reject(new Error(`Unexpected server response: ${res.statusCode} ${res.statusMessage || ''} (url: ${HA_URL}, location: ${res.headers.location || 'none'})`));
      }
    });
    ws.on('close', () => {
      state.ready = false;
      for (const [, entry] of state.pending) entry.reject(new Error('HA connection closed'));
      state.pending.clear();
      broadcastToClients({ kind: 'ha_disconnected' });
      setTimeout(() => {
        haConnect(attempt + 1).then((s) => { ha = s; subscribeStates(s); }).catch((e) => console.error('HA reconnect failed:', e.message));
      }, 5000);
    });
  });
}

function haRequest(state, type, params = {}) {
  return new Promise((resolve, reject) => {
    if (!state || !state.ready || state.ws.readyState !== WebSocket.OPEN) {
      reject(new Error('HA not connected'));
      return;
    }
    const id = state.msgId++;
    state.pending.set(id, { resolve, reject });
    state.ws.send(JSON.stringify({ id, type, ...params }));
    setTimeout(() => {
      if (state.pending.has(id)) {
        state.pending.delete(id);
        reject(new Error(`HA request ${type} timed out`));
      }
    }, 15000);
  });
}

async function subscribeStates(state) {
  try {
    await haRequest(state, 'subscribe_events', { event_type: 'state_changed' });
    state.subscribed = true;
    console.log('Subscribed to HA state_changed events');
  } catch (e) {
    console.error('Subscribe failed:', e.message);
  }
}

// ---------------------------------------------------------------------------
// Client fan-out
// ---------------------------------------------------------------------------

const clients = new Set();

function broadcastToClients(obj) {
  const data = JSON.stringify(obj);
  for (const ws of clients) {
    if (ws.readyState === WebSocket.OPEN) ws.send(data);
  }
}

// HA events can carry huge payloads (e.g. camera snapshots as base64 data
// URLs). Godot's WebSocketPeer closes oversized frames with code 1009,
// so skip oversized events rather than killing the client connection.
function broadcastHaEvent(event) {
  const type = event && event.event_type;
  if (type === 'call_service' || type === 'homeassistant_event') return;
  const data = JSON.stringify({ kind: 'ha_event', event });
  const size = Buffer.byteLength(data);
  if (size > SNAPSHOT_CHUNK_SIZE) {
    console.warn(`Skipping oversized ha_event (${size} bytes, type=${type})`);
    return;
  }
  for (const ws of clients) {
    if (ws.readyState === WebSocket.OPEN) ws.send(data);
  }
}

// Resolve a request that some HA versions may not support — fall back to
// `fallback` instead of failing the whole snapshot.
async function optionalRequest(type, fallback) {
  try {
    return await haRequest(ha, type);
  } catch (e) {
    console.warn(`Optional request ${type} failed: ${e.message} — using fallback`);
    return fallback;
  }
}

// Godot's WebSocketPeer does not negotiate permessage-deflate and enforces a
// ~1MB receive limit, so the full snapshot (~1.2MB) gets the connection closed
// with code 1009. Split the serialized snapshot into chunks the client
// reassembles before parsing.
const SNAPSHOT_CHUNK_SIZE = 48 * 1024;

function sendSnapshot(ws) {
  return buildSnapshot().then((snap) => {
    const payload = JSON.stringify({ kind: 'snapshot', data: snap });
    // Slice on the UTF-8 wire bytes, not UTF-16 code units, so each chunk's
    // serialized size stays under the limit even with multi-byte characters.
    const payloadBytes = Buffer.from(payload, 'utf8');
    const total = Math.ceil(payloadBytes.length / SNAPSHOT_CHUNK_SIZE);
    for (let i = 0; i < total; i++) {
      const slice = payloadBytes.subarray(i * SNAPSHOT_CHUNK_SIZE, (i + 1) * SNAPSHOT_CHUNK_SIZE).toString('utf8');
      const chunk = JSON.stringify({
        kind: 'snapshot_chunk',
        id: 'snap',
        index: i,
        total,
        data: slice,
      });
      console.log(`chunk ${i}/${total - 1}: ${Buffer.byteLength(chunk)} bytes`);
      ws.send(chunk);
    }
    console.log(`Sent snapshot (${payloadBytes.length} bytes in ${total} chunks)`);
  });
}

async function buildSnapshot() {
  // Floors live in the floor registry; try the modern command first, then
  // fall back to the legacy one, then to an empty list.
  let floors;
  try {
    floors = await haRequest(ha, 'config/floor_registry/list');
  } catch (e) {
    floors = await optionalRequest('floors/list', []);
  }
  const [areas, entities, states] = await Promise.all([
    haRequest(ha, 'config/area_registry/list'),
    haRequest(ha, 'config/entity_registry/list'),
    haRequest(ha, 'get_states'),
  ]);
  // entity_id -> area_id map for the client's layout generator
  const entityCatalog = {};
  for (const e of entities) {
    if (e.area_id) entityCatalog[e.entity_id] = e.area_id;
  }
  return { floors, areas, entity_catalog: entityCatalog, states };
}

// ---------------------------------------------------------------------------
// HTTP + WebSocket server
// ---------------------------------------------------------------------------

const MIME = {
  '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css',
  '.json': 'application/json', '.png': 'image/png', '.jpg': 'image/jpeg',
  '.svg': 'image/svg+xml', '.wasm': 'application/wasm', '.pck': 'application/octet-stream',
};

const server = http.createServer(async (req, res) => {
  if (req.url === '/api/snapshot') {
    try {
      const snap = await buildSnapshot();
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify(snap));
    } catch (e) {
      res.writeHead(502); res.end(e.message);
    }
    return;
  }
  if (req.url === '/health') {
    res.writeHead(200, { 'Content-Type': 'text/plain' });
    res.end('ok');
    return;
  }

  // Static file serving (for the Godot web export, if present)
  const filePath = path.join(STATIC_DIR, req.url === '/' ? 'index.html' : req.url);
  if (filePath.startsWith(STATIC_DIR) && fs.existsSync(filePath) && fs.statSync(filePath).isFile()) {
    res.writeHead(200, { 'Content-Type': MIME[path.extname(filePath)] || 'application/octet-stream' });
    fs.createReadStream(filePath).pipe(res);
    return;
  }
  res.writeHead(404); res.end('not found');
});

const wss = new WebSocketServer({ server, path: '/ws' });

wss.on('connection', (ws) => {
  clients.add(ws);
  console.log(`Client connected (${clients.size} total)`);

  ws.on('message', async (data) => {
    let msg;
    try { msg = JSON.parse(data.toString()); } catch { return; }

    try {
      switch (msg.type) {
        case 'hello': {
          await sendSnapshot(ws);
          break;
        }
        case 'ha_request': {
          // HA expects params at the top level of the message, not nested.
          const { type: _ignored, id: _ignoredId, request_type, params, ...rest } = msg;
          console.log(`ha_request: ${request_type}`, JSON.stringify(params || {}));
          const result = await haRequest(ha, request_type, { ...(params || {}), ...rest });
          ws.send(JSON.stringify({ kind: 'result', id: msg.id, result }));
          break;
        }
        case 'call_service': {
          const result = await haRequest(ha, 'call_service', {
            domain: msg.domain, service: msg.service,
            service_data: msg.service_data || {}, target: msg.target || {},
          });
          ws.send(JSON.stringify({ kind: 'result', id: msg.id, result }));
          break;
        }
        default:
          ws.send(JSON.stringify({ kind: 'error', message: `unknown type ${msg.type}` }));
      }
    } catch (e) {
      console.error(`ha_request failed (${msg.request_type || msg.type}):`, e.message);
      ws.send(JSON.stringify({ kind: 'error', id: msg.id, message: e.message }));
    }
  });

  ws.on('close', () => {
    clients.delete(ws);
    console.log(`Client disconnected (${clients.size} total)`);
  });
});

haConnect()
  .then((s) => { ha = s; console.log(`Connected to HA at ${HA_URL}`); return subscribeStates(s); })
  .catch((e) => console.error('Initial HA connect failed:', e.message));

server.listen(PORT, () => {
  console.log(`wanderhome proxy listening on http://localhost:${PORT} (ws path: /ws)`);
});