# Development history

This repository was prepared from two private ones: the main project and the daemon. The imported history contains 191 commits: 57 from January 2026, 79 from February, 53 from March and 2 from 1 January 2027. The commits after those prepared this edition.

## Reading the graph

- Every imported commit keeps its original author and committer timestamps and time zone offsets, and the commits of the main project keep their order.
- Sanitisation changed the commit IDs. Author and committer identities were unified under one public identity. A small number of messages were reworded where they named private systems or files that are no longer present.
- 24 commits do not change any file here. Some only moved a submodule pointer, and the content of the others was removed. They remain as timeline entries.

## The daemon

From 3 February 2026 the daemon lived in a repository of its own, which the main project included as a submodule. Here it is an ordinary directory, [minnowvpn-service](../minnowvpn-service/), with one continuous history.

- 18 commits from the daemon repository are placed just before the main commit that first used them, with their own dates. Seven earlier ones duplicated commits already in the main project.
- Four early submodule pointers named revisions that no longer exist. Those commits show the nearest surviving version of the daemon.
- The first versions were marked proprietary, and the daemon was licensed under Apache-2.0 from 4 February 2026. This edition is covered by the repository's [MIT licence](../LICENSE), and the older licence notices remain visible in the history.

## What was removed or replaced

- **Removed from every commit:** assistant configuration, working notes and plans, server logs, design source files, a runtime database, and a script that published to another repository.
- **Replaced in every commit:** WireGuard keys are now values published in RFC 7748. Where a handshake needs a pair, the pair matches. Hostnames, server addresses, email addresses and test passwords hold documentation values. Image metadata was stripped.

Some historical messages and documents therefore describe files that cannot be found here.

## Timeline

| Date | Milestone |
| --- | --- |
| 28 January 2026 | First commit, under the working title SecureGuard |
| 29 January 2026 | A functional WireGuard client and server in Rust, with the console, desktop client and single sign-on |
| 31 January 2026 | The daemon's local API moves from a socket to HTTP with bearer tokens |
| 1 February 2026 | Installers for macOS and Linux, and the Docker Compose stack |
| 2 February 2026 | Renamed to MinnowVPN |
| 3 February 2026 | Version 1.1.0 |
| 1 March 2026 | Sign-in with the device-code flow and client-side keys |
| 3 March 2026 | Version 1.1.1 |
| 1 January 2027 | The architecture document |
