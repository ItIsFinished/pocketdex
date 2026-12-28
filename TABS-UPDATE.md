# PocketDex 6.3 - Persistent Glass Navigation

Apply this patch over PocketDex 6.2 (Liquid Glass Edition). **No Supabase migration or configuration change is required.** The patch changes navigation and presentation, not the data model, authentication, permissions, cached artwork, or collection storage keys.

## Install

Download `PocketDex-6.3-Persistent-Glass-Tabs-Patch.zip`, then run from your existing Git repository (adjust the example path as necessary):

```powershell
cd "$HOME\Documents\PocketDex\PocketDex-Order"
Expand-Archive -Path "$HOME\Downloads\PocketDex-6.3-Persistent-Glass-Tabs-Patch.zip" -DestinationPath . -Force
git status
git add .
git commit -m "PocketDex 6.3 persistent glass navigation"
git push
```

Use `gh run watch` or the repository's Actions tab to verify the deployment succeeds. Open PocketDex while online, then close and reopen it to allow the service worker to activate the updated shell. Do not clear site data or delete the installed app: that could remove unsynchronized changes and remembered sign-in information.

## What's changed

- Pokédex, Binders, Pages and Settings are regular non-modal destinations. The floating bottom tab bar is visible and usable on all four while signed in, including when scrolling.
- A single selected glass lens glides between the four tab buttons. There is a subtle press-scale response, icon animation and short screen transition.
- Binders, Pages and Settings use a full-screen app-page layout with bottom safe-area clearance instead of modal sheets.
- Authentication, card-placement and editing forms remain genuine modal dialogs to preserve focused editing. The main navigation returns when the dialog closes. Selecting a binder returns to Pokédex. Pages is disabled until the binder has a layout. Signing out hides the private navigation and collection.
- Reduced-motion preferences disable the new transitions and animations. Existing reduced-transparency and high-contrast support remains.

The visual effect uses CSS gradients, blur and animation, rather than Apple's native Liquid Glass rendering engine.

## Validation

The automated JavaScript suite passes 52 tests, including two new navigation tests. Browser interaction tests using the real app script, HTML and CSS, with a simulated authenticated family and local storage, passed at 320x568, 375x667, 390x844, 430x932, 667x375, 768x1024, 1024x768 and 1366x1024. They checked tab selection, real button hit testing, scrolling, lens alignment, rapid tab switching, modal behavior, reduced motion and sign-out. The authentication transport and encrypted storage were mocked in the browser fixture, with no live Supabase requests. The test fixture used placeholder/missing artwork. Physical iOS Safari and Android device verification is still necessary.

For a quick device check, sign in and tap each bottom tab directly from every other tab, including while scrolled down. Verify that the highlighted glass pill moves to the correct tab, and that you can navigate back after closing a card-placement or profile-editing form. Turn on iOS Reduce Motion and verify that switching tabs remains functional. Then try offline reopening with a previously synchronized collection.

Patch contents: `docs/app.js`, `docs/index.html`, `docs/style.css`, `docs/sw.js`, `tools/app.test.cjs`, and this guide. `docs/config.js` and Supabase scripts are deliberately excluded.
