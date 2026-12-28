# PocketDex 6.1 — Profile & App Experience update

Existing 6.0 installation: follow [PROFILE-APP-UPDATE.md](PROFILE-APP-UPDATE.md). Run `supabase/upgrade-v6-1-profile-name.sql` once, then deploy the application patch. A new installation can use the updated complete `supabase/schema.sql` followed by the normal master bootstrap.

Every member (including master) can rename their own display name under Settings → Family account → Rename my profile. The change requires internet and updates all their binder group labels on synchronization. Explicit binder names remain unchanged; the default title follows the profile name. Other users cannot change a profile name through this feature. The display name is not the account's login email or ID.

The redesigned standalone PWA has bottom navigation, responsive cards and dialogs, safe-area spacing, and larger touch controls. It uses the existing dark palette. Browser rendering and physical device testing are not verified in the development environment.

---

# PocketDex 6.0 — Multi-Binder Family Edition

An installable iPhone National Pokédex checklist, #0001–#1025, with optional additional physical copies in custom binders. GitHub Pages serves the public application; a dedicated Supabase project stores private family data (including page/slot locations) and authenticates accounts. There is no server to keep running at home. The source and Pokémon artwork may be publicly visible; family names, checkmarks, and passwords are not published with the site. Supabase's Auth handles password hashing and account tokens. Each phone keeps an AES-256-GCM-encrypted cache using a password-derived key (PBKDF2-SHA-256, 600,000 iterations). The app never puts account passwords into GitHub or local storage. A local account selector remembers names and email addresses on that device. Optional trusted-device sign-in for family members stores a non-extractable cache key in IndexedDB, allowing the encrypted cache and refresh token to reopen without entering a password. The master account is not eligible.

## Existing PocketDex 5.x installation

Follow [MULTI-BINDER-UPDATE.md](MULTI-BINDER-UPDATE.md) to upgrade without replacing your Supabase project, accounts or configuration. The v6 migration includes renaming and multiple binders. Fresh installations use the complete `supabase/schema.sql`.

## Family rules

| Action | Master | Family member | Unauthenticated visitor |
|---|---|---|---|
| See all active family profiles, checkmarks and binder locations | Yes | Yes | No |
| Change own checkmarks, binder layout and positions | Yes | Yes | No |
| Edit another binder | Yes, explicit pencil button | No | No |
| Create invitations / authorize profiles | Yes, re-enter password | No | No |
| Revoke member access | Yes | No | No |
| Open cached profiles offline after first online sign-in | Yes | Yes | No |

A daughter's own password unlocks her collection and allows **read-only** access to other active family profiles. She never needs her sister's password. Selecting another profile does not change the signed-in account. The master can choose a binder in read-only mode or tap its pencil button to deliberately edit as master. All online permission checks run on the server, not just in the UI. The database is a single-family project, not a multi-tenant public service.

## What's new in v5: choose official Pokédex order or custom placement

During registration, choose your password, rows (1–6), columns (1–6), and usable page sides (1–2,000). Then choose **Use official Pokédex number order?** The default suggestion for a new profile is 3 × 3 × 120 page sides, with official order selected. Each usable side is one page: count a double-sided sheet as two pages. Pockets are numbered left to right, then top to bottom:

```
  1  2  3
  4  5  6
  7  8  9
```

### Official Pokédex order

Every Pokémon has one fixed pocket, calculated using its official National Dex number. `page = floor((dex - 1) / (rows * columns)) + 1`; `slot = ((dex - 1) % (rows * columns)) + 1`. In a 3 × 3 binder, #0003 Venusaur is page 1 slot 3, #0025 Pikachu is page 3 slot 7, and #1025 Pecharunt is page 114 slot 8. The full Dex needs 114 page sides with nine pockets per side.

- Search for a Pokémon, tap it, verify its automatically calculated page/slot, and tap **Mark collected in assigned pocket**. The page and slot cannot be changed. Missing Pokémon leave reserved pockets in the digital binder. Already-collected Pokémon show their location and cannot be added twice.
- A binder can start smaller than 1,025 pockets, but the app shows the minimum page count, and a Pokémon outside the current binder cannot be collected until the binder is expanded. There are no unplaced cards in this mode.

### Custom placement

Choose **No — place cards anywhere**. Two independent options appear: **Track multiple cards of the same Pokémon** (default off) and **Warn me when a Pokémon is already collected** (default on). You can change these options under Layout later.

- Search and tap a Pokémon; choose any free page/slot. A first-free-pocket shortcut is available. An initial card can be marked collected without a location and placed later. Each additional copy must have its own valid pocket.
- When warnings are on, opening an already collected Pokémon shows its count and every recorded page/slot, or indicates that the initial card is unplaced. With duplicate tracking enabled, tap **Add another copy** to record a separate physical card. If the warning is off, the copy list and location details are still available without the warning banner.
- Tap **Move / remove** next to an extra copy to change its pocket or remove it. The first card can be moved or unassigned. Removing the first tracked card or disabling duplicate tracking is blocked while extra copies exist, to avoid accidentally deleting them. Remove the extras first if you intend to remove the species or turn off duplicates. Undo is available for the initial card, not extra-copy edits.
- Species progress is still out of 1,025; collecting three Pikachu increases the physical card count, but Pikachu counts only once in species progress. One pocket can hold one tracked card; stacked cards in a single pocket are not supported. Each account can own multiple binders, each with its own layout.

### Shared physical binder features

- **Pages** browses real pocket arrangement; tap an occupied pocket (or reserved missing pocket in ordered mode) to find the Pokémon in the Dex. In grid/list views, the card shows its first location and copy count. In read-only mode, tap a species to view every recorded location. Use **Unplaced** or **Binder location** sort in custom mode.
- A master may explicitly edit another binder; other family members can browse all locations but never modify them. The server enforces permission, mode, bounds, and unique pockets across both the first-card and extra-copy tables, with account and binder row locks for concurrent writes.
- Rows and columns cannot change while any cards have positions. Increase page count at any time, or shrink only if no occupied page would be removed. Switching from custom to ordered requires all existing located cards to already match the official order, no extra copies, and enough capacity for existing species. Existing unplaced checkmarks will be automatically assigned official pockets; verify the physical cards match. Switch to custom first if you need to clear locations or reorganize.
- Offline changes remain encrypted and queued. A collision with another device is rejected rather than overwriting a card. Review Settings → Pending offline changes, discard the conflicting operation and select a free pocket. Already-collected warnings while offline use the last synced data plus pending local edits; they cannot know about unsynced changes on another phone.
- The portable encrypted V2 backup contains species checkmarks only, **not** duplicate counts, locations, or binder settings. Sync and separately back up your Supabase database for a full binder backup. Do not rely on checkmark exports alone for these details.

### Upgrade an existing installation without recreating the database

1. Sync every device until zero pending changes. Back up the existing Supabase database and export checkmark backups where possible. Do not clear device storage.
2. Already running v4? Run the full `supabase/upgrade-v5-order.sql` **once** in the existing project's SQL Editor. For v3, first run `supabase/upgrade-v4-binder.sql`, then `supabase/upgrade-v5-order.sql`. Both migration scripts are separately transactional. Do not rerun `schema.sql` or bootstrap on an existing project.
3. The v5 upgrade preserves users, checkmarks, invitations, and existing physical locations. Existing configured v4 binders remain Custom placement with duplicate tracking off and warnings on. Open Layout to change these choices. Unconfigured profiles are offered official order at setup. No physical locations are silently moved during migration.
4. After any required v4/v5 migrations, run `supabase/upgrade-v6-multiple-binders.sql` in SQL Editor (includes v5.2 rename support). Copy the new package into the existing GitHub repo, retaining `.git` and your configured `docs/config.js` (save a copy first). Include the hidden `.github` folder. Commit and push. Keep the same GitHub Pages URL and Supabase project; the existing encrypted device cache is retained.
5. When deployment finishes, close/reopen on every phone, sign in online and verify the new layout options. The v5 app requires the v5 database on online sign-in. An older cached app cannot display duplicate copies and should not be used after upgrading. Do not clear caches with unsynced changes.

Fresh installation (or v1/v2 without Supabase): follow the setup below. `schema.sql` includes all migrations through v6; **do not run separate upgrades**.

## 1. Create your Supabase project and master account

1. Open https://supabase.com/dashboard and make a **new, dedicated project** for PocketDex. The free plan may be adequate for a small family; see https://supabase.com/pricing for current limits, pausing and charges. Save the database password privately. Do not share dashboard access with your daughters.
2. In **Authentication → Users**, use **Add user → Create new user** (the UI labels can vary). Enter your own email and a unique strong password. This is the **master password**; it is not the database password, GitHub password, or Supabase API key. Auto-confirm this master email if the dashboard offers the option. Copy the Auth user's UUID from the Users table. **Create this one user BEFORE running the schema.** Do not create other Auth users yet.
3. Open **SQL Editor → New query**, paste the entire contents of `supabase/schema.sql`, and click Run. This creates the private tables, binder constraints, tightly scoped RPCs, and an invitation-only signup trigger. Run this script only once in a fresh project. It uses transactions for the initial setup and migrations. It intentionally blocks all further Auth user inserts without a valid master invitation; do not use an existing project that hosts unrelated apps.
4. Open `supabase/bootstrap-master.sql`, replace `REPLACE_WITH_MASTER_USER_UUID` with your actual Auth UUID, and optionally change `Dad` to your preferred display name. Run this edited statement in SQL Editor. The unique index permits exactly one master. No passwords belong in SQL or in the repository.
5. In the authentication settings, leave **email/password enabled**, **Allow new users to sign up enabled** (the database trigger restricts who can actually enroll), and disable anonymous sign-ins, phone sign-ins, OAuth providers and manual linking for this dedicated app. Set the minimum password length to at least 10 characters. Ideally keep **Confirm email enabled** and configure custom SMTP so your daughters can verify email addresses. Supabase's built-in mail service may only send to organization members. For a small family-only setup without SMTP, you may disable Confirm email: only holders of valid master-authorized, email-bound invitations can create accounts, but the email address will not be independently verified. Use addresses controlled by each family member or by a parent; do not use someone else's email address. No automatic password reset screen is provided in this version. Configure email recovery or manage recovery through the Auth dashboard as appropriate. The master should use a unique strong password and secure the Supabase and GitHub accounts with MFA.
6. In **Authentication → URL Configuration**, set Site URL to `https://YOUR-GITHUB-USERNAME.github.io/pocketdex/` and allow that exact URL as a redirect if using email confirmation. Confirmations can open Safari; return to the installed PocketDex and sign in after confirming.
7. Make sure **Data API** exposes `public` (normally default). **Do not expose `pocketdex_private`**, and do not grant anonymous/authenticated users access to its tables. The four public functions check the authenticated UID and membership each call. The schema pins search paths and revokes default function grants.

## 2. Set up GitHub Pages

1. Download/extract the PocketDex Order ZIP. Open `docs/config.js` in a text editor.
2. In Supabase, open the project's Connect dialog or Settings → API Keys. Copy the **Project URL** (the `https://...supabase.co` address) and **publishable** key (`sb_publishable_...`). Paste those two values between the quotes in `docs/config.js`. A publishable key is deliberately public. **Never use the secret, service_role key, database password, or master password in GitHub.** The client also rejects obvious secret/service-role keys.
3. Create a GitHub repository named `pocketdex` at https://github.com/new (public for free Pages). Do not initialize it with a README if you will use these commands. Open PowerShell inside the extracted `PocketDex-Order` folder. If starting fresh:

```powershell
git init -b main
git add .
git commit -m "PocketDex family binder edition"
git remote add origin https://github.com/YOUR-GITHUB-USERNAME/pocketdex.git
git push -u origin main
```

If updating an existing repo, copy all of this package's files over the repo (including `.github` and `docs`), preserving `.git`, and run `git add .`, `git commit -m "Add numbered and custom binder modes"`, `git push`. Export earlier backups before upgrading. Do not overwrite an existing configured `docs/config.js` with the placeholder on later updates.

4. GitHub repository **Settings → Pages → Build and deployment → Source → GitHub Actions**. Open **Actions → Deploy PocketDex → Run workflow** if it did not start automatically. The included workflow downloads and validates the full National Dex dataset, optimizes 1,025 images, stamps the offline worker, runs the automated JavaScript tests, then deploys `docs`. It may take several minutes. If a download fails, rerun the workflow; no partial site is deployed.
5. Open `https://YOUR-GITHUB-USERNAME.github.io/pocketdex/`. If it reports that the backend is not configured, check `docs/config.js` and deployment. Use the HTTPS Pages URL, not a downloaded file. A cached old app can need closing/reopening after the new service worker activates; don't clear old data until its backup is saved. GitHub Pages is the app host, not the account database.

## 3. Install on each iPhone

1. Open the Pages URL in Safari. Tap Share → **Add to Home Screen**, enable **Open as Web App** if offered, then Add.
2. Open PocketDex from the new icon. Master: sign in with the email and password created in the Supabase dashboard. Choose rows, columns, usable page sides, official Pokédex order or custom placement, and any custom duplicate options before collecting.
3. Tap Settings → Download all artwork on Wi-Fi. The full checklist is cached by the offline worker. Downloading all images once permits illustrated offline browsing. Test in Airplane Mode.

## 4. Add your daughters

There are two ways to authorize each new profile. A working internet connection is required for registration.

**Recommended: one-time invitation from your own phone**

1. Sign in to PocketDex as master. Tap the profile selector → **Authorize new profile**.
2. Enter the daughter's email, re-enter the master password and generate the code. It works once, for that email address, for 30 minutes. Generating a replacement invalidates the previous code for that email. Share the code privately.
3. On her phone, open the installed PocketDex and tap **Create family profile**. She enters a nickname, the authorized email, her new password (at least 10 characters, maximum 72 UTF-8 bytes), confirms it, chooses binder dimensions and order/duplicate options, and pastes the invitation code. If confirmation is enabled, she must verify her email before signing in.
4. Repeat for the second daughter. She can now sign in on any device using her own email and password.

**Alternatively: authorize directly on her phone**

In **Create family profile**, leave Invitation code blank. Have the daughter enter her name, email, chosen password and binder options; then you privately enter your master email and password in the master authorization section. Tap Create profile. The app signs in temporarily as master to issue the invitation and consumes it during signup. It does not save a master login or master offline cache on her phone. Decline any Safari/Apple Passwords prompt to save your master credentials on a daughter's device. The invitation method from your own phone is safer for keeping your master password private.

If signup says `Database error saving new user`, a code may be expired, reused, invalid, tied to another email, or the SQL setup is incomplete. Generate a fresh invite after checking the email and database setup. An unsuccessful signup is rolled back. If the account was created but the app failed to log in, try Sign in rather than registering again. If email confirmation is enabled, verify the address first. Never give your master password to another collector.

## 5. Browse and sync

- Each family member signs in with their own email/password. A first sign-in needs internet. The phone remembers which accounts have previously signed in, not their passwords. Members can opt in to **Keep me signed in on this device** at sign-in or profile creation, or turn it on in Settings while online. Do this inside the installed iPhone app, not just Safari.
- The profile selector groups all active family binders by owner. Expand a person to choose a binder. Your own binders are editable; another family member’s binders are read only. Use **+ Add a binder to my account** while online to create another independently named binder. Checkmarks remain visible, search and filters work, and no checkmark changes are accepted. To sign in as another person, lock/switch account and enter their password. Master can edit another binder only by deliberately tapping the pencil.
- Search by number or name, filter by generation/collected/missing, change layout, tap to collect and assign a pocket, undo, check generation progress and find the next missing Pokémon. All 1,025 species are available.
- Online sync is attempted shortly after edits, on reconnect, when reopening, every ~30 seconds while unlocked, and when tapping **Sync now**. Check the last synced status. A sister's recent changes may take until the next sync to appear. Do not assume a change is uploaded until the pending count reaches zero. The app's cloud state is the shared source of truth.
- While offline, sign in with your cached password or reopen a trusted-device session. Your last-synced family snapshot is encrypted at rest. Checkmarks, positions and layout changes in editable binders are saved locally as pending operations. The app uploads ordered individual operations on reconnect; it does not replace entire collections. If two authorized devices change the same Pokémon while offline, the last synchronized write wins unless a location or layout constraint rejects it. Conflicting pocket assignments are retained for review, not silently overwritten. If permissions change, rejected pending changes are retained until reviewed/discarded in Settings.
- Offline use is not possible on a never-signed-in device. New profiles, invitations and additional binder creation require internet. Cached read-only data is a snapshot, not live. Storage can be purged by iOS, and unsynced changes could be lost. Do not clear browser/app data until pending changes have synced or you have an encrypted backup.
- Master and untrusted member sessions lock after five minutes idle, one minute in background, closing/reloading, or manual lock. Trusted members stay signed in across backgrounding and relaunches, including offline, until they manually lock/sign out, turn off the setting, lose local storage, or the server rejects the session. Online restoration refreshes the session and checks live family membership before opening the cached collection; offline access uses the last known snapshot. An expired session may require manual sign-in. On reconnect, known access denial disables automatic access. The saved key is usable by the app on the device; this is not protection against a person with access to the unlocked phone or malicious same-origin scripts. Use only on a personal passcode-protected phone. Settings → Stop keeping me signed in restores ordinary lock timers. The lock icon, Lock / sign out, or switch account forgets the local trusted-device key without deleting pending collection changes. This is local sign-out, not global Supabase session revocation. Each account's cache includes the encrypted family snapshot and encrypted refresh token; passwords are never persisted. The visible account selector stores the local account's name/email. Server passwords are handled by Supabase Auth; the database is not end-to-end encrypted (the project owner can access cloud data). Offline copies cannot be remotely erased. A known online access denial blocks offline login in the normal app, but previously downloaded copies can still exist.
- Master can revoke a family member using the revoke button in that account group; this affects all of their binders. This disables future authorized cloud access without deleting their stored checklist. Re-enabling a member is a privileged database-owner operation (after confirming their identity): in SQL Editor, `update pocketdex_private.members set active=true where id='REAL_MEMBER_UUID' and role='member';`. Do not expose SQL editor credentials to anyone. Revocation cannot wipe offline data previously cached on another phone.

## 6. Backups and upgrading older versions

Before replacing V1/V2, export encrypted backups from each old profile. The Family Edition does not silently migrate local collections into accounts with matching names. Sign in to the intended account and use Settings → Import older collection or Use older local data. Select the intended older profile, provide its original password if encrypted, and confirm. The selected old checkmarks are merged into the selected binder you own only; existing checked entries are not removed. Then sync. Your old local storage is untouched. If importing an unencrypted V1 backup, confirm it is your own file. Anyone with a valid backup and its password can merge its checkmarks into their own binder, not someone else's.

Settings → Export my encrypted checkmark backup creates a V2-compatible encrypted JSON snapshot of your own checkmarks, including locally pending changes, with a backup password you choose. It does not contain binder layout, duplicate copies or locations. The synced database and encrypted local cache contain binder data. Save it to Files or iCloud Drive. For family-wide backup, export separately per binder; the Supabase database also stores synced progress. Supabase database backups and recovery availability depend on plan. Keep your backup password safe.

Changing an Auth password through the dashboard or email recovery can invalidate the old cached password. **This version does not include an in-app password-change or cache-rekey workflow.** First sync all pending changes and export a backup, then perform the Auth password change, remove/reset the installed site's local data on the affected devices if required, and sign in with the new password. Old offline caches are not automatically erased by a remote password change. If an old cache cannot be unlocked, do not delete it unless you understand that any unsynced changes may be lost. Cloud-synced checkmarks remain available after a successful sign-in. Save your passwords securely.

## 7. Verification before using real profiles

### Included automated tests

```powershell
node --test tools/vault.test.cjs tools/family.test.cjs tools/app.test.cjs
```

The 50 automated tests cover real JavaScript encryption, cached password rejection/tampering, per-binder permissions, multi-binder summary and creation, renaming and client permission logic, REST request construction, mocked cross-device sync, offline changes, master authorization UI, legacy vault behavior, row-major pocket positions, bounds, duplicate-slot prevention, layout safety, migration defaults, fixed National Dex pockets, duplicate tracking and warnings, separate copy moves/removals, read-only copy locations, offline conflicts, trusted-device restoration, sign-out, member-only access, expired/revoked sessions, and non-extractable key cloning. The DOM harness and server are mocked; these tests are NOT proof that live SQL/Auth configuration is correct. The SQL has not been run on a live Supabase project in this development environment. Actual iPhone installation, image downloads, email delivery, and live integration have not been verified. No independent security audit was performed.

### Live permission verification (recommended)

For v6-specific multi-binder checks, use `tools/verify-live-v6.mjs` with the same environment variables below and **two disposable test accounts**. It creates two additional binders on member 1, verifies separate ownership, card placement and master access, removes test cards and leaves the two empty binders. Never run it on real family members.

After setup, create two **fresh, completely empty test member accounts** through the app with configured binders. Run `tools/verify-live.mjs` with Node 20+ using environment variables (never commit credentials). It checks anonymous access, sibling permissions, master edits, official-order enforcement, duplicate-copy rules, cross-table pocket collisions, and operation replay. It temporarily changes the test layouts and adds test cards, then removes them and restores the original layouts. Use test accounts only, with no concurrent edits. Do not put actual secrets into a checked-in script or share a shell history containing credentials.

```powershell
$env:PD_URL = 'https://YOUR_PROJECT_REF.supabase.co'
$env:PD_KEY = 'sb_publishable_YOUR_KEY'
$env:PD_MASTER_EMAIL = 'YOUR_MASTER_EMAIL'
$env:PD_MEMBER1_EMAIL = 'YOUR_TEST_MEMBER1_EMAIL'
$env:PD_MEMBER2_EMAIL = 'YOUR_TEST_MEMBER2_EMAIL'
$env:PD_MASTER_PASSWORD = Read-Host 'Master password' -MaskInput
$env:PD_MEMBER1_PASSWORD = Read-Host 'Member 1 password' -MaskInput
$env:PD_MEMBER2_PASSWORD = Read-Host 'Member 2 password' -MaskInput
node tools/verify-live.mjs
Remove-Item Env:PD_MASTER_PASSWORD, Env:PD_MEMBER1_PASSWORD, Env:PD_MEMBER2_PASSWORD
```

`Read-Host -MaskInput` requires PowerShell 7.2+. Use PowerShell 7.2 or later; don't type passwords directly into command history. The verification script is an additional test, not a security audit. After testing, revoke the test profiles in the master UI or delete the test Auth users via the dashboard. Deleting Auth users cascades to their test checkmarks; don't delete the master or real profiles.

Also manually verify:

1. A private Safari window or another phone cannot see any collection without an account. Try creating a profile without the master or an invitation; enrollment must fail. Try the same code twice and an email different from the authorized one; both must fail.
2. Daughter 1 can select Daughter 2 and view progress but cannot change her checkmarks. Daughter 2 sees changes after her next sync. The master can view both and edit explicitly. Verify wrong passwords fail. Confirm row 1 column 3 is slot 3 in a 3 × 3 page, official #0025 maps to page 3 slot 7, custom occupied pockets are disabled, warning settings behave as expected, extra copies share only the species checkmark, and a read-only sibling can see all locations without opening the layout or placement editor.
3. On one installed phone, sign in and sync, download images, then turn on Airplane Mode. Close/reopen the app and unlock with the correct password (or verify automatic reopening if a member has opted into trusted-device sign-in). Verify images, sibling read-only access, and that an own page/slot assignment queues. Reconnect, wait for zero pending, and verify the other phone sees the change. If a permission test fails, stop using the public deployment until the configuration is corrected.

## Sources / credits

- Supabase project keys and REST API: https://supabase.com/docs/guides/getting-started/api-keys and https://supabase.com/docs/guides/api/creating-routes
- Supabase database function security: https://supabase.com/docs/guides/database/functions
- Auth configuration: https://supabase.com/docs/guides/auth/general-configuration
- Pokémon names/artwork: PokéAPI https://github.com/PokeAPI/pokeapi and https://github.com/PokeAPI/sprites. Pokémon and related imagery are property of their respective owners. This is an unofficial personal collection tracker, not affiliated with Pokémon.
