# Security Policy

MageCloud handles Adobe Commerce Cloud sessions, SSH tunnels and database connection details, so security reports are taken seriously.

## Supported versions

Only the [latest release](https://github.com/nhatcvk/magecloud/releases/latest) receives security fixes. If you are on an older build, update first and check whether the problem is still there.

## Reporting a vulnerability

Please do not open a public issue for a security problem.

Report it privately through GitHub: open the [Security tab](https://github.com/nhatcvk/magecloud/security/advisories/new) of this repository and choose **Report a vulnerability**. Only the maintainer can see the report.

A useful report says:

- the MageCloud version (MageCloud → About) and the macOS version
- what you did, what happened, and what you expected
- what an attacker could gain, if you know

Leave real credentials, tokens, hostnames and customer data out of the report. Replace them with placeholders.

## What to expect

This is a personal project maintained in spare time. You should get a first answer within a week. If the report is confirmed, the fix ships in a new release and the advisory is published with credit to you, unless you prefer to stay unnamed.

## Scope

In scope: the MageCloud app and the scripts and workflows in this repository.

Out of scope: the `magento-cloud` CLI, Adobe Commerce Cloud itself, and the MariaDB MCP server the app can install. Report those to their own maintainers.
