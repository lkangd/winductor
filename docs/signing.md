# Winductor signing, notarization, and distribution guide

> This project has **no .xcodeproj**. Daily builds use `make app` (`Scripts/make-app.sh`:
> swift build → assemble `build/Winductor.app` → Developer ID signing + Hardened Runtime).
> Releases use `make release` (`Scripts/release.sh`). Complete the one-time prerequisites
> with the `make setup-dist` wizard (`Scripts/setup-distribution.sh`).
> Until you have a Developer ID, use a self-signed certificate for development and local
> packaging as described in the transition section.
> Distribution uses Developer ID signing + Apple notarization, with the DMG published to
> GitHub Releases, not the Mac App Store (App Sandbox prevents controlling other applications'
> windows, and App Review rejects private APIs).

## 0. Why development and releases use the same certificate

TCC permissions (Accessibility / Screen Recording) are bound to the designated requirement
(bundle ID + signing certificate). Signing the same bundle ID with a different certificate
invalidates its permissions. Development builds (`make app`) and release builds (`make release`)
use the same Developer ID Application certificate and bundle ID, so the local machine needs
permission only once, shared by development and installed builds.

Two **frozen values** (changing them after release invalidates every user's TCC permissions):

- Bundle ID: `com.lkangd.winductor`
- Signing certificate: Developer ID Application (valid for 5 years; when renewed with a new
  certificate from the same Team, the designated requirement matches by Team ID and preserves permissions)

## Transition: before you have a Developer ID

When `make app` cannot find a Developer ID Application certificate, it automatically falls back
to the self-signed `Winductor Dev` certificate. The bundle ID, Hardened Runtime, versioning, and
remaining workflow stay the same. Create the certificate once:

1. Keychain Access → Keychain Access menu → Certificate Assistant → Create a Certificate…
2. Name: `Winductor Dev`; Identity Type: Self Signed Root; Certificate Type: Code Signing.
   Select “Let me override defaults” and set validity to `3650` days (the default is 365 days;
   recreating an expired certificate requires granting permissions again).
3. Save it to the login keychain, then run `make app`.

For local packaging, `make dmg` produces a universal binary and
`build/Winductor-<VERSION>.dmg`, signed with the same certificate, **without notarization**.
Gatekeeper blocks other users on first launch; they must right-click → Open or allow it in
System Settings → Privacy & Security. `make release` still requires Developer ID.

After obtaining a Developer ID, run `make setup-dist`. `make app` automatically prefers Developer ID.
The wizard's final step clears the permissions associated with the `Winductor Dev` signature,
optionally removes that self-signed certificate, and has you grant permissions once more.

## 1. One-time prerequisites (manual steps guided by `make setup-dist`)

1. **Join the Apple Developer Program** (individual membership, USD 99/year):
   <https://developer.apple.com/programs/enroll/>. You can create a Developer ID certificate
   after enrollment is approved.
2. **Create a Developer ID Application certificate**: Xcode → Settings → Accounts → select
   your Apple ID → Manage Certificates… → + in the lower-left corner → Developer ID Application.
   The certificate and private key are stored in the login keychain. Verify:

   ```bash
   security find-identity -v -p codesigning | grep "Developer ID Application"
   ```

3. **Export a private `.p12` backup**: Keychain Access → login keychain → My Certificates →
   right-click the certificate → Export…. Choose .p12 (including the private key), set a strong
   password, and store it privately. **Never commit it to the Git repository**.
   Losing the private key means creating a new certificate and requiring every user to grant permissions again.
4. **Notarization credentials**: open <https://account.apple.com> → Sign-In and Security →
   App-Specific Passwords, generate one, then run:

   ```bash
   xcrun notarytool store-credentials winductor-notary \
       --apple-id YOUR_APPLE_ID_EMAIL --team-id YOUR_TEAM_ID --password APP_SPECIFIC_PASSWORD
   ```

   Credentials are stored in the login keychain. Scripts read the profile named `winductor-notary`
   (override with `NOTARY_PROFILE`).
5. **GitHub repository**: run `gh auth login`, then `gh repo create` and set the repository as `origin`.

## 2. Daily development: `make app`

- Certificate selection: `CODESIGN_IDENTITY` → the **only** Developer ID Application certificate
  in the keychain → self-signed `Winductor Dev`. If you have multiple Developer ID certificates
  or temporarily want another certificate, use `CODESIGN_IDENTITY=CertificateName make app`
  (changing certificates invalidates local permissions).
- Builds only the host architecture. Only Developer ID signatures add a secure timestamp;
  builds using the self-signed certificate work offline.
- Always enables Hardened Runtime (`--options runtime`) for consistent development and release behavior.
  Private frameworks (SkyLight / HIServices) loaded through `dlopen` are Apple-signed system libraries,
  so library validation allows them directly, with **no entitlements required**. Accessibility and
  Screen Recording rely on runtime TCC permissions and likewise require no entitlement.
- Versioning: `VERSION` → `CFBundleShortVersionString`; `git rev-list --count HEAD` → `CFBundleVersion`.

## 3. Release: `make release`

Update `VERSION` to the new version and commit it, then run `make release`. The script:

1. Checks that the worktree is clean, the `v<VERSION>` tag does not exist, origin is configured,
   gh is authenticated, and notarization credentials are available; runs `swift test`.
2. Builds with `RELEASE=1`: a universal binary (arm64 + x86_64) with a secure timestamp;
   confirms that the signing certificate is Developer ID Application.
3. Zips the `.app` and submits it for notarization, then runs `stapler staple` on the approved `.app`
   (allowing Gatekeeper approval even on an offline first launch after copying from the DMG).
4. Uses `Scripts/make-dmg.sh` to package `build/Winductor-<VERSION>.dmg` (including an `/Applications`
   shortcut), then signs, notarizes, and staples it.
5. Verifies with `codesign --verify --strict`, `spctl --assess` (for both .app and DMG), and `stapler validate`.
6. After confirmation, creates the `v<VERSION>` tag, pushes it, and uploads the DMG with `gh release create`.

If notarization fails, the script retrieves `notarytool log` and prints Apple's detailed findings.

## 4. Verify signatures

```bash
codesign -dvv build/Winductor.app
# Expect: Identifier=com.lkangd.winductor, Authority=Developer ID Application: …, flags=0x10000(runtime)

# Designated requirement (the identity TCC binds to; should stay unchanged across rebuilds):
codesign -dvr- build/Winductor.app
```

## 5. First-launch permissions

The order is fixed: **Accessibility → Screen & System Audio Recording**. Until both are granted,
the application stays **Not Ready**: it only polls, saves no snapshots, and triggers no restores.
**Restart the application once** for permissions to take effect. The application does not run
in a degraded mode without permissions.

## 6. Reset and recovery

```bash
# Explicitly reset an individual permission (grant it again to recover)
tccutil reset Accessibility com.lkangd.winductor
tccutil reset ScreenCapture com.lkangd.winductor
```

- **Lost certificate**: import the .p12 backup. Without a backup, create a new certificate;
  every user must grant permissions again.
- **Gatekeeper block**: notarization or stapling did not succeed. Diagnose with
  `spctl --assess -vv` and `xcrun stapler validate`.
