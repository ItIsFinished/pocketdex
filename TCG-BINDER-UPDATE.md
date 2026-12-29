# PocketDex 7.0 — TCG Expansion & Mixed Binder update

## Before installing

This is an incremental patch for the installed PocketDex 6.3 family app. It assumes the v6 multi-binder and v6.1 profile rename SQL migrations are already installed. Sync all phones first and take a database backup if possible. The patch excludes `docs/config.js`, so your existing Supabase URL/key and account credentials are not changed. Old National Dex and custom species binders remain unchanged.

## 1. Run the Supabase migration FIRST

Open your existing PocketDex project → SQL Editor → New query. Paste the entire `supabase/upgrade-v7-tcg-binders.sql` and run it. Select **Run and enable RLS** if prompted; do not disable RLS or expose `pocketdex_private`. The migration is transactional, adds a nullable TCG data field to the existing private binder table, introduces versioned authenticated RPCs, preserves the existing data, and keeps old v6 clients from treating TCG cards as species. Do not rerun older schema/upgrade scripts after it. If SQL returns an error, stop before deploying and save the error text.

Check the migration in a new SQL query (dashboard administrator only):

```sql
select table_name, column_name, data_type
from information_schema.columns
where table_schema='pocketdex_private' and table_name='binders' and column_name='tcg';
select tablename, rowsecurity from pg_tables
where schemaname='pocketdex_private';
select proname from pg_proc join pg_namespace on pg_namespace.oid=pg_proc.pronamespace
where nspname='public' and proname in ('pd_snapshot_v7','pd_create_tcg_binder','pd_set_cards_v7');
```

Expect a `tcg` JSONB column, RLS true on private tables, and three RPC names. These checks do not substitute for permission tests.

## 2. Update GitHub

Download the patch to Downloads. From Windows PowerShell, in your existing local repository:

```powershell
cd "$HOME\Documents\PocketDex\PocketDex-Order"
Expand-Archive -Path "$HOME\Downloads\PocketDex-7.0-TCG-Binders-Patch.zip" -DestinationPath . -Force

git status
git add .
git commit -m "Add TCG expansion and mixed-card binders"
git push
gh run watch
```

Wait for the Actions deployment to succeed. On each phone open the installed app online, close and reopen it to pick up the new cached shell, and sync. Don't delete app storage. Existing remembered sign-in and family permissions are retained. Old clients can still work on their original species binders; update them before trying to see the new TCG binders.

## 3. Create a physical binder

Go to **Binders → Add a binder to my account**, name it, and set rows, columns, and usable page sides (front and back count separately).

- **National Pokédex**: existing fixed species #1–1025 workflow.
- **Mixed TCG cards**: collect individual card printings from any expansion, at any pocket; no artificial 1,025-card completion denominator. Add a card by choosing a set and explicitly loading its list, or manually entering set/code, collector number and name, including offline. For manual entries use a consistent set code and collector number; they do not automatically merge with catalog entries.
- **Specific TCG expansion**: select an English set from the TCGdex directory. Search by name/code (30th Anniversary is an alias for 30th Celebration). Choose **Full set** for all entries supplied by the catalog including secrets and separately numbered subsets in that set, or **Numbered base set only** for numeric labels up to the catalog's official count. Separately listed expansions, promo series and Classic Collection can have their own binders. Choose set order (reserved pockets) or any empty pocket. Page sides may be increased to fit the full list; optionally use estimated minimum pages before creation. The actual downloaded list is authoritative for this app, not the estimate. If data appears incomplete or has numbering gaps, verify the checklist before confirming. The catalog is community-maintained; compare it with the official printed checklist.
- **Pokémon species — any pocket (classic)**: preserves the existing v6 species-based custom workflow.

The first binder from account registration still uses the existing species setup. Use Add a binder to create a TCG binder. To prevent pocket reordering, existing binder type/set/checklist scope/order are not convertible after creation. Rename the binder and adjust pages or duplicate/warning settings via Layout; dimensions are locked while any cards are placed.

For set order, numeric collector labels sort numerically, followed by lettered subsets in natural alphanumeric order. Every downloaded entry occupies one reserved pocket, in checklist order. For regular contiguous numbers starting at 1 this is the printed number's position. For unusual numbering/gaps it is checklist rank, not the raw printed number. The list is frozen at creation so provider updates cannot silently shift pockets. A set can be created with custom placement instead. There is no bulk download of all TCG sets or background fetching of card lists. Only the small directory loads when selecting a set; the selected checklist loads after Create is pressed. For other family members, metadata for created binders is included in their normal authenticated sync. Existing National Dex artwork build is unchanged.

## 4. Collect physical cards

Tap a card in an expansion checklist, or Add a card in mixed mode. Actual printed collector number identifies a card (not its name or National Dex number). Collect a card at its reserved pocket or select a free page/slot using the visual grid. In custom/mixed binders you can leave it unplaced. Track Standard, Holo, Reverse holo, First edition, Stamped/promo, or Other; language; condition; notes. These are manual physical-card annotations, not verified availability for each printing. Additional physical copies require Track multiple copies/variants. In fixed set order, additional copies use pockets after the whole reserved checklist. Expand pages to make room. To remove the primary numbered card, remove its extra copies first. A physical pocket holds one tracked card; a card behind another requires a different pocket or an unplaced note. No bulk relocation or automatic variant/master-set checklist yet.

Warnings (optional) show the exact card ID's existing locations in your own TCG binders, including variant. Separate collector numbers with the same Pokémon name are distinct. The older species warnings still work within legacy species binders. Family group statistics separate distinct species, distinct TCG IDs, and total physical cards. TCG set completion is unique checklist entries, not physical copies; mixed binder progress measures filled pockets. Family browse remains read only unless the master explicitly edits.

## 5. Offline and storage

Created binder checklists, notes and card data are kept in the encrypted family snapshot. Save/edit/move/remove cards while offline; conflicting pockets are rejected on sync and changes remain pending in Settings. Mixed manual entry works offline. Set directory/checklist lookup and new binder creation need internet. Images are low-resolution card scans loaded on demand; tap **Save images offline** to cache the selected binder's available scans (Wi-Fi recommended). Only the selected binder is downloaded in bulk. Browser storage can be evicted; if missing, retry online. Some cards may not have scans. There is a limit of 2,000 checklist identities and 3,000 tracked physical cards per TCG binder, subject to available browser cache/storage. Very large family collections may exceed the existing encrypted browser storage quota; do not clear the app cache to fix this without syncing/backing up. Portable legacy checkmark exports do not export TCG metadata; use your Supabase database backup for all data.

## 6. Test before relying on it

65 automated Node tests passed in development (52 prior tests + 11 TCG model tests + 2 integrated app tests), using mocked servers and data. Live Supabase execution, real TCG API requests in the browser, and iPhone Safari rendering remain unverified in this environment. Live directory/data coverage depends on TCGdex. Run `node --test tools/vault.test.cjs tools/family.test.cjs tools/app.test.cjs tools/tcg.test.cjs` locally or view the deployment Actions output.

Use disposable test accounts (not your daughters' real binders) to verify the real permissions before relying on the app. `tools/verify-live-v7.mjs` reads the same PD_URL, PD_KEY, PD_MASTER_EMAIL/PASSWORD, PD_MEMBER1_EMAIL/PASSWORD, and PD_MEMBER2_EMAIL/PASSWORD environment variables as previous verification scripts. It creates one synthetic test set binder for MEMBER1, checks anonymous denial, sibling read-only access, master writes, replay protection, fixed pockets and old API protection, and removes its test cards. The empty test binder remains (binder deletion is still not supported). Use Node 22+ and your **publishable/anon key**, not a service-role key. Revoke disposable accounts after testing. No live test was run against your account here.

Manual checks: create a full set binder, compare collector numbers/count to the actual set; collect a card, verify reserved page/slot; test extra variant and cross-binder warning; open same binder from another family account and verify read-only; turn on Airplane Mode and edit, reconnect and sync; check all four persistent navigation tabs on your actual phone/tablet.

Catalog: https://tcgdex.dev/rest/sets and https://tcgdex.dev/rest/set — public English catalog, no additional API key. Artwork: https://tcgdex.dev/assets. PocketDex is an unofficial collection tracker.
