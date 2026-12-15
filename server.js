// Crewdesk server. Zero dependencies. Run: node server.js
// Ticket flow: pending_approval -> approved -> in_progress -> done
//                               \-> rejected
// A ticket can only be started after the owner (or its creator) approves it.
// Developers join by themselves: their Claude calls /register with the team join code (team.json),
// and the server adds them to developers.json.

const http = require("node:http");
const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");

const PORT = process.env.PORT || 4000;
// The address developers use from anywhere (e.g. the Tailscale name). Shown in the invite.
const PUBLIC_URL = (process.env.PUBLIC_URL || "").replace(/\/+$/, "") || null;
const DATA_FILE = path.join(__dirname, "data.json");
const DEVS_FILE = path.join(__dirname, "developers.json");
const TEAM_FILE = path.join(__dirname, "team.json");
// First start: create developers.json with just the owner (name from OWNER_NAME or this computer's user)
let firstRunToken = null;
if (!fs.existsSync(DEVS_FILE)) {
  const name = process.env.OWNER_NAME || require("node:os").userInfo().username;
  const id = name.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "") || "owner";
  firstRunToken = crypto.randomBytes(24).toString("hex");
  const owner = { id, name, role: "owner", token: firstRunToken, owns: [], projects: [] };
  fs.writeFileSync(DEVS_FILE, JSON.stringify([owner], null, 2), { mode: 0o600 });
}
const DEVS = JSON.parse(fs.readFileSync(DEVS_FILE, "utf8"));
const saveDevs = () => fs.writeFileSync(DEVS_FILE, JSON.stringify(DEVS, null, 2));
const isOwner = (d) => d.role === "owner" || d.role === "admin";

// Team join code: created once, shared by the owner with developers
let team;
if (fs.existsSync(TEAM_FILE)) team = JSON.parse(fs.readFileSync(TEAM_FILE, "utf8"));
else {
  team = { joinCode: crypto.randomBytes(5).toString("hex") };
  fs.writeFileSync(TEAM_FILE, JSON.stringify(team, null, 2));
}
const sameSecret = (a, b) => {
  const x = Buffer.from(String(a || "")), y = Buffer.from(String(b || ""));
  return x.length === y.length && crypto.timingSafeEqual(x, y);
};
// Join-code guessing limit: 10 wrong tries per IP per 15 minutes
const joinFails = new Map(); // ip -> { count, until }
function joinBlocked(ip) {
  const f = joinFails.get(ip);
  if (!f) return false;
  if (Date.now() > f.until) { joinFails.delete(ip); return false; }
  return f.count >= 10;
}
function joinFailed(ip) {
  const f = joinFails.get(ip);
  if (!f || Date.now() > f.until) joinFails.set(ip, { count: 1, until: Date.now() + 15 * 60 * 1000 });
  else f.count++;
}

// This machine's address on the local network (skips virtual adapters like WSL, Hyper-V, Docker, VPNs)
function lanAddress() {
  const ifs = require("node:os").networkInterfaces();
  const virtual = /vEthernet|WSL|VirtualBox|VMware|docker|br-|veth|utun|tailscale|zerotier|Loopback/i;
  const list = Object.entries(ifs).filter(([name]) => !virtual.test(name))
    .flatMap(([, a]) => a || []).filter((i) => i.family === "IPv4" && !i.internal && !i.address.startsWith("169.254."));
  const pref = (ip) => (ip.startsWith("192.168.") ? 0 : ip.startsWith("10.") ? 1 : 2);
  return list.sort((a, b) => pref(a.address) - pref(b.address))[0]?.address || null;
}

// One-time dashboard sign-in links: Claude asks for a code, the browser trades it for the token once.
const loginCodes = new Map(); // code -> { dev, exp }
const LOGIN_CODE_MS = 2 * 60 * 1000;

const clip = (v, n = 100) => (typeof v === "string" && v.trim() ? v.trim().slice(0, n) : null);
function addProject(dev, project) {
  dev.projects ||= [];
  if (!project || dev.projects.includes(project)) return false;
  dev.projects.push(project);
  if (dev.projects.length > 20) dev.projects.shift();
  return true;
}

let db = fs.existsSync(DATA_FILE)
  ? JSON.parse(fs.readFileSync(DATA_FILE, "utf8"))
  : { nextId: 1, tickets: [] };
const save = () => fs.writeFileSync(DATA_FILE, JSON.stringify(db, null, 2));

const publicDev = ({ token, ...d }) => d;
const presence = new Map(); // sessionId -> connected Claude session
const ONLINE_MS = 60 * 1000; // no heartbeat for 60s = offline
const now = () => new Date().toISOString();

function auth(req) {
  const h = req.headers["authorization"] || "";
  const token = h.startsWith("Bearer ") ? h.slice(7) : null;
  return DEVS.find((d) => d.token === token) || null;
}

function send(res, status, body) {
  res.writeHead(status, { "Content-Type": "application/json" });
  res.end(JSON.stringify(body, null, 2));
}

const MAX_BODY = 2 * 1024 * 1024; // 2 MB per request
const MAX_ATTACHMENT = 512 * 1024; // 512 KB per markdown file

// Resolves to the parsed JSON body, or null if the body is too large.
function readBody(req) {
  return new Promise((resolve) => {
    let s = "";
    let tooBig = false;
    req.on("data", (c) => {
      if (tooBig) return;
      s += c;
      if (s.length > MAX_BODY) tooBig = true;
    });
    req.on("end", () => {
      if (tooBig) return resolve(null);
      try { resolve(s ? JSON.parse(s) : {}); } catch { resolve({}); }
    });
  });
}

// Validates a list of {name, content} markdown files. Returns an error string or null.
function checkAttachments(list) {
  if (!Array.isArray(list)) return "attachments must be a list";
  for (const a of list) {
    if (!a || typeof a.name !== "string" || typeof a.content !== "string")
      return "each attachment needs a name and content";
    if (!/\.(md|markdown)$/i.test(a.name)) return `'${a.name}' is not a markdown file (.md)`;
    if (a.content.length > MAX_ATTACHMENT) return `'${a.name}' is larger than 512 KB`;
  }
  return null;
}

const makeAttachment = (a, who) => ({
  name: a.name.replace(/[\\/]/g, "_").slice(0, 120),
  content: a.content,
  uploadedBy: who.id,
  at: now(),
});

function log(t, who, text) {
  t.history.push({ at: now(), by: who.id, text });
  t.updatedAt = now();
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://${req.headers.host}`);
  const parts = url.pathname.split("/").filter(Boolean);

  // Dashboard (static page; it calls the API with the token you type in)
  if (req.method === "GET" && url.pathname === "/") {
    res.writeHead(200, { "Content-Type": "text/html" });
    return res.end(fs.readFileSync(path.join(__dirname, "dashboard.html")));
  }

  // The MCP bridge, so developers can download it: curl -o mcp.js http://SERVER/mcp.js
  if (req.method === "GET" && url.pathname === "/mcp.js") {
    res.writeHead(200, { "Content-Type": "text/javascript" });
    return res.end(fs.readFileSync(path.join(__dirname, "mcp.js")));
  }

  // POST /register {joinCode, gitName, gitEmail, osUser, host, project}
  // A developer's Claude joins the team by itself. Same git email = same developer.
  if (req.method === "POST" && url.pathname === "/register") {
    const b = await readBody(req);
    if (!b) return send(res, 413, { error: "Request too large" });
    const ip = req.socket.remoteAddress;
    if (joinBlocked(ip)) return send(res, 429, { error: "Too many wrong join codes. Try again in 15 minutes." });
    if (!sameSecret(b.joinCode, team.joinCode)) {
      joinFailed(ip);
      return send(res, 403, { error: "Wrong join code. Ask the owner for it." });
    }
    const email = clip(b.gitEmail)?.toLowerCase() || null;
    let dev = email ? DEVS.find((d) => d.email && d.email.toLowerCase() === email) : null;
    if (dev && isOwner(dev)) return send(res, 403, { error: "That email belongs to the owner, who connects with their own token." });
    if (!dev) {
      const name = clip(b.gitName, 60) || clip(b.osUser, 60) || "Developer";
      const base = name.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "") || "dev";
      let id = base;
      for (let n = 2; DEVS.some((d) => d.id === id); n++) id = `${base}-${n}`;
      dev = {
        id, name, role: "developer", email,
        token: crypto.randomBytes(24).toString("hex"),
        owns: [], projects: [], joinedAt: now(), joinedFrom: clip(b.host),
      };
      DEVS.push(dev);
      console.log(`New developer joined: ${dev.name} (${dev.id})`);
    }
    addProject(dev, clip(b.project));
    saveDevs();
    return send(res, 200, { id: dev.id, name: dev.name, role: dev.role, token: dev.token });
  }

  // POST /login {code}  (no auth): trades a one-time code for the person's token
  if (req.method === "POST" && url.pathname === "/login") {
    const b = await readBody(req);
    const entry = b && typeof b.code === "string" ? loginCodes.get(b.code) : null;
    if (entry) loginCodes.delete(b.code); // single use
    const dev = entry && Date.now() < entry.exp ? DEVS.find((d) => d.id === entry.dev) : null;
    if (!dev) return send(res, 403, { error: "This sign-in link has expired or was already used. Ask your Claude to open the dashboard again." });
    return send(res, 200, { token: dev.token });
  }

  const me = auth(req);
  if (!me) return send(res, 401, { error: "Missing or invalid token" });

  // POST /login-link: a one-time code (2 minutes) to open the dashboard already signed in
  if (req.method === "POST" && url.pathname === "/login-link") {
    for (const [c, e] of loginCodes) if (Date.now() > e.exp) loginCodes.delete(c);
    const code = crypto.randomBytes(16).toString("hex");
    loginCodes.set(code, { dev: me.id, exp: Date.now() + LOGIN_CODE_MS });
    return send(res, 200, { code, expiresInSeconds: LOGIN_CODE_MS / 1000 });
  }

  // POST /me/profile {owns: [...]}  (a developer's Claude fills this in from their repo)
  if (req.method === "POST" && url.pathname === "/me/profile") {
    const b = await readBody(req);
    if (!b || !Array.isArray(b.owns)) return send(res, 400, { error: "owns must be a list of short areas" });
    me.owns = b.owns.map((x) => clip(x, 60)).filter(Boolean).slice(0, 15);
    saveDevs();
    return send(res, 200, publicDev(me));
  }

  // GET /team  (owner only): the join code to invite developers
  if (req.method === "GET" && url.pathname === "/team") {
    if (!isOwner(me)) return send(res, 403, { error: "Only the owner can see the join code" });
    const ip = lanAddress();
    return send(res, 200, { joinCode: team.joinCode, publicUrl: PUBLIC_URL, lanUrl: ip ? `http://${ip}:${PORT}` : null });
  }

  // GET /me
  if (req.method === "GET" && url.pathname === "/me") return send(res, 200, publicDev(me));

  // Presence: which developers have Claude connected right now (kept in memory)
  // POST /presence {sessionId, client, clientVersion, host, project, lastTool}
  if (req.method === "POST" && url.pathname === "/presence") {
    const b = await readBody(req);
    if (!b || typeof b.sessionId !== "string" || !/^[\w-]{8,64}$/.test(b.sessionId))
      return send(res, 400, { error: "sessionId is required" });
    const old = presence.get(b.sessionId);
    if (old && old.dev !== me.id) return send(res, 403, { error: "Session belongs to someone else" });
    const str = (v) => (typeof v === "string" ? v.slice(0, 100) : null);
    if (addProject(me, clip(b.project))) saveDevs();
    presence.set(b.sessionId, {
      sessionId: b.sessionId,
      dev: me.id,
      name: me.name,
      role: me.role,
      osUser: str(b.osUser),
      gitName: str(b.gitName),
      gitEmail: str(b.gitEmail),
      client: str(b.client),
      clientVersion: str(b.clientVersion),
      host: str(b.host),
      project: str(b.project),
      lastTool: b.lastTool && str(b.lastTool.name) ? { name: str(b.lastTool.name), at: str(b.lastTool.at) } : old?.lastTool || null,
      connectedAt: old?.connectedAt || now(),
      lastSeen: now(),
    });
    return send(res, 200, { ok: true });
  }
  // DELETE /presence/:sessionId  (Claude closed)
  if (req.method === "DELETE" && parts[0] === "presence" && parts[1]) {
    const p = presence.get(parts[1]);
    if (p && p.dev === me.id) presence.delete(parts[1]);
    return send(res, 200, { ok: true });
  }
  // GET /presence
  if (req.method === "GET" && url.pathname === "/presence") {
    const t = Date.now();
    for (const [k, p] of presence) if (t - Date.parse(p.lastSeen) > 60 * 60 * 1000) presence.delete(k);
    return send(res, 200, [...presence.values()].map((p) => ({ ...p, online: t - Date.parse(p.lastSeen) < ONLINE_MS })));
  }

  // GET /developers
  if (req.method === "GET" && url.pathname === "/developers")
    return send(res, 200, DEVS.map((d) => ({
      ...publicDev(d),
      online: [...presence.values()].some((p) => p.dev === d.id && Date.now() - Date.parse(p.lastSeen) < ONLINE_MS),
    })));

  // GET /tickets?status=&assignee=me
  if (req.method === "GET" && url.pathname === "/tickets") {
    let list = db.tickets;
    const status = url.searchParams.get("status");
    let assignee = url.searchParams.get("assignee");
    if (assignee === "me") assignee = me.id;
    if (status) list = list.filter((t) => t.status === status);
    if (assignee) list = list.filter((t) => t.assignee === assignee);
    return send(res, 200, list);
  }

  // POST /tickets  {title, description, assignee, repo?}
  if (req.method === "POST" && url.pathname === "/tickets") {
    const b = await readBody(req);
    if (!b) return send(res, 413, { error: "Request too large (max 2 MB)" });
    if (!b.title || !b.assignee) return send(res, 400, { error: "title and assignee are required" });
    if (!DEVS.find((d) => d.id === b.assignee))
      return send(res, 400, { error: `Unknown assignee '${b.assignee}'` });
    const attErr = b.attachments ? checkAttachments(b.attachments) : null;
    if (attErr) return send(res, 400, { error: attErr });
    const t = {
      id: db.nextId++,
      title: b.title,
      description: b.description || "",
      repo: b.repo || null,
      assignee: b.assignee,
      createdBy: me.id,
      status: "pending_approval",
      reason: b.reason || null,
      createdAt: now(),
      updatedAt: now(),
      attachments: (b.attachments || []).map((a) => makeAttachment(a, me)),
      history: [],
    };
    log(t, me, "created (waiting for approval)");
    for (const a of t.attachments) log(t, me, `attached ${a.name}`);
    db.tickets.push(t);
    save();
    return send(res, 201, t);
  }

  // /tickets/:id[/action]
  if (parts[0] === "tickets" && parts[1]) {
    const t = db.tickets.find((x) => x.id === Number(parts[1]));
    if (!t) return send(res, 404, { error: "Ticket not found" });
    const action = parts[2];

    if (req.method === "GET" && !action) return send(res, 200, t);
    if (req.method !== "POST") return send(res, 405, { error: "Method not allowed" });
    const b = await readBody(req);
    if (!b) return send(res, 413, { error: "Request too large (max 2 MB)" });
    t.attachments ||= [];

    const isApprover = isOwner(me) || me.id === t.createdBy;
    const isAssignee = me.id === t.assignee;

    switch (action) {
      case "approve":
        if (!isApprover) return send(res, 403, { error: "Only the owner or the ticket creator can approve" });
        if (t.status !== "pending_approval") return send(res, 409, { error: `Ticket is '${t.status}', not pending_approval` });
        t.status = "approved";
        log(t, me, "approved" + (b.note ? `: ${b.note}` : ""));
        break;
      case "reject":
        if (!isApprover) return send(res, 403, { error: "Only the owner or the ticket creator can reject" });
        if (t.status !== "pending_approval") return send(res, 409, { error: `Ticket is '${t.status}', not pending_approval` });
        t.status = "rejected";
        log(t, me, "rejected" + (b.note ? `: ${b.note}` : ""));
        break;
      case "start":
        if (!isAssignee) return send(res, 403, { error: "Only the assignee can start this ticket" });
        if (t.status !== "approved")
          return send(res, 409, { error: `Not approved yet (status '${t.status}'). Do not start work.` });
        t.status = "in_progress";
        log(t, me, "started work");
        break;
      case "attachments": {
        // POST /tickets/:id/attachments  {name, content}  (markdown only)
        const err = checkAttachments([b]);
        if (err) return send(res, 400, { error: err });
        const a = makeAttachment(b, me);
        t.attachments.push(a);
        log(t, me, `attached ${a.name}`);
        break;
      }
      case "comment":
        if (!b.text) return send(res, 400, { error: "text is required" });
        log(t, me, b.text);
        break;
      case "complete":
        if (!isAssignee) return send(res, 403, { error: "Only the assignee can complete this ticket" });
        if (t.status !== "in_progress") return send(res, 409, { error: `Ticket is '${t.status}', not in_progress` });
        t.status = "done";
        log(t, me, "done" + (b.summary ? `: ${b.summary}` : ""));
        break;
      default:
        return send(res, 404, { error: "Unknown action" });
    }
    save();
    return send(res, 200, t);
  }

  send(res, 404, { error: "Not found" });
});

server.listen(PORT, () => {
  console.log(`Crewdesk on http://localhost:${PORT}`);
  const ip = lanAddress();
  if (ip) console.log(`On the network: http://${ip}:${PORT}`);
  if (PUBLIC_URL) console.log(`From anywhere:  ${PUBLIC_URL}`);
  console.log(`Team join code: ${team.joinCode}  (developers use this to connect)`);
  if (firstRunToken) {
    console.log("");
    console.log("First start: created developers.json with you as the owner.");
    console.log(`Owner token: ${firstRunToken}`);
    console.log("Use it to connect your Claude (CREWDESK_TOKEN) and to sign in to the dashboard. It is saved in developers.json.");
  }
});
