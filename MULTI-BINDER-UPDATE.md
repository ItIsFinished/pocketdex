# PocketDex 6.0 — rename and multiple binders

This update includes the 5.1 trusted-device sign-in feature and the binder rename feature. It works directly with an existing PocketDex 5.0, 5.1 or 5.2 Supabase database. Do not create a new project, recreate your accounts or clear iPhone app data.

## Install the update on your existing site

1. On each phone, connect to the internet, tap Sync now and verify zero pending changes. Save checkmark backups and a full database backup if available. Portable checkmark backups do not include locations or duplicate copies.
2. In your existing Supabase project, open SQL Editor > New query. Paste the entire `supabase/upgrade-v6-multiple-binders.sql` file and click Run. It includes the rename migration, so you do NOT need to run the 5.2 rename script separately. It is a single transaction and retains the original binder UUID for every existing account, all checkmarks, locations, copies and pending operation IDs. Verify success before deploying the app. Do not run `schema.sql` against an existing database.
3. Extract the update ZIP into your existing local Git repository. It contains changed files only and deliberately excludes `docs/config.js` and `.git`. In PowerShell (adjust the path if needed):

```powershell
cd "$HOME\Documents\PocketDex\PocketDex-Order"
Expand-Archive -Path "$HOME\Downloads\PocketDex-6.0-Multi-Binder-Patch.zip" -DestinationPath . -Force
git status
git add .
git commit -m "Add named multiple binders per account"
git push
```

4. Watch GitHub Actions > Deploy PocketDex. After it succeeds, connect your phone to the internet, close and reopen the installed app, and sync. If the new controls do not appear, close/reopen again after the service worker has updated. Do not clear site data. A cached older app can still see the original binder, but cannot see additional binders until it updates.

## Use multiple binders

- Tap **Switch binders** on the collection screen (or the profile selector at the top). Each person is shown as an expandable account group, with binder count, unique Pokémon across all binders, and total tracked physical cards. Expand a person to see their named binders, with individual counts, occupied pockets, page count, dimensions and ordering mode.
- Tap **+ Add a binder to my account**. Give it a name, set its dimensions and collection mode, and create it. It is owned by your existing account; no invitation, additional password or email is needed. Each binder starts empty. Up to 100 binders per account are allowed by the server; the practical number depends on device storage and sync size.
- To change a name, select your binder, then Settings > Binder name > Rename binder (also available from Layout). Reset to the default name if needed. The account name, cards and locations do not change.
- Each binder has its own pockets, layout, official/custom ordering, duplicate settings and progress. The same species can exist independently in several binders. When duplicate warnings are enabled, the app shows locations in other binders owned by the same person as well. Global unique counts deduplicate species; physical card counts include all copies.
- Other authenticated family members can browse all of your binders in read-only mode. The master can explicitly edit any binder with the pencil. Revocation applies to a person's entire account, not a single binder.
- Internet is required to create a new binder. Previously synced binders can still be viewed, renamed and edited offline, and edits sync when internet returns. The last selected owned binder is remembered on the device. Existing Keep me signed in behavior is retained; the master still locks automatically.
- Portable checkmark exports/imports now target the selected binder you own, not the original binder automatically. They still exclude binder layout, names of other binders, positions and duplicate copies. Use the database for a complete backup.
- Binder deletion and moving cards directly between binders are not included. Removing a card in one binder does not remove a copy from another.

## Verification

Run `node --test tools/vault.test.cjs tools/family.test.cjs tools/app.test.cjs` (Node 22 recommended). 45 local automated tests passed, including multi-binder creation, independent positions, grouped summaries, rename, offline edits, trusted reopening, read-only access and creation retry. The client tests use a simulated DOM and backend. Live Supabase SQL migration, permissions and iPhone browser behavior remain unverified. No independent security audit was performed.

For live checks, use `tools/verify-live-v6.mjs` with two disposable, empty test accounts and the master credentials; see the README environment variables. This creates two additional test binders on the first test account and removes test cards, but retains the empty test binders. Do not use your family's real accounts as test members.

Manual checks: confirm original collections remain intact; create two different binders under a test member; put the same Pokémon in different pockets in each; rename one; sign in on another phone as a different family member and confirm both binders appear, with editing unavailable; test offline reopen and sync.
