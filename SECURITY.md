# Security

## Reporting a problem

Please don't open a public issue for a security hole. Use GitHub's private
report instead: the repository's **Security** tab → **Report a vulnerability**.
Say what you found, how to reproduce it, and what it exposes.

We aim to answer within a week. Fixes go out in the next release, and we
credit you unless you ask us not to.

## In scope

This code: the app, the Cloud Functions, and the Firestore and Storage rules.

Your own deployment (your keys, your Firebase project, your settings) is
yours to secure. Never commit keys: they belong in Firebase secrets or the
`private/` documents described in SERVICES.md, which no app user can read.
