# MinnowVPN security

## Scope

Security fixes target the current main branch. MinnowVPN is a research codebase. It has not been audited and nothing in it is FIPS 140-3 validated, so do not rely on it to protect real traffic. The [known limitations](README.md#known-limitations) include gaps in replay protection, cookie handling, zeroisation and update signing that affect security directly.

## Keys in this repository

Every key here is public. The [example configurations](minnowvpn-service/docs/clients/) and tests use values published in [RFC 7748](https://www.rfc-editor.org/rfc/rfc7748#section-5.2), sections 5.2 and 6.1. They exist so that handshakes can be reproduced. Never use them for a tunnel. Generate your own with `wg genkey`.

## Configuration

- The daemon runs as root, creates a network interface and changes the routing table. Run it on a disposable machine or virtual machine first.
- Anyone who can read the daemon's token file can control the tunnel. Keep its group membership small, and keep the local API on the loopback address. The Docker stack listens on every interface, so block TCP 51821 at the firewall.
- Set `ENVIRONMENT=production`, `JWT_SECRET` and `ENCRYPTION_KEY` before exposing the management server. In development mode it accepts an insecure default.
- Keep tunnel keys, identity provider secrets, database passwords and certificates outside the checkout. The Docker setup writes them to `installer/docker/secrets/`, which Git ignores.
- Hostnames under `example.com` and addresses in documentation ranges are placeholders. Replace them with your own.

## Report a security issue

Use **Security → Report a vulnerability** on GitHub when it is available. Otherwise contact Rob Linton privately. If you need a private channel, ask for one without describing the issue in public.

Include the revision, affected component and a minimal example using synthetic data. Keep credentials, personal data, captures and private logs out of public issues. Revoke any exposed credential at its issuer.
