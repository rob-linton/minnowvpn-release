# Third-party material

The [MIT licence](LICENSE) covers the first-party MinnowVPN code and documentation by Rob Linton. Third-party material retains its own terms and attribution.

## WireGuard

MinnowVPN implements the protocol described in the [WireGuard paper](https://www.wireguard.com/papers/wireguard.pdf) from scratch. It contains no WireGuard source code. WireGuard is a registered trademark of Jason A. Donenfeld, and this project is not affiliated with or endorsed by the WireGuard project.

## Included in this repository

| Material | Where | Terms |
| --- | --- | --- |
| Published test values | Keys from [RFC 7748](https://www.rfc-editor.org/rfc/rfc7748#section-5.2), sections 5.2 and 6.1, in the tests, [verification programs](minnowvpn-service/src/bin/) and [example configurations](minnowvpn-service/docs/clients/) | Facts published by the IETF |
| Flutter project templates | Generated runner and build files in [minnowvpn_client](minnowvpn_client/) and [minnowvpn_console/web](minnowvpn_console/web/) | [BSD 3-Clause](https://github.com/flutter/flutter/blob/master/LICENSE), Copyright 2014 The Flutter Authors |

## Obtained separately

| Material | Used for | Terms |
| --- | --- | --- |
| [boringtun](https://github.com/cloudflare/boringtun) | The reference for cross-checking intermediate values. None of its code is included | BSD 3-Clause |
| [Wintun](https://www.wintun.net/) | The network driver on Windows, which the operator installs | The licence supplied with the driver |
| Container images | PostgreSQL, Redis, Caddy, fail2ban, Watchtower, Prometheus, Grafana and exporters, named in the [Compose file](installer/docker/docker-compose.yml) | Each project's licence |

## Dependencies

Cargo, Dart, Flutter and npm packages are maintained separately and are not relicensed here. The cryptography comes from the RustCrypto and dalek projects. See the [daemon manifest](minnowvpn-service/Cargo.toml), the [server](minnowvpn_server/pubspec.yaml), [console](minnowvpn_console/pubspec.yaml) and [desktop client](minnowvpn_client/pubspec.yaml) manifests, and the [test manifest](tests/e2e/package.json).
