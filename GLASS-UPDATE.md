# PocketDex 6.2 - Glass interface update

This is a visual-only patch for PocketDex 6.1 (Profile & App Experience). Apply 6.1 and its SQL migration first if you have not already done so. This patch requires **no new Supabase migration**. It does not change your Supabase settings, accounts, passwords, permissions, binder locations, checkmarks, or saved sessions.

## Install

1. Download `PocketDex-6.2-Liquid-Glass-Patch.zip`.
2. Open PowerShell in your existing PocketDex Git repository. Adjust the example path as necessary.

```powershell
cd "$HOME\Documents\PocketDex\PocketDex-Order"
Expand-Archive -Path "$HOME\Downloads\PocketDex-6.2-Liquid-Glass-Patch.zip" -DestinationPath . -Force
git status
git add .
git commit -m "PocketDex 6.2 Liquid Glass interface"
git push
```

If using GitHub CLI, run `gh run list --workflow deploy.yml --limit 5` and `gh run watch` to check deployment. Alternatively, open the repository's Actions tab and verify the Deploy PocketDex workflow succeeds.

Open PocketDex while online, then close and reopen it after the service worker updates. If the older design remains, allow another online launch and reload. Do not erase site data, since that can erase unsynchronized edits or remembered sessions. The shell cache version is updated; the artwork cache and collection storage keys remain unchanged.

## What's changed

- Floating, translucent rounded bottom navigation with a highlighted active tab.
- Pill-shaped search, segmented filters, profile controls and buttons.
- Subtle ambient gradients, glass edges, shadows and a refined progress ring.
- Rounded mobile bottom sheets with a visual grabber (decorative only), frosted modal backdrop, and tablet-sized dialogs.
- Quieter solid collection cards and binder pockets, avoiding a blur filter on every tile.
- Compact phone spacing and existing responsive tablet/landscape behavior.
- Opaque fallback where backdrop-filter is unsupported; reduced transparency and increased contrast where supported by the browser. Existing reduced-motion behavior remains.

The appearance is inspired by Apple Liquid Glass but implemented using ordinary web CSS, not the actual native SwiftUI material. The existing dark/mint color scheme is retained. No external fonts or new network resources are required.

## Validation

The inherited 50 automated JavaScript tests passed. Static Chromium rendering used the actual HTML/CSS with simulated collection and family data, without live authentication or artwork. Layout checks passed at 320x568, 375x667, 390x844, 430x932, 667x375, 768x1024, 1024x768, and 1366x1024, including six dialogs, document width, and navigation touch target size. This is not a real-device Safari/Android compatibility guarantee. Verify the installed PWA on your own phones and tablets, especially safe-area insets, software keyboard behavior, and offline opening.

Patch contents: `docs/style.css`, `docs/index.html`, `docs/manifest.webmanifest`, `docs/sw.js`, and this guide. Configuration and database files are intentionally excluded.
