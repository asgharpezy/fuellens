# FuelLens development plan

- [x] **1. Initialize.** Inspect Bazzite, Git and .NET. Install .NET 10 in the user directory, initialize local Git and build the standalone Blazor WebAssembly app.
- [x] **2. Design screens.** Build the responsive dashboard, history, fuel and odometer forms, vehicles, settings, login and app information. Verify sample data in desktop and phone-sized browsers.
- [x] **3. Design the database.** Add PostgreSQL migrations, reporting functions, RLS, private Storage policies and two-account tests. Run against PostgreSQL 17 with Supabase Auth and Storage contracts represented locally.
- [x] **4. Integrate authentication.** Add username registration, password sign-in, account approval and session refresh with Supabase.
- [x] **5. Manage records.** Implement vehicle and entry CRUD, archival, default selection, duplicate detection, conflict handling and transactional fuel and odometer writes. Add separate oil-change records with camera-assisted odometer capture.
- [x] **6. Scan odometers.** Implement camera and gallery selection, rotation, cropping, image preprocessing, OCR and confirmation. Verify digital, low-light and blurry synthetic odometers in Chromium.
- [x] **7. Report.** Implement calculated summaries, five Chart.js views, filtering, history and CSV/JSON export. Verify report rules with .NET and PostgreSQL tests.
- [x] **8. Work offline.** Cache private snapshot data in IndexedDB. Verify offline shell reload, queued entry persistence, automatic synchronization, token refresh and cache cleanup on sign-out.
- [x] **9. Package the PWA.** Add manifest, icons, service worker, offline access, update prompt and in-app installation steps. Verify the published app under `/fuellens/` locally.
- [x] **10. Prepare delivery.** Write setup and maintenance documentation and add GitHub Actions for tests and approved deployment.

## External checks

- [x] Publish the public [GitHub repository](https://github.com/asgharpezy/fuellens) and [GitHub Pages demo](https://asgharpezy.github.io/fuellens/). Verify the live demo in Pixel 7 and iPhone SE browser profiles.
- [x] Verify the Supabase production project is reachable and save its project URL and publishable key in the `github-pages-build` GitHub environment.
- [ ] Configure FuelLens-DEV for username accounts. Apply test migrations and verify actual Auth, REST and signed Storage URLs.
- [ ] Set the production Supabase sign-in provider and signup options for username accounts.
- [ ] With production database access and explicit approval, apply the reviewed migrations and approve the initial registered usernames.
- [ ] Run the GitHub Pages workflow once production Auth and the database are ready. Verify live registration, sign-in and persistent fuel, odometer and oil-change records.
- [ ] Verify installation, camera permissions and sign-in on physical Android and iPhone devices.

## Deployment handoff for 8 December 2026

The live Pages site serves the demo. The Supabase production project reference is `eixmgzdzcldcpyalzbou`. Its project URL and publishable key are configured in the GitHub build environment. A read-only check found the FuelLens `access_profile` RPC missing from the production API schema.

The connected build now uses username and password. Follow the [Supabase setup](README.md#configure-supabase-and-username-accounts) and [account approval example](Database/Seed.sql). Production access and approval to apply migrations are pending.
