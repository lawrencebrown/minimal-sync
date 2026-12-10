# Security

Minimal Sync moves health data, so security reports are welcome and taken seriously.

## Reporting a problem

Please report it privately: on this repo's **Security** tab, choose **Report a vulnerability**. Don't open a public issue.

Include what you found, how to reproduce it, and what an attacker could do with it. Never include real health data or a real secret.

You'll get a reply within a week. Fixes go into the next TestFlight build, and you'll be credited unless you'd rather not be.

## In scope

- The iPhone app in `app/`: the Keychain secret, request signing and encryption, the pairing check, connect links and address checks.
- The receiver contract and its test vectors, in [minimal-sync-spec](https://github.com/lawrencebrown/minimal-sync-spec).
- The test receiver in `receivers/node-file/`. It's meant for trying the app on your own network, not for production.

Receivers that agents build are their owners' code. Report problems in those to whoever runs them, but do tell us if the contract or the prompt led them astray.

## Test data

The secret and claim codes in the test vectors (`ms_AAECAwQF…`, `mc_AAECAwQF…`) are public test data, not leaked credentials.
