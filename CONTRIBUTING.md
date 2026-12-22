# Contributing

Takt is a small, experimental project. For anything larger than a fix, open an issue first.

## Check your change

```sh
brew install xcodegen
scripts/build-adhoc.sh   # build, tests, isolation check; run it before every pull request, there is no CI on GitHub
```

This needs no Apple developer account. To run the app, set your team as described in the [README](README.md#-build-it).

## Rules that do not bend

- No network entitlement, in any process. No third-party dependencies.
- No key codes, characters, window titles or app names outside the capture callback or the category classifiers.
- Takt is neutral about what people log. No lists of substances beyond everyday examples, no claims about effects, no advice.
- New entitlements need a reason in the pull request and an entry in `scripts/verify-isolation.sh`.
- Words in the app follow [docs/brand/voice.md](docs/brand/voice.md).

## Keep your data out of it

Never attach real exports, databases, reports or logs to an issue or pull request. Use `--demo` for screenshots.

Contributions are licensed under [GPL-3.0-or-later](LICENSE).
