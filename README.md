<p align="center">
  <img src="docs/images/logo.png" width="128" height="128" alt="MageCloud app logo: a cloud carrying a tunnel">
</p>

<h1 align="center">MageCloud: a macOS app for Adobe Commerce Cloud (Magento Cloud)</h1>

<p align="center">
  <strong>A free, native macOS app that puts a window on the <code>magento-cloud</code> CLI.</strong><br>
  One-click database, Redis and OpenSearch tunnels · multiple Adobe accounts · SSH and MySQL in your terminal · MariaDB MCP server for Claude Code
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#features">Features</a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="#faq">FAQ</a>
</p>

<p align="center">
  <img src="docs/images/banner.png" alt="MageCloud, the macOS app for Adobe Commerce Cloud: multiple accounts, one-click tunnels, MCP for Claude Code, safe on production">
</p>

> MageCloud is an unofficial, community tool. It is not affiliated with, endorsed by or supported by Adobe. "Magento" and "Adobe Commerce" are trademarks of Adobe.

## Contents

- [The problem](#the-problem)
- [The solution](#the-solution)
- [Features](#features)
  - [Multiple Adobe Commerce Cloud accounts](#multiple-adobe-commerce-cloud-accounts)
  - [One-click tunnels with fixed local ports](#one-click-tunnels-with-fixed-local-ports)
  - [MariaDB MCP server for Claude Code](#mariadb-mcp-server-for-claude-code)
  - [SSH and MySQL in your own terminal](#ssh-and-mysql-in-your-own-terminal)
  - [Production safety](#production-safety)
  - [Menu bar, notifications and audit log](#menu-bar-notifications-and-audit-log)
- [Requirements](#requirements)
- [Install](#install)
- [Getting started](#getting-started)
- [Launch arguments](#launch-arguments)
- [Security and privacy](#security-and-privacy)
- [FAQ](#faq)

## The problem

The `magento-cloud` CLI does everything, but day-to-day work on Adobe Commerce Cloud gets tedious in a terminal:

- **One login at a time.** Switching between clients means signing out and in again, or typing `MAGENTO_CLOUD_CLI_SESSION_ID` before every command.
- **Ports that move.** `tunnel:open` picks a different local port each time, so database clients, `.env` files and MCP configs keep breaking.
- **Tunnels that linger.** A tunnel to a live database stays open long after the terminal tab is forgotten.
- **Credentials in config files.** Giving an AI assistant database access usually means pasting a password into a JSON file.
- **Production looks like staging.** In a terminal, nothing stops a command meant for staging from running on production.

## The solution

MageCloud is a companion to the official CLI, not a replacement: it runs the unmodified `magento-cloud` command for you and keeps track of what is open.

| Without MageCloud | With MageCloud |
| --- | --- |
| One CLI login at a time, or session variables typed by hand | Every account signed in side by side |
| `tunnel:open` picks a different port each time | Each service keeps the same local port |
| Tunnels left open after you close the terminal | Tunnels close when the Mac sleeps or the app quits |
| Database credentials pasted into an MCP config file | An MCP server started with one click; no password written to disk |
| Easy to run a command on production by mistake | Production is flagged everywhere and always asks first |

![MageCloud showing the environments and services of an Adobe Commerce Cloud project, with open tunnels on staging](docs/images/projects.png)

*A project in MageCloud: three accounts in the sidebar, production flagged with a red PROD badge, and three open tunnels on staging. The database keeps the same local port (`127.0.0.1:41000`) and has a read-only MCP server running.*

## Features

### Multiple Adobe Commerce Cloud accounts

Agencies and freelancers usually hold one Adobe account per client. MageCloud gives each account its own `magento-cloud` CLI session, so all of them stay signed in at once and their projects sit together in one sidebar.

![MageCloud Settings listing three Adobe accounts, each with its own CLI session](docs/images/accounts.png)

*Settings › Accounts: one entry per Adobe account, each with its own CLI session, sign-in state and open connections.*

- Sign in through the browser. If you use Chrome, pick the Chrome profile for each account and MageCloud remembers it.
- Sessions that already exist in `~/.magento-cloud` are found on first launch.
- Give accounts and projects your own names, and choose which projects appear in the sidebar.
- When a session expires, MageCloud asks you to sign in again and then repeats what you were doing.
- Optional "one account at a time" mode closes one client's connections before another client's are opened.

### One-click tunnels with fixed local ports

Every environment shows its services as cards: MySQL / MariaDB databases (including read replicas), Redis or Valkey, OpenSearch or Elasticsearch, RabbitMQ and anything else the environment exposes.

- **Connect** opens an SSH tunnel to `127.0.0.1`. The port is reserved the first time and stays the same afterwards, so your database client, `.env` file and MCP configuration keep working. You can change the port if you want another one.
- **Open All** and **Close All** act on a whole environment.
- Tunnels you opened from a terminal with `magento-cloud tunnel:open` are listed too, and can be closed from the app.
- Filter by service type, search projects, and see at a glance what is connected.
- The details page of a connection has copy buttons for the address, the IDs and ready-made commands such as the `mysql` client line.

### MariaDB MCP server for Claude Code

MageCloud can run the open-source [MariaDB MCP server](https://github.com/MariaDB/mcp) on top of an open database tunnel, so Claude Code (or any MCP client) can inspect and query a Magento database.

![Connection details in MageCloud with a running read-only MariaDB MCP server and the command to add it to Claude Code](docs/images/mcp-detail.png)

*Details of a database connection: the MCP server is read-only unless you switch it, the `claude mcp add` command is ready to copy, and the MySQL button opens a shell in your terminal.*

- **Install from Settings.** The server is downloaded at a fixed commit with locked package versions. It needs [uv](https://docs.astral.sh/uv/) and about 2 GB of disk space. You can also point MageCloud at a copy you already have.
- **Read-only by default.** Read and write access is a deliberate switch per database, and asks for confirmation.
- **One command for Claude Code.** Copy the `claude mcp add` line or the JSON config entry; the server name and port stay the same between runs.
- **No password on disk.** Database credentials are handed to the server process when it starts and are not written to a file.
- **Stops by itself.** A server is stopped after 30 minutes without a request (configurable), when its tunnel closes, and when the app quits.

### SSH and MySQL in your own terminal

- **SSH** opens a shell on an environment. On Pro clusters you choose a node, or open all nodes at once.
- **MySQL** opens a `mysql` session through the open tunnel.
- Supported terminal apps: Terminal, iTerm, Ghostty, kitty, Alacritty, WezTerm and cmux. Only the ones you have installed are offered, and the choice can be remembered separately for SSH and MySQL.
- iTerm and cmux place all nodes of a cluster side by side in one window.

### Production safety

![MageCloud safety settings: close connections when the Mac sleeps and when the app quits or crashes](docs/images/safety.png)

*Settings › General: connections close when the Mac sleeps and when the app quits or crashes, so nothing stays open behind you.*

- Production environments carry a red **PROD** badge in the sidebar, on every page and in the menu bar.
- Connecting to production, opening a shell on it, starting an MCP server on it and allowing writes each ask for confirmation.
- Connections close when the Mac goes to sleep and when the app quits. A watchdog also closes them if the app crashes or is force-quit. Both behaviours can be changed in Settings.
- Tunnels listen on `127.0.0.1` only. The app refuses CLI options that would expose a forwarded port to the network.

### Menu bar, notifications and audit log

- A menu bar item shows how many connections are open and lets you connect, retry or close them without opening the window.
- Notifications tell you when a connection drops, a session expires or an MCP server stops.
- The audit log records every tunnel and MCP server that was opened or closed, and under which account. Passwords in URLs are removed before anything is logged.

## Requirements

- macOS 14 (Sonoma) or later
- The [`magento-cloud` CLI](https://experienceleague.adobe.com/en/docs/commerce-on-cloud/user-guide/dev-tools/cloud-cli/cloud-cli-overview), installed and working in a terminal
- An Adobe Commerce Cloud account with access to at least one project
- Optional, for MCP: [uv](https://docs.astral.sh/uv/) and about 2 GB of free disk space

## Install

### Download

1. Download [**MageCloud.zip**](https://github.com/nhatcvk/magecloud/releases/latest/download/MageCloud.zip) (Apple silicon and Intel). Older versions are on the [Releases page](https://github.com/nhatcvk/magecloud/releases).
2. Unzip it and drag **MageCloud** into your Applications folder.
3. Open it. The app is not notarized by Apple, so the first launch is blocked: go to **System Settings › Privacy & Security** and choose **Open Anyway**. Or remove the quarantine flag in a terminal:

   ```sh
   xattr -dr com.apple.quarantine /Applications/MageCloud.app
   ```

### Build from source

You need the Xcode Command Line Tools (`xcode-select --install`). The app has no third-party dependencies.

```sh
git clone https://github.com/nhatcvk/magecloud.git
cd magecloud
./scripts/build-app.sh
open build/MageCloud.app
```

An app you build yourself is not blocked by Gatekeeper.

## Getting started

1. Open MageCloud. Accounts that are already signed in with the CLI appear in the sidebar.
2. To add another one, choose **Add Account**, give the session a short name and sign in through the browser.
3. Choose **Add Project** from the account's menu and pick the projects you work on.
4. Select a project, then choose **Connect** on a service. The card shows the local address, for example `127.0.0.1:41000`.
5. For Claude Code: install the MCP server once in **Settings › MCP Server**, choose **Start MCP** on a connected database, then copy the `claude mcp add` command from the connection's details page and run it in your project folder.

## Launch arguments

MageCloud can be started on a given screen, which is handy for scripts and shortcuts:

```sh
open -a MageCloud --args --project <project-id> --connect staging --mcp
```

| Argument | What it does |
| --- | --- |
| `--project <id>` | Opens that project |
| `--env <environment>` | Opens that environment of the project |
| `--connect <environment>` | Also connects its database |
| `--mcp` | With `--connect`: also starts the MCP server |
| `--detail <environment>` | Shows the details of its database connection |
| `--settings <general\|mcp\|accounts>` | Opens Settings on that tab |
| `--sign-in <account>` | Opens the sign-in sheet for that account |

Production still asks for confirmation.

## Security and privacy

- MageCloud only runs a fixed list of `magento-cloud` commands: sign-in and sign-out, listing projects, environments, apps and relationships, opening and listing tunnels, and reading an SSH address.
- It does not store database passwords. Sign-in tokens stay where the CLI keeps them, in `~/.magento-cloud`.
- It tightens the permissions of the CLI's `tunnel-info.json`, which the CLI leaves readable by other users although it holds database passwords.
- There is no telemetry. The app talks to Adobe only through the CLI, and to GitHub and the Python package index only when you choose to install the MCP server.
- A running MCP server has no password of its own: any program on your Mac can reach its database while it runs. That is why servers are read-only by default and stop when idle.

## FAQ

### Does MageCloud replace the magento-cloud CLI?

No. It needs the CLI and runs it for you. Everything it does can also be done by hand in a terminal.

### Does it work with Adobe Commerce Cloud Pro and Starter?

Yes. On Pro, staging and production clusters show their nodes, and SSH lets you pick one or open all of them.

### Can I use the tunnels with TablePlus, Sequel Ace, DBeaver or PhpStorm?

Yes. A tunnel is a normal local port. Because MageCloud keeps the port the same, you can save the connection in your database client once.

### Can I use the MCP server with clients other than Claude Code?

Yes. It is a standard MCP server over HTTP at `http://127.0.0.1:<port>/mcp`. The details page shows the URL and a JSON config entry.

### Is it safe to connect to production?

MageCloud makes it harder to do so by accident: production is flagged and every action on it asks first. What you run once you are connected is still your responsibility.

### Does it run on Windows or Linux?

No. MageCloud is a native SwiftUI app for macOS.

## Contributing

Bug reports and pull requests are welcome. The app is a Swift package: `swift build` compiles it and `./scripts/build-app.sh` produces the app bundle.

To publish a new version, push a tag such as `v0.2.0`: the release workflow builds a universal app and attaches `MageCloud.zip` to a new GitHub release. `./scripts/release.sh 0.2.0` makes the same package locally.

The screenshots in this README use made-up accounts and projects.

## License

[MIT](LICENSE)
