# TestFlight

Every push to `main` and **Actions → TestFlight → Run workflow** on `main` builds the version in `project.yml` with the workflow run number as its build number. Start a new run rather than re-running an uploaded build: retries reuse the same number.

## One-time setup

1. In Apple Developer, register the explicit App ID `sh.fleetd.glasses` with **Access Wi-Fi Information** and **Hotspot Configuration**. Bluetooth and audio background modes are already in the app's Info.plist.
2. In App Store Connect, create the iOS app **fleetd Glasses** with that ID. Under TestFlight, create an internal group with automatic distribution and add the testers.
3. Under **Users and Access → Integrations → App Store Connect API**, use a team key with the App Manager role and access to cloud-managed distribution certificates. Download the private key once and keep it in a secure vault.
4. In the repository's **Settings → Secrets and variables → Actions**, add `APPLE_TEAM_ID` (Developer membership), `ASC_ISSUER_ID`, `ASC_KEY_ID`, and `ASC_KEY_P8` (base64 of the whole `.p8` file, not raw PEM). On macOS, `base64 -i AuthKey_KEYID.p8 | gh secret set ASC_KEY_P8` sets it from the repo directory without printing it.
5. Run the workflow. Once Apple finishes processing, accept the internal invitation on the iPhone and tap **Install** in TestFlight.

Before any secrets are configured, pushes only check the archive and warn; manual releases and partial setups fail on missing secrets. The archive uses an ad hoc signature to carry the networking entitlements into export without a development certificate or registered device. Xcode signs for distribution and uploads in one step using the API key. Real glasses also need [Meta Developer Mode](../../Packages/GlassesKit/README.md#try-your-own-glasses).
