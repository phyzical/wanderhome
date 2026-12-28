import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { WebSocketServer, WebSocket } from 'ws';

const __dirname = path.dirname(fileURLToPath(import.meta.url));

const PORT = Number(process.env.PORT || 8787);
const HA_URL = process.env.HA_URL || 'ws://homeassistant.local:8123/api/websocket';
const HA_TOKEN = process.env.HA_TOKEN || '';
const STATIC_DIR = process.env.STATIC_DIR || path.join(__dirname, '..', 'web');

if (!HA_TOKEN) {
  console.error('Set HA_TOKEN (long-lived access token) and HA_URL before starting.');
  process.exit(1);
}

// ---------------------------------------------------------------------------
// Home Assistant upstream connection
// ---------------------------------------------------------------------------

let ha = null; // { ws, msgId, pending: Map<id, {resolve,reject}>, subscribed }

function haConnect() {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(HA_URL);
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
        reject(new Error(`HA auth invalid: ${msg.message}`));
        return;
      }
      if (msg.type === 'result') {
        const entry = state.pending.get(msg.id);
        if (entry) {
          state.pending.delete(msg.id);
          if (msg.success) entry.resolve(msg.result);
          else entry.reject(new Error(JSON.stringify(msg)));
        }
        return;
      }
      if (msg.type === 'event') {
        broadcastToClients({ kind: 'ha_event', event: msg.event });
      }
    });

    ws.on('error', (err) => { if (!state.ready) reject(err); });
    ws.on('close', () => {
      state.ready = false;
      for (const [, entry] of state.pending) entry.reject(new Error('HA connection closed'));
      state.pending.clear();
      broadcastToClients({ kind: 'ha_disconnected' });
      setTimeout(() => {
        haConnect().then((s) => { ha = s; subscribeStates(s); }).catch((e) => console.error('HA reconnect failed:', e.message));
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

async function buildSnapshot() {
  const [floors, areas, entities, states] = await Promise.all([
    haRequest(ha, 'floors/list'),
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
          const snap = await buildSnapshot();
          ws.send(JSON.stringify({ kind: 'snapshot', data: snap }));
          break;
        }
        case 'ha_request': {
          const result = await haRequest(ha, msg.request_type, msg.params || {});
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