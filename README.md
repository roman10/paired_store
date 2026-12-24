# paired_store

Pair devices by QR code and share an encrypted connection to one file store over local Wi-Fi. No server.

**Not ready to use.** The code is being moved here from [Trayzero](https://github.com/roman10/trayzero), where it already syncs phones and computers.

## What it will do

- One device hosts a store. Others pair by scanning its QR code.
- Connections use TLS, and each device checks the host's certificate against the QR code.
- Every paired device has its own access, which the host can take away.
- Devices find each other again after their addresses change.

It moves files and nothing else. Encrypting what is in them, and merging changes, is up to the app.

## Licence

[Apache 2.0](LICENSE)
