# Signing

The project chooses the signing identity and team. The engine applies those choices to Xcode builds, signs the products the project lists and checks the resulting signatures. The project controls its release packaging and any provisioning profiles it needs.

## Which commands require settings

The project lists required settings in `SWIFT_MK_REQUIRED_SETTINGS`. Generation, builds, tests, deployment and release builds stop when a required value is missing or blank. The error identifies the missing settings and the command to repeat. Source checks, formatting, help, cleanup and CI quality checks do not require Apple signing credentials.

The engine checks the environment and the optional local Xcode configuration. For example, a project that requires `DEVELOPMENT_TEAM` can build in a new worktree when the shell already supplies the value. The project does not need a copy of another checkout's local settings.

## How Xcode receives the signing configuration

The engine reads signing settings from the environment first. The following table lists the variables for each setting in priority order.

| Setting | First choice | Second choice | Third choice |
| --- | --- | --- | --- |
| Identity | `SWIFT_MK_SIGN_IDENTITY` | `CODE_SIGN_IDENTITY` | |
| Team | `SWIFT_MK_SIGN_TEAM` | `DEVELOPMENT_TEAM` | `TUIST_DEVELOPMENT_TEAM` |
| Style | `SWIFT_MK_SIGN_STYLE` | `CODE_SIGN_STYLE` | |
| Keychain | `SWIFT_MK_SIGN_KEYCHAIN` | `CODE_SIGN_KEYCHAIN` | |

The local configuration supplies values the environment leaves blank. Signing uses the project's [local configuration example](../../Sources/SwiftMkCore/Resources/scaffold/local.xcconfig.example) as the format for those values. The setting `SWIFT_MK_VERIFY_XCCONFIG` selects a different file for signing and verification.

An explicit style takes precedence. Otherwise, an identity selects manual signing and a team alone selects automatic signing. An identity of `-` requests ad hoc signing. If the project supplies neither an identity nor a team, the engine leaves the Xcode configuration alone.

When the engine writes a signing override, it sets `XCODE_XCCONFIG_FILE` for the build. It preserves a value the caller already set. A project can specify both `SWIFT_MK_VERIFY_WORKSPACE` and `SWIFT_MK_VERIFY_SCHEME` to check the effective signing settings before compilation. The optional `SWIFT_MK_VERIFY_CONFIGURATION` selects the configuration for that check.

The dead code coverage build disables signing while it creates its index. A provisioning failure would otherwise leave the analyzer with an incomplete record of the code that Xcode compiled.

## What happens after compilation

An ordinary build signs the files in `SWIFT_MK_SIGN_PRODUCTS` when an identity is available. The project can also specify `SWIFT_MK_SIGN_BUNDLES_DIR` to include the top-level resource bundles in that directory. An explicit signing identifier takes precedence over a prefix. With a prefix alone, the engine appends the product filename without its extension.

The engine checks signatures when it has an expected team or identity. The two verification settings select different checks.

| Setting | Check |
| --- | --- |
| `SWIFT_MK_VERIFY_SIGNING_PATHS` | The engine reads the signature on each listed artifact and checks the signing mode and team. |
| `SWIFT_MK_VERIFY_SIGNING_ROOTS` | The engine finds runnable apps under each root and verifies their signatures, including nested extensions and frameworks. It skips simulator products. A missing or unreadable root fails verification. The check also fails if it cannot find a runnable app. |

A build that expects a certificate rejects ad hoc signatures. When the project specifies a team, the engine compares that team with the signature's team identifier.

Deployment and installation require a successful ordinary build. The CI verification build checks only the declared product roots after compilation. It does not sign the ordinary build's product list. The project release command signs its own artifacts. The release workflow can submit those artifacts to Apple for notarization and staple the returned ticket to supported formats.

## How CI selects an identity

The signing action reads one PKCS #12 archive from `APPLE_DEVELOPER_ID_P12_BASE64` and its password from `APPLE_DEVELOPER_ID_P12_PASSWORD`. The archive can contain several certificates and their private keys. The workflow input `signing-identity-name` must match exactly one certificate's full common name.

The engine imports the identities into a temporary keychain and checks that macOS accepts the selected identity for code signing. The action reports the keychain path, the selected certificate fingerprint and the fingerprints of all imported identities. Build steps use the selected fingerprint to identify the certificate.

On GitHub Actions the search list includes the temporary signing keychain and the System keychain. The runner and signing tools need the same user session and home directory. After the signing stages, the cleanup step removes the temporary keychain and restores the prior search list.
