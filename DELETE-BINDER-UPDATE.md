# PocketDex 7.1 — Secure binder deletion

**Prerequisite:** PocketDex 7.0 TCG Binders, including its Supabase migration. This is an incremental patch, not a fresh installation. It does not replace `docs/config.js`, existing artwork, accounts, passwords, or existing collections.

## Installation

1. Sync all family devices while online. Review pending changes in Settings. Back up your database if possible; in-app legacy checkmark exports are not full binder backups.
2. In the existing Supabase project, open SQL Editor → New query. Paste and run `supabase/upgrade-v7-1-delete-binders.sql`. Select **Run and enable RLS** if prompted. The migration itself enables RLS on the new private tombstone table, revokes direct access and restricts the public RPCs to authenticated users. Do not expose `pocketdex_private` in Data API settings.
3. Extract the ZIP over the root of the existing repository (the directory containing `docs`, `supabase`, `tools`). From PowerShell:

   ```powershell
   cd "$HOME\Documents\PocketDex\PocketDex-Order"
   Expand-Archive -Path "$HOME\Downloads\PocketDex-7.1-Delete-Binders-Patch.zip" -DestinationPath . -Force
   git add .
   git commit -m "PocketDex 7.1 secure binder deletion"
   git push
   gh run watch
   ```

4. After GitHub deploys, open PocketDex online, close/reopen it and sync on **all family devices before deleting any binder**, especially the original binder. Earlier versions assumed that every account had a binder with the same UUID as its account; deleting an original binder can make old clients reject snapshots until updated. There is no need to clear storage or reinstall.

## Using deletion

Select the binder, then Settings → Danger zone → Delete selected binder. The dialog shows the current binder name, owner and number of physical cards. Type the exact displayed name, including capitalization, spaces and punctuation. The destructive button stays disabled until the name matches. Cancel before submitting to leave the binder unchanged.

- Owners can delete their own binders. The master can delete a family binder after explicitly entering its edit mode in the picker. Read-only family views cannot delete anything.
- The server independently validates active membership, ownership/master role, exact name and last-binder protection. Exact-name confirmation is an accident-prevention mechanism, not a replacement for account authentication. No password or secret is stored or sent in the deletion call; the signed-in user's access token authenticates it.
- All binder types are supported, including the original binder, as long as another binder remains for that account. The last binder cannot be deleted; create a replacement first if needed.
- Deletion is permanent within the app. It removes the selected binder row, its species checkmarks, card copies, locations, and TCG checklist/cards/notes; other binders and account data remain intact. It does not remove the physical cards from your real binder. There is no Undo.
- Internet is required. Deletion is never queued offline. The client blocks deletion while that binder has unsynced local changes; sync or review them first. After success, the app refreshes the family snapshot and returns to the binder picker. Other devices lose the deleted binder on their next successful sync. Offline devices can still display cached data until they reconnect; the app cannot remotely wipe disconnected caches.
- Offline edits made elsewhere against a deleted binder cannot resurrect it; pending changes are surfaced as unavailable/permission conflicts for manual discard. Tombstones block delayed creation requests from reusing a deleted UUID. Public artwork cache entries may remain on phones because they are shared with other binders.
- If the network fails after a deletion request is sent, reconnect and sync to verify the actual result. Do not assume a failed response means the database transaction failed. Closing the app after submitting cannot guarantee cancellation.

## Check after deployment

Use a disposable test binder, not a real collection. Check that incorrect case, leading/trailing spaces and wrong names cannot enable deletion; cancel preserves data; sibling read-only settings hide deletion; a valid name deletes only the selected binder; the last binder remains protected; the other phone's synced picker removes the deleted binder; and profile renaming/sign-in still work if a test account deletes its original binder while retaining a replacement.

Run local tests with Node 22:

```powershell
node --test tools/vault.test.cjs tools/family.test.cjs tools/app.test.cjs tools/tcg.test.cjs
```

Optional live server test (use **disposable member accounts** only; it creates and deletes synthetic binders): `node tools/verify-live-v71.mjs`. Provide `PD_URL`, `PD_KEY` (publishable/anon only), `PD_MASTER_EMAIL`, `PD_MASTER_PASSWORD`, `PD_MEMBER1_EMAIL`, `PD_MEMBER1_PASSWORD`, `PD_MEMBER2_EMAIL`, `PD_MEMBER2_PASSWORD` in environment variables; do not commit these credentials. The script exercises actual authorization, name confirmation, deletion and stale-ID rejection. Never run it against accounts you cannot risk modifying. Existing primary binders are not intentionally deleted by the script.

The automated DOM tests simulate Supabase and are not a live SQL execution or an independent security audit. Physical iPhone/iPad behavior and the live migration need verification.
