# PocketDex 5.1 — Keep me signed in

This is an update for PocketDex 5.0 (National Dex & Custom Binder Edition). It is NOT a new database installation. No changes to Supabase, accounts, collection data, or `docs/config.js` are necessary.

## Apply to an existing GitHub repository

Extract this ZIP directly into the existing local repository root (the folder containing `.git` and `docs`), replacing matching files. Do not extract into another nested folder. It contains only changed source, tests, and documentation. Keep your existing `docs/config.js` unchanged.

PowerShell example (change the first path to your actual repository):

```powershell
Set-Location "$HOME\Documents\PocketDex\PocketDex-Order"
git status --short
Expand-Archive -Path "$HOME\Downloads\PocketDex-5.1-Remember-Me-Patch.zip" -DestinationPath . -Force
git status --short
node --test tools/vault.test.cjs tools/family.test.cjs tools/app.test.cjs
git add docs/app.js docs/family.js docs/index.html docs/sw.js tools/app.test.cjs tools/family.test.cjs README.md REMEMBER-ME.md
git commit -m "Keep family members signed in on trusted devices"
git push
```

The Node tests are optional locally; GitHub Actions also runs them. Check Actions for a successful Pages deployment. If the installed PWA still shows the old version, open it online, allow the service worker update to install, and fully close/reopen it. Do not clear site data: unsynced changes may be lost.

## Use on each iPhone

- Open the installed PocketDex app (not a different browser window). Sign in as a family member and select **Keep me signed in on this device**. New members can also select this during registration. Existing signed-in members can turn it on in Settings while connected to the internet.
- Master sessions deliberately keep their original lock behavior; this change is member-only. Inviting still requires re-entering the master password.
- Closing, backgrounding, and reopening a trusted member's app no longer requires a password. Offline reopening needs a previously cached app and successful sign-in; artwork must be downloaded separately.
- The lock icon, Settings > Lock / sign out, and the account-switch button disable trusted sign-in on that device. Settings > Stop keeping me signed in disables the feature while remaining signed in for the current session.
- A revoked member or expired refresh session may require manual sign-in. Known access denial blocks normal offline reopening; previously cached copies cannot be remotely erased. Browser storage deletion may remove trusted sign-in and any unsynced edits.
- Passwords are not stored. The encrypted family cache remains; an IndexedDB non-extractable CryptoKey enables it to reopen, so the phone passcode is now the practical local access barrier. This does not protect against someone who can use the unlocked phone, malicious same-origin script, or a compromised phone. Do not trust shared devices. The app does not offer Face ID or remotely revoke local cached data. Signing out removes local trusted access, not all server sessions.

## Acceptance checks

1. Sign in as a member with the checkbox selected, wait for sync, close/reopen the installed app online, and verify automatic sign-in.
2. Turn on Airplane Mode after the app and artwork are cached. Reopen and verify the correct binder and read-only sibling access. Make a test change; reconnect and verify it syncs.
3. Tap the lock icon, close/reopen, and verify that a password is required. Verify the master still requires sign-in after closing the app.
4. Test with a temporary member (not a daughter's actual account) if checking revoked access. Confirm normal online restoration is rejected after revocation. Check any remaining offline cache separately.

31 automated tests passed in the Node test harness. Browser IndexedDB persistence is simulated in the app harness; Web Crypto encryption and key cloning are real. Live Supabase, actual iPhone Safari/PWA persistence, service worker behavior on your deployed site, and artwork downloads have not been verified in this environment. No independent security audit.
