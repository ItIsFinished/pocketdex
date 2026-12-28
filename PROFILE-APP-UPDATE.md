# PocketDex 6.1 — Profile & App Experience

This patch builds on PocketDex 6.0 Multi-Binder. It preserves the existing Supabase configuration, accounts, remembered sessions, checkmarks, layouts, locations, explicit binder names, and family permissions. A profile rename changes only the display name, not the email, password, role, UUID, or cards. Default binder titles follow the new profile name; explicitly named binders remain unchanged.

## 1. Update Supabase first

Sync all devices and back up the database if possible. In your existing Supabase project, open SQL Editor → New query. Run all of `supabase/upgrade-v6-1-profile-name.sql` as the database owner (`postgres`, the usual SQL Editor role). If asked, keep RLS enabled. This migration installs a single self-only authenticated RPC, `public.pd_rename_profile(new_name text)`. It does not create any new tables, change table policies, or expose `pocketdex_private`. Do not disable RLS or run the full schema on an existing installation. It requires the preceding v6 multi-binder migration; do not skip that migration if you are still on v5.x.

Verify in SQL Editor (read-only):

```sql
select
  has_function_privilege('authenticated', 'public.pd_rename_profile(text)', 'EXECUTE') as authenticated_can_execute,
  has_function_privilege('anon', 'public.pd_rename_profile(text)', 'EXECUTE') as anon_can_execute;
```

Expected: `true`, `false`. This checks grants, not all authorization behavior. Verify by signing into a disposable member account and renaming it. The server obtains the target ID exclusively from the verified JWT (`auth.uid()`), requires an active member, and validates the name. No client-supplied target account ID is accepted.

## 2. Deploy the patch to GitHub

Run these commands in PowerShell from the local repository used for your current installation. Adjust the paths to where you extracted the project and downloaded the patch.

```powershell
cd "$HOME\Documents\PocketDex\PocketDex-Order"
Expand-Archive -Path "$HOME\Downloads\PocketDex-6.1-Profile-App-Patch.zip" -DestinationPath . -Force
git status
git add .
git commit -m "Add profile renaming and responsive app navigation"
git push
gh run watch
```

The patch intentionally excludes `docs/config.js`. Do not overwrite your actual Supabase URL or public key. It also does not include any family credentials or private keys. GitHub Actions rebuilds and deploys the app using the existing workflow.

## 3. Use the updated app

Open PocketDex online, allow the service worker to update, and close/reopen the installed app. If needed, open/reload the published URL while online, then reopen the Home Screen app. Do not clear site storage; this may erase pending offline changes.

- Tap **Settings → Family account → Rename my profile**, or **Binders → Rename my profile**. Enter 1–32 characters and save. An internet connection is required. The rename applies to the signed-in person even if a sibling's binder is selected. Family members will see the new name at their next successful sync. Default binder names follow their profile name; custom binder names remain unchanged. Each member and the master can rename their own profile, not another person's profile.
- Tap **Pokédex** in the bottom bar to return to the checklist, **Binders** to choose a person's binder, **Pages** to browse the current physical binder, or **Settings** to manage the account and selected binder. Page browsing needs a configured binder.
- The new CSS uses fluid grids, compact portrait/landscape layouts, safe-area padding and touch-sized controls. Narrow screens have contained horizontal scrolling for 5- or 6-column pocket grids rather than clipping the whole app. Larger tablet screens show more cards and wider dialogs. Reduced-motion preferences are respected. This is still an installable PWA rather than a compiled native iOS/Android application. No third-party UI library or extra font download is required.
- iPhone/iPad: Safari → Share → Add to Home Screen (enable Open as Web App if shown). Android: Chrome menu → Install app or Add to Home screen, when offered. Offline artwork still needs to be cached from Settings. Existing remembered sign-in behavior and master auto-lock remain in effect.

## 4. Verification

50 Node tests passed, including five new app tests for rename propagation across binders, independent custom binder titles, cached directory updates, own-account targeting when viewing a sibling, invalid/offline rename rejection, migration errors, navigation and master role preservation. The tests use a simulated DOM and backend, not a live Supabase project. CSS parsing and static HTML ID checks passed. Local browser navigation was blocked by the environment's administrator policy; actual visual rendering, touch gestures, iOS/Android keyboards and physical-device installation remain unverified.

After deployment, manually check small phone (320–375 CSS px), typical phone (390–430 CSS px), tablet (768–1024 CSS px), and landscape. Confirm the bottom controls, search, keyboard, dialog close buttons, long names, 6-column pages, and the collected/missing lists remain usable; ensure all 1,025 entries can be reached. Test profile rename and family read-only permissions on two separate devices, then verify remembered sign-in and Airplane Mode again. Rename and new binder creation need internet; existing binder card changes still work offline.
