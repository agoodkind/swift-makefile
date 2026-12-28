# How a project installs the Swift engine

The project commits [bootstrap.mk](../../bootstrap.mk). When Make reads that file, it prepares a local installer and asks it to select a working `swift-mk`. The binary writes the [shared Make rules](../../Sources/SwiftMkCore/Resources/swift.mk) and lint settings from its embedded resources. A consumer build does not download the engine's source tree.

## How the installer selects a binary

The [installer](../../scripts/swift-mk-bootstrap.sh) uses the following order. A custom binary path means a path other than the managed executable in the project.

| Condition | Behavior |
| --- | --- |
| `_SWIFT_MK_PROVISIONED=1` | Make requires the local installer to exist and contain data. The installer checks that the selected binary starts. Neither step contacts the network. |
| `SWIFT_MK_BIN` selects a custom path | The installer runs the selected executable's version command. A missing or broken executable stops the build. |
| `SWIFT_MK_DEV_DIR` selects an engine checkout | Make copies the installer from that checkout. SwiftPM builds the engine from the checkout for local development. |
| Ordinary consumer build | The installer reuses a working release for up to one hour. It then checks the [latest release](https://github.com/agoodkind/swift-makefile/releases/latest) and reuses the managed executable when its release tag matches and it starts successfully. |

Outside offline mode, Make downloads the installer when the project lacks a usable copy and the developer has not selected a local checkout. An explicit executable path alone does not provide the installer. Offline mode covers engine setup only. Project commands can still require network access.

## What the installer verifies

The installer serializes concurrent installs in one project directory. It compares the downloaded asset's SHA-256 digest with the release checksum before extracting the executable.

- On Apple silicon, the installer checks the notarization ticket on the disk image, mounts it read-only and verifies the executable's signature and signing team.
- On x86-64 Linux, it extracts the engine executable from the release archive.

On macOS the installer links the index store library beside the managed executable. It uses `DEVELOPER_DIR` when set. Otherwise it uses the active developer directory that `xcode-select` reports. This lets the signed binary start with Xcode in a different location from the release runner.

The installer runs the staged binary's version command before replacing the managed executable. A failed checksum, signature or launch check stops installation.

## What happens when the network fails

A normal release lookup or download failure triggers a launch check of the installed executable. If it works, the installer prints a warning and reuses it. A new checkout without a working binary cannot recover this way.

`make update-swift-mk` requests a fresh release download for a managed installation in online mode. A failed forced download stops the update. `make smoke-fetch` tests a fresh install and provisioning in a temporary directory. It leaves the project's installed binary and shared rules intact and refuses to run in offline mode.
