# wxnderlist.app

The landing page, on Cloudflare Pages. No build step.

- `public/`: the page. `index.html` is the homepage, with the Mac download and links to the App Store and the Android beta. `beta.html` (`/beta`) is the iPhone and iPad beta on TestFlight. `mac.html` (`/mac`) is the Mac download itself, `android.html` (`/android`) the Android one. Also the app icon (`icon.svg`, with light and dark versions; `icon.svg#p3` has the apps' stronger red, for screens that can show it). `bin/gen-app-icons --web` writes it and its PNGs, along with the web app's and the Safari extension's.
- `public/home/` holds the interactive homepage. Load `films.js` (shared artwork and agent demo) before `story.js` (controls and playback). The footer uses a static copy of `server/assets/js/presence_capsule.js` as `presence.js`.
- `public/fonts/` holds the typeface of the page's own text, Google Sans Flex (Open Font License, `OFL.txt`), and `fonts.css`, which every page loads. The file has only round corners (`ROND` 100), normal width, weights 400 to 800, sizes 18 to 144 (`opsz`) and the Latin letters. Lists and app demos keep the app's font: `--round` in `home/story.css`.
- `wrangler.toml`: the project (`wx-site`).
- `public/_redirects`: `/beta` goes to the homepage, and the old addresses of the link preview picture give the current one. `/import/microsoft` goes to the web app's Microsoft To Do import. The same site is served on wxlist.app, so these work there too.

## The pictures

The app screenshots are in `public/shots/`, as WebP, each in light and dark (`prefers-color-scheme` picks one):

- Mac windows at 2448 wide (2×, lossless: it looks sharper than lossy on a Retina screen, and is smaller for app screens) and 1000 wide at quality 80 for phones.
- iPhone screens at 660 wide, quality 80.

`public/og-home.png`, the link preview, uses the homepage with `public/og-home.css`. Run `bin/site-screenshots og` with Chrome and pngquant to refresh it. `bin/site-screenshots og-import` makes the Microsoft To Do import's from the same page and `og-import.css`; the server serves that one (`server/priv/static/images`).

`bin/site-screenshots` remakes all of them, with a made-up person's account (Robin Hale) on the test server. `bin/site-screenshots iphone` redoes the iPhone's (run `bin/app-store-screenshots` and `make ios` first), and `bin/site-screenshots web` only the web files and the preview. Without a test server, give it the app's pictures: `WX_SITE_SHOTS_OUT=<folder> WX_SERVER_URL=http://localhost:1`.

## Deploying

The Cloudflare Pages project `wx-site` is connected to this repository. A push to main that changes `site/` deploys it. Its settings: production branch `main`, root directory `site`, no build command, output `public`, watch path `site/*` (Cloudflare's `*` matches across `/`; `site/**` matches nothing). Cloudflare's dashboard (Pages ▸ wx-site ▸ Deployments) can retry a deploy.

From a Mac, `cd site && wrangler pages deploy --project-name wx-site --branch main` does the same.

## Support, privacy and terms

`public/support.html`, `public/privacy.html` and `public/terms.html` are served at `/support`, `/privacy` and `/terms` (Cloudflare Pages serves `x.html` at `/x`). The landing page's footer links to all three.

**Dates:** privacy and terms each say when they took effect. Change the date when the page changes.

**Email addresses:** Cloudflare's Email Address Obfuscation (wxnderlist.app ▸ Security ▸ Settings) rewrites addresses into "[email protected]" plus a script. Every page with an address wraps its body in `<!--email_off-->` … `<!--/email_off-->`, which Cloudflare leaves alone whatever that setting says; do the same in a new page.
