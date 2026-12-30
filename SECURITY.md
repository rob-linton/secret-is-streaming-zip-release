# Streaming ZIP writer security

## Scope

Fixes target the standalone Dart writer on main. Earlier revisions record the original application code. Read the [format limits and failure behaviour](docs/design.md) before integrating the package.

## Handling archives

- Write into a new file in a directory you control. Keep the directory and source files stable for the duration of the operation. The output can be visible before the final directory is written.
- Use names appropriate for the intended extraction system. Relative names can still collide on case-insensitive or Unicode-normalising filesystems. Verify them for your application before writing.
- Keep untrusted archives separate from the supplied examples. Use an extractor with its own checks on entry paths, sizes and destination files.
- The files are stored in clear text. CRC32 detects accidental corruption and provides no authentication.

## Report a security issue

Use **Security → Report a vulnerability** on GitHub when it is available. Otherwise contact Rob Linton privately. If you need a private channel, ask for one without describing the issue in public.

Include the revision, affected component and a minimal example using synthetic data. Keep credentials, personal data, captures and private logs out of public issues. Revoke any exposed credential at its issuer.
