# Security

Tokens and webhook secrets are read from configuration or environment variables and are not logged by the framework. Run the bot as an unprivileged user, make spool and dead-letter files owner-only, and use a dedicated directory with restrictive permissions. The framework does not set spool file permissions itself.

Webhook requests are bounded by `max_body_bytes`, checked against `X-Telegram-Bot-Api-Secret-Token` using a constant-time value comparison, and rejected unless the configured path and method match. The built-in listener parses ordinary HTTP requests; it is not a hardened general-purpose HTTP server. Restrict access at the reverse proxy/firewall and enforce request limits there too. The queue is at-least-once: handlers must tolerate duplicate update IDs. Native `acl` admission and `audit_hook` records are available for application authorization and audit trails; keep audit sinks outside the bot process when tamper resistance is required.

The built-in LuaSocket listener serves plain HTTP. Configure TLS at a trusted reverse proxy. This repository does not implement a TLS listener or mTLS/TLS helper configuration. Do not expose the listener directly to an untrusted network.

Telegram API calls use curl. Local uploads are confined to the configured `file_root`, including symlink resolution, and are limited to regular files of 16 MiB or less. Never pass untrusted user input as a local path. Spool replay is a framed local file log, not a transactional database; use protected storage and external backups if required.

The built-in listener is plain HTTP. TLS, certificate rotation, and mTLS are not implemented in native Lua; terminate TLS and enforce client certificates at a trusted reverse proxy or service mesh. Do not expose the listener directly to an untrusted network.

The schema URL is fixed to the public upstream repository. It is fetched only when explicitly requested, parsed in memory, and never committed. Treat remote schema availability as a build/runtime dependency and pin a reviewed copy at the network perimeter if your deployment requires reproducibility.
