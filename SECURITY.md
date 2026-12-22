# Security

Takt listens to input timing and stores personal data, so security reports are very welcome.

## Report a problem

Please do not open a public issue. Use **Security → Report a vulnerability** on the [repository page](https://github.com/happylittlepete/takt/security). Only the maintainer sees the report.

Leave out personal data: no Takt exports, no database files, no real logs.

Takt is maintained by one person in spare time. Only the latest version gets fixes.

## What counts

Anything that breaks a line in the README's [Private by design](README.md#-private-by-design), for example:

- a key code, character, window title or camera image that leaves the process that saw it
- any way for a Takt process to reach the network
- another program reading Takt's data or commanding the agent over XPC

Out of scope: an attacker who already has administrator rights on the Mac.
