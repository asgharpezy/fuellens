# FuelLens development plan

- [x] **1. Initialize.** Inspect Bazzite, Git and .NET. Install .NET 10 in the user directory, initialize local Git and build the standalone Blazor WebAssembly app.
- [x] **2. Design screens.** Build the responsive dashboard, history, fuel and odometer forms, vehicles, settings, login and app information. Verify sample data in desktop and phone-sized browsers.
- [x] **3. Design the database.** Add PostgreSQL migrations, reporting functions, RLS, private Storage policies and two-account tests. Run against PostgreSQL 17 with Supabase Auth and Storage contracts represented locally.
- [x] **4. Integrate authentication.** Implement Google OAuth with Supabase PKCE, account approval and session refresh. Verify the flow against a simulated service.
- [x] **5. Manage records.** Implement vehicle and entry CRUD, archival, default selection, duplicate detection, conflict handling and transactional fuel/odometer writes.
- [x] **6. Scan odometers.** Implement camera and gallery selection, rotation, cropping, image preprocessing, OCR and confirmation. Verify digital, low-light and blurry synthetic odometers in Chromium.
- [x] **7. Report.** Implement calculated summaries, five Chart.js views, filtering, history and CSV/JSON export. Verify report rules with .NET and PostgreSQL tests.
- [x] **8. Work offline.** Cache private snapshot data in IndexedDB. Verify offline shell reload, queued entry persistence, automatic synchronization, token refresh and cache cleanup on sign-out.
- [x] **9. Package the PWA.** Add manifest, icons, service worker, offline access, update prompt and in-app installation steps. Verify the published app under `/fuellens/` locally.
- [x] **10. Prepare delivery.** Write setup and maintenance documentation and add GitHub Actions for tests and approved deployment.

## External checks

- [ ] Configure FuelLens-DEV with Google OAuth and approved Gmail accounts. Apply test migrations and verify actual Auth, REST and signed Storage URLs.
- [ ] Verify installation, camera permissions and Google sign-in on physical Android and iPhone devices.
- [ ] After explicit approval, configure FuelLens-PROD and apply reviewed production migrations.
- [ ] After explicit approval, publish the repository, deploy GitHub Pages and smoke-test the production URL.
