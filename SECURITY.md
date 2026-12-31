# Security and privacy

MLX Pro is a development alpha. Use trusted models, local accounts and private networks. Treat project files, model output and tool results as untrusted input.

## Report a concern

Keep vulnerabilities and personal information out of public issues. If GitHub shows **Report a vulnerability** on the repository’s Security tab, use that private form. Otherwise request a private contact from [the maintainer](https://github.com/mrdulasolutions) before sending details. A public request for a contact should contain no technical details.

Share the commit, macOS version, affected feature, impact and a minimal example using synthetic data through the agreed private channel. Never send live API keys, signing keys, original documents or chat databases.

## Local data and access

- The app runs outside the App Sandbox. Only add models, local MCP commands and dependencies you trust. Local commands can access files as your macOS account.
- History includes processed attachments. The SQLite database has no separate encryption. Backups may contain chats, training data and adapters. See [Files on disk](Docs/Guide.md#files-on-disk).
- Local chat and training use installed model files. Setup, catalog checks and downloads contact external services. MCP tools may send arguments to another service or change data there.
- Network sharing is optional. Use a separate key for each person or client. Check the server certificate. Keep the owner key and private certificate key on the server Mac. Avoid public port forwarding.
- Treat a [collection grant](Docs/Knowledge.md) as access to every file’s text, including future additions. The local owner key can read all collections. Deleting an index entry leaves chat excerpts, training copies and any client copies intact.
- Grant only the tools a user needs. API permissions can allow calls without a confirmation dialog. Revoke exposed keys in **API Access** and replace provider credentials at the provider.
- Treat all [cluster peers](Docs/Cluster.md) as trusted participants. They process parts of the same workload.

Read the [network](Docs/Network.md) and [tool](Docs/Tools.md) guides before enabling access.
