#!/usr/bin/env node
// Crewdesk MCP bridge: lets Claude Code talk to the Crewdesk server. Zero dependencies (stdio JSON-RPC).
// Env: CREWDESK_SERVER     server address (default http://localhost:4000)
//      CREWDESK_JOIN_CODE  developers: the team join code. On first connect this Claude joins the team by itself
//                          and the token is saved in ~/.crewdesk/credentials.json
//      CREWDESK_TOKEN      owner (or anyone with a token already): use this token directly
// (The older TICKET_* names still work.)

const os = require("node:os");
const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");
const { execFileSync, spawn } = require("node:child_process");

const env = (name) => process.env[`CREWDESK_${name}`] || process.env[`TICKET_${name}`] || null;
const SERVER = (env("SERVER") || "http://localhost:4000").replace(/\/+$/, "");
const JOIN_CODE = env("JOIN_CODE");
const STORE = env("HOME") || path.join(os.homedir(), ".crewdesk");
const CREDS = path.join(STORE, "credentials.json");
const HOST = os.hostname().replace(/\.local$/, "");
const PROJECT = path.basename(process.cwd());
let TOKEN = env("TOKEN");

// Presence: tells the server this Claude is connected, so the dashboard can show who is online.
const SESSION = crypto.randomUUID();
let clientInfo = { name: "unknown", version: "" };
let lastTool = null;
let beatTimer = null;

// Who is sitting at this machine (detected automatically, shown on the dashboard)
function git(key) {
  try { return execFileSync("git", ["config", "--get", key], { encoding: "utf8", timeout: 2000 }).trim() || null; }
  catch { return null; }
}
const machine = { osUser: os.userInfo().username, gitName: git("user.name"), gitEmail: git("user.email") };

function heartbeat() {
  return fetch(SERVER + "/presence", {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${TOKEN}` },
    body: JSON.stringify({
      sessionId: SESSION,
      client: clientInfo.name,
      clientVersion: clientInfo.version,
      host: HOST,
      project: PROJECT,
      lastTool,
      ...machine,
    }),
    signal: AbortSignal.timeout(5000),
  }).catch(() => {});
}

let leaving = false;
async function leave() {
  if (leaving) return;
  leaving = true;
  clearInterval(beatTimer);
  if (TOKEN) await fetch(SERVER + "/presence/" + SESSION, {
    method: "DELETE",
    headers: { Authorization: `Bearer ${TOKEN}` },
    signal: AbortSignal.timeout(2000),
  }).catch(() => {});
  process.exit(0);
}
process.stdin.on("end", leave);
process.on("SIGTERM", leave);
process.on("SIGINT", leave);

async function api(method, path, body) {
  const r = await fetch(SERVER + path, {
    method,
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${TOKEN}` },
    body: body ? JSON.stringify(body) : undefined,
    signal: AbortSignal.timeout(15000),
  });
  const data = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(data.error || `HTTP ${r.status}`);
  return data;
}

/* ---------- Sign in / join the team automatically ---------- */
function readCreds() {
  try { return JSON.parse(fs.readFileSync(CREDS, "utf8")); } catch { return {}; }
}
function saveToken(token) {
  fs.mkdirSync(STORE, { recursive: true, mode: 0o700 });
  const c = readCreds();
  c[SERVER] = token;
  fs.writeFileSync(CREDS, JSON.stringify(c, null, 2), { mode: 0o600 });
}
async function register() {
  if (!JOIN_CODE) throw new Error("no CREWDESK_TOKEN or CREWDESK_JOIN_CODE is set. Ask the owner for the team join code");
  const r = await fetch(SERVER + "/register", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ joinCode: JOIN_CODE, ...machine, host: HOST, project: PROJECT }),
    signal: AbortSignal.timeout(8000),
  });
  const d = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(d.error || `could not join the team (HTTP ${r.status})`);
  TOKEN = d.token;
  saveToken(TOKEN);
}
// Env token, else the saved token, else join with the code. Returns this person's profile.
async function signIn() {
  if (!TOKEN) TOKEN = readCreds()[SERVER] || null;
  if (TOKEN) {
    try { return await api("GET", "/me"); }
    catch (e) {
      // A saved token the server no longer knows: join again. A token from env is the user's choice: report it.
      if (env("TOKEN") || !/token/i.test(e.message)) throw e;
      TOKEN = null;
    }
  }
  await register();
  return api("GET", "/me");
}
function openBrowser(url) {
  const [cmd, args] =
    process.platform === "darwin" ? ["open", [url]]
    : process.platform === "win32" ? ["cmd", ["/c", "start", "", url]]
    : ["xdg-open", [url]];
  try { spawn(cmd, args, { detached: true, stdio: "ignore" }).unref(); return true; } catch { return false; }
}
const isOwner = (me) => me.role === "owner" || me.role === "admin";

const idArg = { id: { type: "number", description: "Ticket id" } };

const TOOLS = [
  {
    name: "whoami",
    description: "Show who this Claude is connected as (name, role, areas, projects) and the dashboard address.",
    inputSchema: { type: "object", properties: {} },
    run: async () => ({
      ...(await api("GET", "/me")),
      dashboard: SERVER,
      dashboardSignIn: env("TOKEN") ? "use open_dashboard, or your CREWDESK_TOKEN" : `the token saved in ${CREDS}`,
    }),
  },
  {
    name: "open_dashboard",
    description:
      "Open the ticket dashboard in the user's browser, already signed in as them. " +
      "Use when the user asks to open, show or see the dashboard. The link works once and expires in 2 minutes.",
    inputSchema: { type: "object", properties: {} },
    run: async () => {
      const { code } = await api("POST", "/login-link");
      const url = `${SERVER}/#login=${code}`;
      const opened = openBrowser(url);
      return { opened, url, note: "One-time link, expires in 2 minutes. After that the browser stays signed in." };
    },
  },
  {
    name: "update_my_profile",
    description:
      "Set the areas this developer works on (e.g. 'checkout UI', 'payments API', 'android app'). " +
      "The owner's Claude uses these to route tickets. Base them on the repository you are working in.",
    inputSchema: {
      type: "object",
      properties: { owns: { type: "array", items: { type: "string" }, description: "3-8 short areas" } },
      required: ["owns"],
    },
    run: (a) => api("POST", "/me/profile", { owns: a.owns }),
  },
  {
    name: "list_developers",
    description:
      "List the team: each person's role, the areas they own, the projects they work in, and whether their Claude is online. Use this to decide who a new ticket belongs to.",
    inputSchema: { type: "object", properties: {} },
    run: () => api("GET", "/developers"),
  },
  {
    name: "create_ticket",
    description:
      "Create a ticket and assign it to the developer who owns that area (check list_developers first). " +
      "New tickets start as 'pending_approval' and cannot be worked on until approved.",
    inputSchema: {
      type: "object",
      properties: {
        title: { type: "string" },
        description: { type: "string", description: "What is wrong / what is wanted, with details" },
        assignee: { type: "string", description: "Developer id from list_developers" },
        repo: { type: "string", description: "Repo or module, if known" },
        reason: { type: "string", description: "Why this developer was chosen" },
      },
      required: ["title", "assignee"],
    },
    run: (a) => api("POST", "/tickets", a),
  },
  {
    name: "list_tickets",
    description: "List tickets. Filter by status (pending_approval, approved, rejected, in_progress, done) and/or assignee ('me' for mine).",
    inputSchema: {
      type: "object",
      properties: { status: { type: "string" }, assignee: { type: "string" } },
    },
    run: (a) => {
      const q = new URLSearchParams(Object.entries(a || {}).filter(([, v]) => v)).toString();
      return api("GET", "/tickets" + (q ? "?" + q : ""));
    },
  },
  {
    name: "get_my_approved_work",
    description:
      "Tickets assigned to me that are APPROVED and ready to fix. Only work on tickets returned here.",
    inputSchema: { type: "object", properties: {} },
    run: () => api("GET", "/tickets?assignee=me&status=approved"),
  },
  {
    name: "get_ticket",
    description: "Get one ticket with its full history and attached markdown files. Read the attachments before fixing: they often hold the spec.",
    inputSchema: { type: "object", properties: idArg, required: ["id"] },
    run: (a) => api("GET", `/tickets/${a.id}`),
  },
  {
    name: "approve_ticket",
    description: "Approve a pending ticket (owner or ticket creator only). Only call when the human explicitly approves.",
    inputSchema: { type: "object", properties: { ...idArg, note: { type: "string" } }, required: ["id"] },
    run: (a) => api("POST", `/tickets/${a.id}/approve`, { note: a.note }),
  },
  {
    name: "reject_ticket",
    description: "Reject a pending ticket (owner or ticket creator only).",
    inputSchema: { type: "object", properties: { ...idArg, note: { type: "string" } }, required: ["id"] },
    run: (a) => api("POST", `/tickets/${a.id}/reject`, { note: a.note }),
  },
  {
    name: "start_ticket",
    description: "Mark an approved ticket as in_progress before fixing it. Fails if the ticket is not approved: then do not fix it.",
    inputSchema: { type: "object", properties: idArg, required: ["id"] },
    run: (a) => api("POST", `/tickets/${a.id}/start`),
  },
  {
    name: "comment_ticket",
    description: "Add a progress note or question to a ticket.",
    inputSchema: { type: "object", properties: { ...idArg, text: { type: "string" } }, required: ["id", "text"] },
    run: (a) => api("POST", `/tickets/${a.id}/comment`, { text: a.text }),
  },
  {
    name: "attach_markdown",
    description: "Attach a markdown file to a ticket (e.g. a fix report or notes). Name must end in .md, max 512 KB.",
    inputSchema: {
      type: "object",
      properties: { ...idArg, name: { type: "string" }, content: { type: "string" } },
      required: ["id", "name", "content"],
    },
    run: (a) => api("POST", `/tickets/${a.id}/attachments`, { name: a.name, content: a.content }),
  },
  {
    name: "complete_ticket",
    description: "Mark an in_progress ticket as done, with a summary of the fix (files changed, branch/PR).",
    inputSchema: { type: "object", properties: { ...idArg, summary: { type: "string" } }, required: ["id", "summary"] },
    run: (a) => api("POST", `/tickets/${a.id}/complete`, { summary: a.summary }),
  },
];

function reply(id, result) {
  process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id, result }) + "\n");
}
function replyError(id, code, message) {
  process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id, error: { code, message } }) + "\n");
}

async function handle(msg) {
  const { id, method, params } = msg;
  if (id === undefined) return; // notification
  if (method === "initialize") {
    if (params?.clientInfo?.name) clientInfo = { name: String(params.clientInfo.name), version: String(params.clientInfo.version || "") };
    // Sign in (joining the team on first connect), then tell Claude who it is working for
    let me = null, err = null;
    try { me = await signIn(); } catch (e) { err = e.message; }
    if (me) {
      heartbeat();
      clearInterval(beatTimer);
      beatTimer = setInterval(heartbeat, 20000);
    }
    let instructions;
    if (!me) instructions = `Not connected to Crewdesk, the team ticket system: ${String(err).replace(/\.+$/, "")}. Tell the user.`;
    else if (isOwner(me))
      instructions =
        `You are connected to Crewdesk, the team ticket system as ${me.name}, the OWNER. ` +
        `When the user describes a bug, a problem or something they want built, turn it into a ticket: ` +
        `call list_developers, pick the developer whose areas and projects match best (prefer one whose Claude is online when it is close), ` +
        `and call create_ticket with a clear title, a detailed description (what is wrong, where, how to reproduce, what done looks like) ` +
        `and the reason you chose them. Tickets wait for approval: only call approve_ticket when the user explicitly approves.`;
    else
      instructions =
        `You are connected to Crewdesk, the team ticket system as ${me.name} (developer, id: ${me.id}). ` +
        `Areas: ${(me.owns || []).join(", ") || "none yet"}. ` +
        `Only fix tickets returned by get_my_approved_work; never start a ticket that is not approved.` +
        ((me.owns || []).length ? "" :
          ` This profile has no areas yet: look at this repository (README, package.json or similar, top-level folders) ` +
          `and call update_my_profile with 3-8 short areas, then tell the user what you set.`);
    return reply(id, {
      protocolVersion: params?.protocolVersion || "2025-06-18",
      capabilities: { tools: {} },
      serverInfo: { name: "crewdesk", version: "1.0.0" },
      instructions,
    });
  }
  if (method === "ping") return reply(id, {});
  if (method === "tools/list")
    return reply(id, { tools: TOOLS.map(({ run, ...t }) => t) });
  if (method === "tools/call") {
    const tool = TOOLS.find((t) => t.name === params.name);
    if (!tool) return replyError(id, -32602, `Unknown tool ${params.name}`);
    lastTool = { name: tool.name, at: new Date().toISOString() };
    heartbeat();
    try {
      const out = await tool.run(params.arguments || {});
      return reply(id, { content: [{ type: "text", text: JSON.stringify(out, null, 2) }] });
    } catch (e) {
      return reply(id, { content: [{ type: "text", text: "Error: " + e.message }], isError: true });
    }
  }
  replyError(id, -32601, `Method not found: ${method}`);
}

let buf = "";
process.stdin.on("data", (chunk) => {
  buf += chunk;
  let i;
  while ((i = buf.indexOf("\n")) >= 0) {
    const line = buf.slice(0, i).trim();
    buf = buf.slice(i + 1);
    if (!line) continue;
    try { handle(JSON.parse(line)); } catch { /* ignore bad line */ }
  }
});
