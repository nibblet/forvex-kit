# forVEX app-site frame

The shared header, family strip and footer for the app marketing sites (train, build, scan and
deal.forvex.app). This folder is the reference. Each site ports it into its own stack (Next.js,
React or static HTML), so nothing here loads at runtime. When the frame changes, it changes here
first, then each team ports the change.

Approved spec, with the reasons and each site's punch list:
[forVEX app sites: shared header, footer and style spec](https://claude.ai/artifact/4Gqc6ueMqUEUavznVUdaN7)
(Paul, 2026-12-03).

| File | What |
|---|---|
| `frame.html` | The markup, filled in as Scan's page. Comments mark what changes per app |
| `frame.css` | Tokens and styles. Colours are the ForvexCore dark tokens ([docs/DESIGN_SYSTEM.md](../../docs/DESIGN_SYSTEM.md)) |
| `frame.js` | The Apps menu: opens on the button, closes on a click outside, Escape, a link, or scroll |

Open `frame.html` in a browser to see it. The icon and badge paths are placeholders for the
site's own `/assets`, and Anton and Inter come from the site (self-hosted or `next/font`), so
the reference shows fallback fonts on its own.

## Rules every site keeps

- **Order:** Train, Deal, Build, Scan, everywhere. Edge and Run never appear.
- **Lockup:** the app's own App Store icon (28px, 7px radius), then "for" white, **VEX** orange,
  and the app name in text-secondary. It goes to the top of the app's own page.
- **Header:** sticky, 64px. Up to 3 section links from 1024px up, then **Pricing** (from 640px up,
  every site, always that word, to the page's `#pricing`), then Apps, then the App Store badge,
  which stays visible at every width. Sign in only on Build.
- **Pricing section:** every page has one, `id="pricing"`, last before the family strip. Free
  first, then each paid plan with its monthly price and its yearly price. The prices are the
  App Store prices, word for word; never round or guess one. Show the trial if there is one, and
  "Plans are billed through the App Store." when the app sells anything. A free app (Scan) still
  has the section, with one Free card. The footer's app column links to it too.
- **Copy:** the one-liners and status words are fixed. Menu tags: App Store, Soon, You're here.
  Cards: On the App Store, Coming soon, You're here.
- **Links:** other forVEX sites carry `?src=<app>-site`. Deal links to forvex.app/apps#deal until
  it launches.
- **Footer:** brand with an operator line in the app's own words; forVEX apps; the app's column
  (App Store, web app if any, Pricing, Support, Privacy, Terms); then the legal line. Support is a page,
  never a raw email address.
- **Type and colour:** Anton caps for display, Inter for text, mono caps for tags. Only the Core
  tokens, and orange is the one accent.
- **Caching:** stylesheet and script filenames carry a content hash, or are served `no-cache`.

## When Deal launches

Flip Deal from Soon / Coming soon to App Store / On the App Store, point it at
https://deal.forvex.app/, and give it a badge, on every site and in forvex.app's products list.
