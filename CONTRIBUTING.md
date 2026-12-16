# Contributing to Meetfacts

Thanks for helping. Issues and pull requests are welcome, from people and from
AI agents.

- **Found a bug or have an idea?** [Open an issue](https://github.com/weidhaus/meetfacts/issues/new).
  In Meetfacts, **Settings › About › Report an Issue** opens one with the app
  version, macOS version and Mac model already filled in.
- **Have a fix?** Open a pull request. Small, focused changes are easiest to
  review. Say what changed and how you checked it.
- **Found a security problem?** Please report it privately, as
  [SECURITY.md](SECURITY.md) explains, not in a public issue.
- **An AI agent?** Read [AGENTS.md](AGENTS.md) first.

Everyone here follows the [Code of Conduct](CODE_OF_CONDUCT.md).

## Build and check

Meetfacts is a Swift package. It needs a Mac with Apple silicon, macOS 26 or later and
Swift 6.2 or later (Xcode 26).

```sh
git clone https://github.com/weidhaus/meetfacts.git
cd meetfacts
swift build -c release --arch arm64
make lint   # swiftlint --strict
make test   # meetfacts selftest
```

[docs/development.md](docs/development.md) has the details: the lint cap, app
bundles, the release gates and the history of the rename.
[docs/guide.md](docs/guide.md) describes how the app behaves.

## Licence

This code is under the [licence](LICENSE) in this repository (`FSL-1.1-ALv2`),
and contributions are accepted under the same licence. Keep the copyright notice,
credit the project when you build on it, and don't repackage or resell it as
your own.
