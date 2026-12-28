# wanderhome

Walk around your house in a game-style app and control your Home Assistant entities.

wanderhome connects to your Home Assistant instance, pulls your floors, areas (rooms),
and entities, and **dynamically generates a walkable schematic layout of your home** —
no manual floorplan uploads required.

## Architecture

```
┌─────────────┐     WebSocket      ┌──────────────┐    WebSocket     ┌─────────────────┐
│ Godot client │ ◄───────────────► │  Local proxy  │ ◄──────────────► │ Home Assistant  │
│ (desktop /   │   ws://localhost  │  (Node.js)    │  ws://ha:8123/api│  /api/websocket │
│  mobile/web) │                   │  auth + fanout │                  │                 │
└─────────────┘                    └──────────────┘                   └─────────────────┘
```

- **`client/`** — Godot 4.x project. Login screen, dynamic house generation from
  HA area/floor data, first-person "walking" navigation, entity control popups.
- **`proxy/`** — Tiny Node.js server. Holds your HA long-lived access token,
  authenticates to HA's WebSocket API, subscribes to state changes, and fans out
  a single unified stream to connected clients. Also serves the Godot web export.

## Why a proxy?

- Browsers block direct WebSocket connections from a web export to HA (CORS/origin).
- The token never has to be embedded in the exported game client.
- One code path for all export targets (desktop, mobile, web).

## Quick start

### 1. Get a Home Assistant access token

In HA: **Profile → Security → Long-lived access tokens → Create Token**.

### 2. Run the proxy

```bash
cd proxy
npm install
HA_URL=ws://homeassistant.local:8123/api/websocket \
HA_TOKEN=your_long_lived_token \
npm start
```

The proxy listens on `http://localhost:8787` (configurable via `PORT`).

### 3. Run the Godot client

Open `client/project.godot` in Godot 4.x and press F5 (or run headless):

```bash
cd client
godot --path . 
```

Enter your HA URL + token in the login screen (or point it at the local proxy).
The house is generated from your areas and floors automatically.

## Roadmap

- [x] HA WebSocket client (auth, state subscription, service calls)
- [x] Dynamic layout generation from floor/area registry
- [x] First-person walking + entity interaction
- [ ] Per-entity UI (light sliders, climate, media players, scenes)
- [ ] Optional Easy Floorplan image backdrops
- [ ] Multi-floor navigation (stairs/elevator transitions)
- [ ] Web export via proxy static serving

## License

MIT