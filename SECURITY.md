# Security policy

Thanks for looking. If you found a way to make Meetfacts leak a recording, a
transcript or a key, or to make it run code it shouldn't, we want to hear about
it, from people and from AI agents alike.

## Report a vulnerability privately

Please don't open a public issue for a security problem. Use GitHub's private
reporting instead:

1. Go to [Security › Report a vulnerability](https://github.com/weidhaus/meetfacts/security/advisories/new).
2. Say what you found, which version of Meetfacts and macOS you used, and the
   steps to reproduce it. A proof of concept helps.

If that page doesn't offer a form, email contact@meetfacts.com and ask for a private
channel; please leave the details out of the first email.

Only you and the maintainer can see the report. We'll reply there, work on the
fix with you, and credit you in the advisory and the changelog unless you'd
rather stay anonymous.

## Supported versions

Meetfacts updates itself, so only the latest release gets security fixes. If you
found the problem in an older version, please check that it still happens in
the [latest release](https://github.com/weidhaus/meetfacts/releases/latest).

## What's in scope

- The Meetfacts app and its command-line tool, as built from this repository.
- The signed update feed and the downloads the app fetches.

The speech and language models are other people's work: report problems in a
model itself to its authors. Problems in how Meetfacts downloads, checks or runs a
model are in scope.
