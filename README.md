# FuelLens

FuelLens is a mobile-first Progressive Web App for tracking fuel purchases, odometer readings and engine oil changes across multiple vehicles. It reports actual INR purchases, recorded distance, full-tank mileage, and estimated consumption and travel cost. Users can create entries offline and use their phone camera or gallery to scan an odometer. OCR runs in the browser and requires confirmation before saving.

## Stack and architecture

The standalone .NET 10 Blazor WebAssembly app uses custom CSS, Chart.js, Tesseract.js, IndexedDB, and a service worker. Supabase provides password authentication, PostgreSQL REST and RPC endpoints, and optional private image storage. GitHub Pages serves the static site and GitHub Actions verifies and packages it.

```mermaid
flowchart LR
    User[Android / iPhone / desktop] --> App[Blazor WebAssembly PWA]
    Pages[GitHub Pages] --> App
    App --> OCR[Local camera, canvas and Tesseract]
    App --> Cache[Scoped IndexedDB snapshot and outbox]
    App --> Auth[Supabase Auth]
    App --> API[Supabase Data API and RPC]
    API --> DB[PostgreSQL with RLS]
    App --> Photos[Private Supabase Storage]
```

```mermaid
erDiagram
    AUTH_USERS ||--o| PROFILES : creates
    AUTH_USERS ||--o| APPROVED_ACCOUNTS : grants_access
    PROFILES ||--o{ VEHICLES : owns
    PROFILES ||--o| USER_SETTINGS : configures
    PROFILES ||--o{ OPERATIONS : deduplicates
    VEHICLES ||--o{ ODOMETER_LOGS : records
    VEHICLES ||--o{ FUEL_ENTRIES : records
    VEHICLES ||--o{ OIL_CHANGES : records
    VEHICLES o|--o| USER_SETTINGS : defaults_to
    ODOMETER_LOGS o|--o| FUEL_ENTRIES : links
```

The app calculates reports in C# so cached entries and offline writes can appear immediately. SQL reporting functions implement the same calendar and mileage rules for database-side reporting. Secured write RPCs handle one fuel purchase and its odometer log in the same transaction. The server serializes writes per user, checks chronological neighbours and enforces version checks on edits. User records and photos remain protected when the REST API is accessed directly.

### Reporting rules

- A daily distance is the total change between successive odometer readings recorded on the same local date. Days without a usable pair show unavailable distance. Report intervals that fully contain the endpoints can include cross-day distance, labelled as unallocated to individual days. Trips that cross a report boundary without a reading inside the interval cannot be allocated to that interval.
- A full-tank mileage cycle begins after the opening full refill and includes every partial refill and the closing full refill. Replacements split distance and mileage series. Opening readings without a dated baseline contribute no distance.
- Fuel purchases are actual cash expenditure. Estimated litres consumed and travel cost use measured mileage when available, otherwise the vehicle's expected mileage. The estimate uses the period's weighted purchase price, or the latest available price at the end of the period.
- FuelLens stores times in UTC and defaults to Asia/Kolkata for reporting. Daily, Monday-start weekly, monthly, annual and custom report windows use the selected timezone. Values are stored in INR and kilometres.

## Develop on Bazzite

Run these checks from `/home/Pezy/Projects/FuelLens`:

```bash
dotnet --list-sdks
git --version
git config --get user.name
git config --get user.email
```

Install .NET 10 alongside any existing SDKs in your user directory. The portable install avoids system package layering, `sudo`, and changes to the immutable base image.

```bash
curl -fL https://dot.net/v1/dotnet-install.sh -o /tmp/dotnet-install.sh
bash /tmp/dotnet-install.sh --channel 10.0 --install-dir "$HOME/.dotnet" --no-path
export PATH="$HOME/.dotnet:$PATH"
dotnet --version
```

Use a current .NET 10 SDK and native dependencies for Fedora if a library is missing. Use a Fedora Distrobox for optional PostgreSQL client tools when they are unavailable on the host. Git is normally available on Bazzite.

```bash
distrobox create --name fuellens-tools --image registry.fedoraproject.org/fedora:latest
distrobox enter fuellens-tools
sudo dnf install postgresql
```

Run the app using the included localhost profile:

```bash
cp Properties/appsettings.Development.example.json wwwroot/appsettings.Development.json
dotnet restore FuelLens.slnx
dotnet run --project FuelLens.csproj --launch-profile http
```

Open **http://localhost:5126** and select **Explore sample data**. Demo changes reset on reload. Sample data is available in the local demo and browser tests. HTTPS or a trusted loopback origin is required for service workers, browser crypto, and direct camera integration. When testing on a physical device, use a trusted HTTPS origin and allow that exact callback URL in FuelLens-DEV.

When you are ready to exercise remote integration, set `DemoEnabled` to `false` in the ignored development settings file and enter the development Supabase URL and **publishable** key. The versioned `wwwroot/appsettings.json` contains blank connection settings. The development environment file is excluded from publish. Keep Supabase secret keys and database passwords in administrator-controlled storage.

Set your Git author identity locally when you make the first commit:

```bash
git config user.name "Your display name"
git config user.email "Your GitHub email or noreply address"
```

## Configure Supabase and username accounts

1. Create separate Supabase projects named **FuelLens-DEV** and **FuelLens-PROD**. Use separate credentials and approved account lists. Copy each project URL and publishable key from its dashboard.
2. Open **Connect** in the Supabase dashboard. In DBeaver, choose PostgreSQL, use the displayed session pooler host and username if you lack IPv6, use port **5432**, and connect to database **postgres**. Enable TLS using the connection instructions provided by Supabase. Save the database password only in your local credential store. Give DEV and PROD connections distinct names.
3. Apply the versioned SQL files under `Database/Migrations/` in numeric order. First apply them to DEV as the database administration role. In DBeaver use manual commit for each migration and commit only after checking the output. With `psql`, use the connection details from **Connect** through local PostgreSQL connection settings or securely supplied environment variables:

   ```bash
   for migration in Database/Migrations/*.sql; do
       psql -X -v ON_ERROR_STOP=1 --single-transaction -f "$migration" || break
   done
   ```

   Use the loop for an empty environment. For an existing environment, run only unapplied files, and record the versions and test results for each project. Production migrations are a separate approved operation. If a migration fails in a transaction, it rolls back. For a committed change, take a backup and apply a reviewed corrective migration. For a restore, first rehearse against a separate project and confirm both Auth and Storage recovery.
4. Under **Authentication → Sign In / Providers**, enable **Email** and allow new users to sign up. Disable **Confirm email** for this dedicated FuelLens project and set the minimum password length to 6, the Supabase minimum. Keep anonymous sign-in and unused providers disabled. FuelLens uses each username with an internal `@users.fuellens.invalid` identifier so Supabase can manage the password. That identifier has no mailbox. Account recovery requires the administrator to verify the user and reset their password through the Supabase Auth Admin API.
5. Open FuelLens and choose **Create an account**. After registration, the app prompts the user to request approval. In **Authentication → Users**, find the matching username and verify the user outside the app. Use the user ID and username with [the approval example](Database/Seed.sql). The approval is tied to the account ID. Revoke access with `is_active = false`. Storage preview links expire after two minutes.
6. In DEV, verify registration, rejection before approval, sign-in after approval, and one photo upload and signed preview across two separate users. Test the oil-change history by saving separate observed and service readings, then reloading. Complete the local SQL and browser tests before applying the production schema.

### Oil changes

Open **Oil Changes** from the dashboard or a vehicle card. Select the vehicle and service date, then enter the **Oil change at (km)** value. To read the display from a speedometer photo, capture or upload an image and confirm the separate **Observed odometer (km)** value. Use the observed reading for the oil change only if they match. The oil-change history stores both kilometre values when supplied and can be edited or deleted. Photos for oil changes are used for on-device recognition and previews. Saved oil changes are available offline, and writing changes requires connectivity.

### Offline and photo handling

The service worker caches application assets under the site’s own base path. Authorized snapshots and pending entries use a private IndexedDB store scoped to the active account. Only new fuel and odometer entries can be created offline. Edit and delete operations on synchronized records require connectivity. Logging out or switching accounts clears cached records and unsent changes. Users can review rejected pending entries in History, edit their values, discard them, or retry. Browsers can evict IndexedDB. Unsynced entries stay on the originating device.

For OCR, crop tightly around the total odometer. Browser orientation handling is supplemented by a rotate control. Recognition confidence is Tesseract's text confidence and should be checked against the photo. Glare, motion blur, unusual fonts and mechanical odometers can require manual entry. The OCR worker, chart library and English data are pinned and served locally. Use OCR while online once to cache its resources for later offline use. To refresh the vendored files, run `bash scripts/fetch-browser-assets.sh` and review the licenses, versions and checksums before committing.

Photo storage is opt-in. Photos are compressed to JPEG before upload. Because Storage and PostgreSQL use separate APIs, a failed save can leave a private upload without a database reference. Admins can inventory the private bucket and remove confirmed unreferenced objects after pending sync has been resolved. User preferences apply to future photos. Previously saved photos can be removed when editing their records.

## Publish to GitHub Pages

The proposed public repository is **asgharpezy/fuellens**. On GitHub Free, Pages hosting for this setup requires a public repository. The repository contains the public source code and SQL migrations. Supabase stores the live database and private photos.

After the repository is approved and available, select **Settings → Pages → Build and deployment → GitHub Actions**. Create the environment `github-pages-build` and add these environment variables:

- `FUELLENS_SUPABASE_URL`
- `FUELLENS_SUPABASE_PUBLISHABLE_KEY`

Configure the `github-pages` environment to require approval if supported by your GitHub plan. Pushes and pull requests run verification. Run **Build and deploy FuelLens** manually on `main` to publish the connected app. The public deployment uses the production Supabase project. The workflow builds and tests the app, applies the production base path before asset hashing, creates direct pages for fixed routes, adds the SPA 404 fallback and `.nojekyll`, then deploys the artifact. It does not change the database.

For a local dry run of the production layout:

```bash
dotnet restore FuelLens.csproj
python3 scripts/publish.py --demo --base /fuellens/ --output /tmp/fuellens-pages
python3 scripts/serve-preview.py /tmp/fuellens-pages/wwwroot
```

Open **http://127.0.0.1:4173/fuellens/**. With configured public Supabase settings in the environment, omit `--demo` to build with the production Content Security Policy. Use an empty output directory per build so older assets do not survive a republish. To roll back the frontend, run the publish workflow on the previous known-good source through a reviewed revert or deploy its previously verified static artifact. A running PWA displays a reload prompt when a newer service worker is ready.

## Install the PWA

- **Android:** Open the published URL in Chrome, then choose **Install app** or **Add to Home screen** from the browser menu. Open the app from its icon.
- **iPhone:** Open the URL in Safari, tap **Share → Add to Home Screen**, keep **Open as Web App** enabled if shown, and tap **Add**.
- Open the installed app and sign in with your FuelLens username and password.
- Load the app while online on first use. The installation steps are also available from Settings and the sign-in screen.

## Verification

```bash
dotnet build FuelLens.slnx
dotnet test Tests/FuelLens.Tests.csproj
```

The SQL integration test runs migrations against a disposable PostgreSQL 17 database, with minimal Supabase Auth and Storage contracts. It exercises two users, approval removal, cross-user access and storage, duplicate writes, backdated entries, timestamp conflicts, and recalculation after edit and deletion. Do not point it at a live Supabase database. With a disposable instance and the usual `PG*` connection variables set:

```bash
bash Tests/run-postgres-tests.sh
```

Run the optional browser suite using Playwright and Chromium. It renders desktop, Android-size and iPhone-size layouts, checks installation assets and offline reload, runs real local OCR on synthetic digital odometers, and uses a mocked Supabase endpoint to exercise username registration, password sign-in, token refresh, account approval, oil-change records, and offline synchronization.

```bash
FUELLENS_SUPABASE_URL=https://mock.supabase.co \
FUELLENS_SUPABASE_PUBLISHABLE_KEY=sb_publishable_browser_test \
python3 scripts/publish.py --demo --output /tmp/fuellens-browser-pages
python3 scripts/serve-preview.py /tmp/fuellens-browser-pages/wwwroot
# In a second terminal with Playwright installed:
python3 Tests/browser-smoke.py --chrome /path/to/chromium
```

Browser emulation does not verify physical camera permissions or live authentication and storage in installed iOS and Android PWAs. Complete those checks before onboarding users.

## Operations and limits

- As of 7 December 2026, the Supabase Free plan lists **500 MB database** and **1 GB object storage** per project, with limits on other resources. Free projects may pause after a week of low activity. Check your dashboard and the current plan when setting up DEV and PROD.
- Schedule secure off-site logical backups using the Supabase CLI’s `db dump` with schema and data exports. Store photo backups separately via the Storage API. A database backup holds Storage metadata, not uploaded photo bytes. Verify backups by restoring to an isolated project. Keep credentials and backups out of Git.
- Use History for filtered CSV exports and Settings for a JSON export of the available profile, vehicles, entries and preferences. CSV keeps the report timezone offset and marks cross-day distances.
- Daily reminders require browser permission and an open page. Mobile browsers can suspend timers in the background. FuelLens uses no push service or background alarm. Currency and distance preferences are fixed to INR and kilometres in this version. CNG and electric vehicles support odometer tracking.

### Troubleshooting

| Symptom | What to check |
| --- | --- |
| Registration is unavailable | In the matching Supabase project, allow signups, enable the Email provider and disable Confirm email for FuelLens’s internal account identifiers. |
| Approval screen after sign-in | Confirm the registered user ID and username have an active entry in `approved_accounts` in the matching environment. |
| Blank page after a refresh | Verify the deployed build used `/fuellens/`, has `.nojekyll` and includes the generated route directories and `404.html`. |
| SDK task host fails on Bazzite | Ensure the SDK and runtimes are installed together in the user directory. If running inside an agent sandbox, retry in the user terminal so MSBuild can start its local task-host process. |
| OCR cannot find the reading | Crop around the total reading, improve lighting or enter it manually. Wait for the app shell and OCR resources to download on first use. |
| Entry stays pending | Reconnect, review the error in History and resolve conflicting timestamps or odometer values. Refresh after an edit conflict. |
| Phone opens the older app | Open online and use the in-app update prompt. Wait for pending entries to sync before clearing site data. |

Official guides cover [portable .NET installation](https://learn.microsoft.com/en-us/dotnet/core/install/linux-scripted-manual), [Supabase password authentication](https://supabase.com/docs/guides/auth/passwords), [GitHub Pages](https://docs.github.com/en/pages/getting-started-with-github-pages/configuring-a-publishing-source-for-your-github-pages-site), [Supabase limits](https://supabase.com/pricing), [pausing](https://supabase.com/docs/guides/platform/free-project-pausing) and [backups](https://supabase.com/docs/guides/platform/backups).
