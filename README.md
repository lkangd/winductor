# Winductor

**English** · [简体中文](README.zh-Hans.md) · [繁體中文](README.zh-Hant.md)

Winductor is a macOS menu bar app for saving and restoring window layouts across displays and desktops. Save named presets for each display arrangement, then restore them manually or choose one to restore automatically when that arrangement returns.

## Get started

Winductor requires macOS 15 or later. It runs in the menu bar in the background; a Dock icon appears while the Main Window is open.

To build from this repository, use Xcode with Swift 6 and the `actool` asset compiler. The app build also needs a usable Developer ID Application signing identity or a self-signed code-signing certificate named `Winductor Dev`. See the [signing and distribution guide](docs/signing.md) (English) for setup and certificate details. From the repository root:

```sh
make app
open build/Winductor.app
```

`make app` builds, bundles localization resources, and signs `build/Winductor.app`. It does not install the app in Applications. If multiple Developer ID identities are available, select one with `CODESIGN_IDENTITY` as described in the signing guide.

## Grant permissions

On first launch, follow the permission guide and use **Open System Settings** to reach the relevant pane:

- **Accessibility** lets Winductor read and change window position, size, minimized state, and fullscreen state.
- **Screen Recording** lets it read window lists and titles across displays and desktops. Winductor does not record screen video.

The guide updates as permissions become available. Restart Winductor when prompted. Until both permissions are ready, the menu bar icon shows **!** and the app does not save or restore layouts. You can reopen the guide from **Settings → General → Permission Guide…**.

Explanations follow Winductor's language. System Settings navigation labels follow the system's primary language when it is supported, with English hints otherwise; their names also vary by macOS version. Prefer the guide's direct navigation buttons.

## Save and restore a layout

1. Arrange your displays, desktops, and application windows.
2. Open **Manage Presets…** from the menu bar, then choose **Save Current Layout…** on **Current Arrangement**. Give the preset a name and save it.
3. Select a saved preset and choose **Restore** to place matching windows back in that layout.
4. Optionally enable **Auto Restore** for one preset in an arrangement. When the display arrangement changes to match it, Winductor restores that preset without asking. If matching presets exist but none has Auto Restore enabled, a Restore Prompt lets you choose and confirm one.

Save a new preset or use **Overwrite with Current Layout…** to remember later layout changes. Winductor does not continuously save your current layout, and it does not automatically restore at app startup.

A display arrangement is identified by the displays, their adjacency, and their rotations. Resolution and the choice of main display do not change its identity. Presets from **Other Arrangements** can be viewed, renamed, or deleted; restoring or overwriting requires the matching current arrangement. Saving presets is unavailable while displays are mirrored.

Restoration affects matching windows in running applications. It does not launch missing applications or move unmatched windows, and it stops after the restore rather than continuously correcting your layout. Some desktop, fullscreen, or minimized-window operations may be unavailable on a particular system; the menu reports unavailable capabilities.

Use **Undo Last Restore** to return to the state captured before the latest restore. If fullscreen apps prevent a complete undo, follow the prompt to exit fullscreen on the affected displays, then undo again. This is one level of undo for restoration; it does not undo deleting or overwriting a preset.

## Choose a language

Open **Settings → General → Language** and choose **Follow System**, **Simplified Chinese**, **Traditional Chinese**, or **English**. Follow System is the default. The selection is saved, and **restarting Winductor is required** to apply a change.

At each launch, Follow System examines your system language preferences in order and chooses the first supported match:

| System language | Winductor language |
| --- | --- |
| English, including regional variants such as `en-GB` | English |
| Chinese with an explicit `Hans` script, such as `zh-Hans-TW` | Simplified Chinese |
| Chinese with an explicit `Hant` script, such as `zh-Hant-CN` | Traditional Chinese |
| Chinese without a script, region `CN` or `SG` | Simplified Chinese |
| Chinese without a script, region `TW`, `HK`, or `MO` | Traditional Chinese |
| Chinese without a script or recognized region, such as `zh` | Simplified Chinese |

An explicit script takes precedence over the region. Unsupported languages are skipped; if none match, Winductor uses English. Missing translations also fall back to English. The Traditional Chinese translation uses Taiwanese software terminology and also serves Hong Kong and Macao.

The app, `DebugCLI`, and `VerifyCLI` share one saved language preference. Each process resolves it at startup. A running app or CLI keeps its current language; start the next CLI invocation after changing the setting to use the new selection. Follow System rechecks system language preferences on each launch.

Dates and numbers follow the system's **region settings**, independently of the interface language. A new preset's suggested name uses the current formatting settings; once saved, that name remains unchanged when you switch language or region. Your preset names and arrangement aliases, and external application names, window titles, and display names, are preserved.

## Data and diagnostics

Presets and logs are stored locally under `~/Library/Application Support/Winductor/`. **Settings → General → Data** provides **Show in Finder** buttons for their folders. Diagnostic logs remain in English.

From a source checkout, these commands display available CLI options and saved presets:

```sh
make debug ARGS=help
make debug ARGS=list-presets
swift run VerifyCLI --help
```

CLI help and human-readable result explanations use the shared language selection. Command names, options, machine-readable fields, status codes, and markers such as `PASS`, `FAIL`, and `SKIP` remain stable.

`VerifyCLI` compares live windows with the preset used for the most recent restore in the current arrangement, or with a preset/snapshot selected using its options. Live inspection requires the host terminal's Accessibility and Screen Recording permissions. Exit code `0` means a report was produced, not that every entry passed; read the verdicts. Exit code `2` indicates a usage, baseline, or snapshot error, and `3` indicates missing permissions.
