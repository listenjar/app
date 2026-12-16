# passkeys_darwin

[passkeys_darwin](https://pub.dev/packages/passkeys_darwin) 0.4.8 by Corbado ([LICENSE](LICENSE)),
with one change: an error's `details` say Apple's whole error, with those underneath it
([ErrorExtension.swift](darwin/passkeys_darwin/Sources/passkeys_darwin/ErrorExtension.swift)'s
`told`). pub.dev's leaves them empty, and "error 1004" alone names no cause.

Drop this folder once a release on pub.dev says as much.
