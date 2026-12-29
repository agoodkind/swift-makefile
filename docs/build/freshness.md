# When Make rebuilds a project

`make build` compares its prerequisites with a stamp, a file that records when the selected variant last built successfully. If every declared product exists and the inputs and settings remain current, Make skips the build recipe. This also skips lint, product signing and signature verification for that invocation.

## What changes the decision

The [shared Make rules](../../Sources/SwiftMkCore/Resources/swift.mk) ask `swift-mk build-inputs` for prerequisites when Make selects the build goal. The engine lists tracked files and untracked files that Git does not ignore. It omits generated outputs and build directories from source discovery.

The engine includes Swift and native sources, headers, property lists, Xcode settings, the package lockfile, XcodeGen specifications and Tuist inputs. It also includes source directories and the Makefiles that Make has read. The engine escapes spaces and literal dollar signs in the paths it returns.

Make runs the recipe when an input or product becomes newer than the stamp. The engine also records the source path list alongside a digest of the build settings. A new, renamed or deleted source changes that list even if the remaining files retain their timestamps. A missing product or a change to the settings forces a build.

Only a successful recipe updates the stamp. A failed build leaves the previous stamp untouched. `make clean` removes the stamps. `make build FORCE=1` requests a build regardless of timestamps.

## Project settings

Each build variant has its own settings file and stamp. The following settings let a project account for inputs and outputs that the engine cannot infer.

| Setting | Effect |
| --- | --- |
| `SWIFT_MK_BUILD_VARIANT` | Selects the stamp. Separate values for Debug and Release keep the two configurations independent. |
| `SWIFT_MK_BUILD_INPUTS` | Adds file prerequisites such as a license or a patch stamp. |
| `SWIFT_MK_BUILD_PRODUCTS` | Lists outputs that must exist, such as the app bundle or an executable. |
| `SWIFT_MK_BUILD_SETTINGS` | Adds project-specific values to the settings digest. A release tag that changes the product version is one example. |

Input and product lists accept quoted paths and backslash escapes for spaces. The engine already includes the build and generation commands, configuration, team and signing identity in its settings comparison.

## Limits of timestamp checks

A checkout can change timestamps without changing source text and cause an extra build. Conversely, an edit that preserves the relevant timestamps and path list can escape detection. Make cannot detect the removal of an output that the project did not declare. A forced build repeats the checks in all three cases.

The stamp applies to the explicit build goal. Commands such as `make run` and `make deploy` invoke the build pipeline directly.
