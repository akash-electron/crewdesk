# Crewdesk

**A self-hosted ticket desk for teams that use Claude Code.**
Describe a problem in plain words. Your Claude turns it into a ticket and routes it to the developer who owns that area. You approve it, and that developer's Claude picks it up and fixes it.

![Crewdesk dashboard](docs/screenshot.png)

- **No setup per developer.** Each developer runs two commands once. Their Claude joins the team, reads their repo to work out what they own, and shows up on the dashboard.
- **Nothing starts without approval.** The server blocks work on any ticket the owner hasn't approved, so no agent can run ahead.
- **See who is working.** The dashboard shows whose Claude is online, on which computer and project, and the last thing it did.
- **Markdown everywhere.** Write tickets in Markdown, or drop `.md` specs onto a ticket. Developers' Claudes read them before fixing.
- **Zero dependencies.** Plain Node.js 20+. Three files: `server.js`, `mcp.js`, `dashboard.html`.
- **Runs anywhere.** A laptop, an office PC that's always on (a Windows installer is included), or a server. Reachable from anywhere through a public https link ([Tailscale Funnel](https://tailscale.com/kb/1223/funnel)): only the server needs Tailscale.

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

**More than one owner:** invite the person like any developer. When they appear under **People**, click **Make owner** next to their name. Owners have equal rights, and there is always at least one owner. A promoted person's Claude gets the owner instructions in its next session.

## Quick start

### Windows server (recommended for teams): one line

On the PC that will stay on, open **PowerShell** and run:

```powershell
irm https://raw.githubusercontent.com/akash-electron/crewdesk/main/windows/get.ps1 | iex
```

It asks for administrator permission, downloads Crewdesk into `C:\crewdesk`, and runs setup. Run the same line again to update: your tickets and team are kept.

Or by hand:

1. Download this repo (**Code → Download ZIP**) onto the PC that will stay on, and unzip it, e.g. to `C:\crewdesk`.
2. Double-click **`setup.cmd`** and click **Yes** when Windows asks for permission.

Setup does the rest:
- installs **Node.js** if it's missing,
- offers to install **[Tailscale](https://tailscale.com)** on the server only, shows a sign-in link, and offers a **public https link** (Funnel), so teammates connect from any network without installing anything,
- asks for your name (you become the owner),
- starts Crewdesk at boot, restarts it if it stops, backs it up daily, and opens the firewall,
- prints the **dashboard address** and your **owner token**.

On first setup it may stop at the Tailscale sign-in. Sign in, and it carries on.

### macOS / Linux

```bash
git clone https://github.com/akash-electron/crewdesk.git && cd crewdesk
OWNER_NAME="Your Name" node server.js
```

It prints the dashboard address, the team join code and your owner token. `PORT` changes the port (default 4000).

### Connect Claude: one line per computer

Open the dashboard, sign in with the owner token, then:

- **Connect my Claude** gives you a one-line command for your own computer. It connects as you, works once and expires in 2 minutes.
- **Invite developers** gives your team a one-line command containing the join code.

```bash
# macOS / Linux
curl -fsSL http://SERVER:4000/join/<code> | sh
```
```powershell
# Windows (PowerShell)
irm http://SERVER:4000/join/<code>.ps1 | iex
```

The line downloads the Crewdesk bridge and connects Claude Code. When a developer opens Claude Code, their Claude joins the team with their git name and email, saves its own token in `~/.crewdesk/credentials.json`, and reads their repo to fill in the areas they own.

Each computer needs **Node.js 20+** and **Claude Code**. With the public link nothing else is needed. Without it (`-PrivateOnly`), each computer also needs **Tailscale**, signed in to the same team.

After that, just say **"open the dashboard"** to your Claude. It opens already signed in.

### Use it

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

## The Windows server in detail

`setup.cmd` runs `windows\install.ps1` as administrator. Run it again any time, e.g. after updating the files. It replaces the old setup and keeps your data.

- **Always on:** a scheduled task starts Crewdesk at boot, before anyone logs in, and restarts it 5 seconds after any stop. Sleep and hibernate are off and closing a laptop lid does nothing, on the charger and on battery (keep it plugged in: on battery it runs until the battery is nearly empty).
- **Remote access:** with the public link, `https://<pc>.<tailnet>.ts.net` goes in every invite and works from any network. The first time, Tailscale may show a link to allow Funnel for this machine. With `-PrivateOnly`, the Tailscale address is used instead, and only Tailscale devices can connect. In the Tailscale app, enable **Run unattended**. In the admin console, enable **Disable key expiry** for the server PC.
- **Firewall:** the port is opened for Private and Domain networks and for Tailscale devices only.
- **Backups:** `backups\YYYY-MM-DD` every day at 03:00, keeping 30 days. Logs go to `logs\server.log`.
- **Something wrong?** Double-click `windows\doctor.cmd`: one screen showing Node, the startup task, whether the server answers, the last log lines, and Funnel.
- **Remove:** `windows\uninstall.ps1`. It keeps your data.

Options: `-Port 4000`, `-OwnerName "Your Name"`, `-PublicUrl http://name:4000`, `-Public`, `-PrivateOnly`, `-NoTailscale`.

## Security

- **On the public internet, only behind HTTPS.** The public link (Tailscale Funnel) is HTTPS. Anyone can open the page, but nothing works without a token or the join code. Wrong join codes are limited to 10 per address every 15 minutes. Never expose port 4000 directly: it's plain HTTP.
- **The join code lets anyone who has it join and read tickets.** Share it only with your team. After 10 wrong codes, that address is blocked for 15 minutes.
- **A developer is matched by git email.** Anyone who has the join code and a teammate's email can sign in as that teammate. It's meant for trusted teams.
- **Keep the three data files private and backed up:** `developers.json` (tokens), `team.json` (join code) and `data.json` (tickets). They are git-ignored.
- **Approving from chat relies on Claude following instructions.** `approve_ticket` is meant to be called only when the owner says so. For a hard guarantee, approve only from the dashboard.

## Configuration

| Variable | Where | Meaning |
|---|---|---|
| `PORT` | server | Port to listen on (default `4000`) |
| `OWNER_NAME` | server | Owner's display name on first start |
| `PUBLIC_URL` | server | Address used in invites and connect commands (set by the Windows installer when Tailscale is found) |
| `CREWDESK_SERVER` | mcp.js | Server address |
| `CREWDESK_TOKEN` | mcp.js | Use this token (the owner) |
| `CREWDESK_JOIN_CODE` | mcp.js | Join the team on first connect (developers) |
| `CREWDESK_HOME` | mcp.js | Where the token is saved (default `~/.crewdesk`) |

## License

[MIT](LICENSE)
