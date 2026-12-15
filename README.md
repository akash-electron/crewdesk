# Crewdesk

**A self-hosted ticket desk for teams that use Claude Code.**
Describe a problem in plain words. Your Claude turns it into a ticket and routes it to the developer who owns that area. You approve it, and that developer's Claude picks it up and fixes it.

![Crewdesk dashboard](docs/screenshot.png)

- **No setup per developer.** Each developer runs two commands once. Their Claude joins the team, reads their repo to work out what they own, and shows up on the dashboard.
- **Nothing starts without approval.** The server blocks work on any ticket the owner hasn't approved, so no agent can run ahead.
- **See who is working.** The dashboard shows whose Claude is online, on which computer and project, and the last thing it did.
- **Markdown everywhere.** Write tickets in Markdown, or drop `.md` specs onto a ticket. Developers' Claudes read them before fixing.
- **Zero dependencies.** Plain Node.js 20+. Three files: `server.js`, `mcp.js`, `dashboard.html`.
- **Runs anywhere.** A laptop, an office PC that's always on (a Windows installer is included), or a server. Works from home and the office over [Tailscale](https://tailscale.com).

## How it works

```
Owner: "Refunds are charging customers twice"
   │
   ▼
Owner's Claude ── list_developers ──► picks Rahul (owns: payments API, refunds)
   │
   └─ create_ticket ──► #12  Needs approval
                             │  owner clicks Approve (or tells Claude "approve 12")
                             ▼
Rahul's Claude ── get_my_approved_work ──► start ──► fixes in his repo ──► complete (Done)
```

There are two roles:

| Role | Who | What their Claude does |
|---|---|---|
| **Owner** | Whoever runs the team | Turns what you describe into tickets for the right person. Approves or rejects. |
| **Developer** | Everyone else | Joins by itself, keeps its profile up to date, and fixes approved tickets assigned to it. |

Ticket status: `Needs approval → Approved → In progress → Done` (or `Rejected`).

## Quick start

### 1. Start the server (owner)

```bash
git clone https://github.com/akash-electron/crewdesk.git
cd crewdesk
node server.js
```

On first start it creates `developers.json`, with you as the owner, and `team.json`, with a team join code. It prints both:

```
Crewdesk on http://localhost:4000
Team join code: 3f9a1c07e2
Owner token: 9c1e…   (saved in developers.json)
```

Set `OWNER_NAME="Your Name"` before the first start to choose the owner's display name. `PORT` changes the port (default 4000).

### 2. Connect your Claude (owner)

```bash
claude mcp add crewdesk --scope user \
  -e CREWDESK_SERVER=http://localhost:4000 \
  -e CREWDESK_TOKEN=<owner token> \
  -- node /path/to/crewdesk/mcp.js
```

Start a new Claude Code session and say **"open the dashboard"**. Claude opens it in your browser, already signed in.

### 3. Invite developers

On the dashboard, click **Invite developers**. It shows the join code and two copy-ready commands, for macOS/Linux and for Windows:

```bash
mkdir -p ~/.crewdesk && curl -fsSL http://SERVER:4000/mcp.js -o ~/.crewdesk/mcp.js
claude mcp add crewdesk --scope user \
  -e CREWDESK_SERVER=http://SERVER:4000 \
  -e CREWDESK_JOIN_CODE=<join code> \
  -- node ~/.crewdesk/mcp.js
```

When a developer opens Claude Code, their Claude:
1. joins the team with the code, using the developer's git name and email,
2. saves its own private token in `~/.crewdesk/credentials.json`,
3. reads their repo and fills in the areas they own.

### 4. Use it

**Owner:** tell your Claude what's wrong or what you want:
> The login button does nothing on Safari.

Then approve the ticket on the dashboard.

**Developer:** let Claude check for approved work, in the repo:
```
/loop 5m Check get_my_approved_work. For each ticket: start_ticket, read it with get_ticket,
fix it in this repo, comment_ticket with progress, then complete_ticket with a summary
(files changed, branch or PR). Never work on a ticket that is not approved.
```

## The dashboard

- Filter by status, switch between everyone and "assigned to me", and search.
- **New ticket:** Markdown with a live preview. Drop `.md` files in. The first one becomes the description if it's empty, and the rest are attached.
- Drop a `.md` file onto any open ticket to attach it.
- Approve, reject, start, complete and comment, all in place.
- **People:** who is online, their Claude version, computer, project, who is at the keyboard, and their last action.
- Keys: `N` new ticket, `/` search, `J`/`K` move, `Esc` close, `⌘/Ctrl+Enter` comment.

To sign in, ask your Claude to **open the dashboard**. It uses a one-time link that expires in 2 minutes. You can also paste your token.

## Tools Claude gets

| Tool | What it does |
|---|---|
| `whoami` | Who this Claude is connected as |
| `open_dashboard` | Opens the dashboard, already signed in |
| `update_my_profile` | Sets the areas this developer owns |
| `list_developers` | The team: areas, projects, who is online |
| `create_ticket` | Creates a ticket for a developer (waits for approval) |
| `list_tickets`, `get_ticket` | Read tickets, including attached `.md` files |
| `approve_ticket`, `reject_ticket` | Owner or ticket creator only |
| `get_my_approved_work` | Tickets ready for this developer |
| `start_ticket`, `comment_ticket`, `attach_markdown`, `complete_ticket` | Do the work and report back |

## Run it 24x7 on Windows, reachable from home and office

1. Install **Node.js LTS** and **[Tailscale](https://tailscale.com/download)** on the always-on PC and sign in to Tailscale.
   In the Tailscale app, enable **Run unattended**. In the admin console, enable **Disable key expiry** for that PC.
2. Copy the folder to the PC (e.g. `C:\crewdesk`) and run this in an **Administrator PowerShell**:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\windows\install.ps1
   ```
   This:
   - finds the PC's Tailscale address,
   - starts Crewdesk at boot, before anyone logs in, and restarts it if it stops,
   - backs up the data daily (30 days kept),
   - opens the firewall for the office network and Tailscale only,
   - turns off sleep.
3. Developers install Tailscale and join your tailnet. The invite commands then use the Tailscale address, which works from home and from the office.

To update, copy the new files over and run `install.ps1` again. To remove, run `windows\uninstall.ps1`. Both keep your data.

## Security

- **Keep it off the public internet.** It's built for a private network: your LAN or Tailscale. Traffic is plain HTTP, so on any other network put it behind HTTPS.
- **The join code lets anyone who has it join and read tickets.** Share it only with your team. After 10 wrong codes, that address is blocked for 15 minutes.
- **A developer is matched by git email.** Anyone who has the join code and a teammate's email can sign in as that teammate. It's meant for trusted teams.
- **Keep the three data files private and backed up:** `developers.json` (tokens), `team.json` (join code) and `data.json` (tickets). They are git-ignored.
- **Approving from chat relies on Claude following instructions.** `approve_ticket` is meant to be called only when the owner says so. For a hard guarantee, approve only from the dashboard.

## Configuration

| Variable | Where | Meaning |
|---|---|---|
| `PORT` | server | Port to listen on (default `4000`) |
| `OWNER_NAME` | server | Owner's display name on first start |
| `PUBLIC_URL` | server | Address shown in invites (set by the Windows installer when Tailscale is found) |
| `CREWDESK_SERVER` | mcp.js | Server address |
| `CREWDESK_TOKEN` | mcp.js | Use this token (the owner) |
| `CREWDESK_JOIN_CODE` | mcp.js | Join the team on first connect (developers) |
| `CREWDESK_HOME` | mcp.js | Where the token is saved (default `~/.crewdesk`) |

## License

[MIT](LICENSE)
