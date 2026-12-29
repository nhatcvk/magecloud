<p align="center">
  <img src="docs/images/logo.png" width="128" height="128" alt="MageCloud app logo: a cloud carrying a tunnel">
</p>

<h1 align="center">MageCloud: a macOS app for Adobe Commerce Cloud (Magento Cloud)</h1>

<p align="center">
  A free, native macOS app for the <code>magento-cloud</code> CLI:<br>
  multiple accounts, one-click tunnels, SSH and MySQL, and an MCP server for Claude Code.
</p>

<p align="center">
  <a href="https://github.com/nhatcvk/magecloud/releases/latest/download/MageCloud.zip">
    <img src="https://img.shields.io/badge/Download_for_macOS-MageCloud.zip-E0451F?style=for-the-badge&logo=apple&logoColor=white" alt="Download MageCloud for macOS">
  </a>
</p>

<p align="center">macOS 14 or later · Apple silicon and Intel · <a href="#install">How to install</a></p>

<p align="center">
  <img src="docs/images/banner.png" alt="MageCloud, the macOS app for Adobe Commerce Cloud: multiple accounts, one-click tunnels, MCP for Claude Code, safe on production">
</p>

## Features

### Multiple accounts

Keep every Adobe account signed in at the same time, each with its own CLI session. All their projects sit in one sidebar.

![MageCloud Settings listing three Adobe accounts, each with its own CLI session](docs/images/accounts.png)

*Settings › Accounts: one entry per Adobe account.*

### One-click tunnels

Connect to a database, Redis, OpenSearch or RabbitMQ with one click. Each service keeps the same local port, so your database client and config files keep working.

![MageCloud showing the environments and services of an Adobe Commerce Cloud project, with open tunnels on staging](docs/images/projects.png)

*A project with three open tunnels on staging. Production carries a red PROD badge.*

### MCP server for Claude Code

Start a [MariaDB MCP server](https://github.com/MariaDB/mcp) on any connected database and let Claude Code query it. It is read-only by default, stores no password on disk and stops when idle. **View Log** shows what it is doing, live, inside the app.

![Connection details in MageCloud with a running read-only MariaDB MCP server and the command to add it to Claude Code](docs/images/mcp-detail.png)

*Connection details: copy the `claude mcp add` command and run it in your project.*

### And more

- **SSH and MySQL** open in your terminal: Terminal, iTerm, Ghostty, kitty, Alacritty, WezTerm or cmux.
- **Production safety**: production is flagged everywhere and every action on it asks first.
- **Nothing left open**: connections close when the Mac sleeps or the app quits.
- **Menu bar** item to connect and disconnect without opening the window.
- **Audit log** of every connection, with passwords removed.

## Install

1. [Download MageCloud.zip](https://github.com/nhatcvk/magecloud/releases/latest/download/MageCloud.zip), unzip it and drag **MageCloud** into Applications.
2. Open it. macOS blocks the first launch because the app is not notarized: go to **System Settings › Privacy & Security** and choose **Open Anyway**.

   Or unblock it with one command in Terminal:

   ```sh
   xattr -dr com.apple.quarantine /Applications/MageCloud.app
   ```

You also need the [`magento-cloud` CLI](https://experienceleague.adobe.com/en/docs/commerce-on-cloud/user-guide/dev-tools/cloud-cli/cloud-cli-overview) installed.

## How to use

1. **Add an account.** Accounts already signed in with the CLI appear by themselves. For another one, choose **Add Account** and sign in through the browser.
2. **Add projects.** Choose **Add Project** from the account's menu and pick the ones you work on.
3. **Connect.** Select a project and choose **Connect** on a service. The card shows the local address, for example `127.0.0.1:41000`.
4. **Open a shell.** Use **SSH** on an environment, or **MySQL** on a connected database.
5. **Use MCP.** Install the server once in **Settings › MCP Server** (needs [uv](https://docs.astral.sh/uv/)), choose **Start MCP** on a connected database, then run the `claude mcp add` command shown in its details.

## Build from source

```sh
git clone https://github.com/nhatcvk/magecloud.git
cd magecloud
./scripts/build-app.sh
open build/MageCloud.app
```

Needs the Xcode Command Line Tools. To publish a version, push a tag such as `v0.2.0`.

## About

MageCloud is an unofficial, community tool. It is not affiliated with, endorsed by or supported by Adobe. "Magento" and "Adobe Commerce" are trademarks of Adobe. The screenshots use made-up accounts and projects.

Licensed under [MIT](LICENSE).
