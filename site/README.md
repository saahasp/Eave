# Eave website

The landing page for Eave. It's a static site with no build step and no dependencies: `index.html`, `styles.css` and `main.js`, plus assets. All paths are relative, so it works from any folder, including the `/Eave/` path GitHub Pages serves it under.

## Preview locally

From the repository root:

```sh
python3 -m http.server 8787 --bind 127.0.0.1 --directory site
```

Then open <http://127.0.0.1:8787>. Stop the server with Control-C.

Opening `index.html` straight from Finder also works, but a local server is closer to how Pages serves it.

## Change the repository

The GitHub repository is set in one place for the script: `CONFIG.repo` at the top of `main.js`, which reads the `data-repo` attribute on `<html>` in `index.html`. Change `data-repo="saahasp/Eave"`, and every link marked `data-repo-link` (download, releases, issues, license, README) is rewritten when the page loads. The same URLs are also written out in the HTML so links work with JavaScript off; search for `saahasp/Eave` to update those, plus the `og:url`, `og:image` and canonical URLs in `<head>`.

## Screenshots

The gallery loads these files from `assets/shots/`. Each one is a 2400 px wide PNG with a WebP copy beside it; browsers that support WebP fetch the smaller file. Module shots are 2400×1500 and closed-notch strips are 2400×700, and the gallery crops the strips to the notch along their top edge.

```
hero-open-music.png  open-focus.png  open-music.png  open-calendar.png  open-shelf.png
open-clipboard.png   open-notes.png  open-system.png compact-timer.png  compact-music.png
peek-meeting.png     peek-track.png  privacy-redacted.png
setup-welcome.png    setup-notch.png setup-google.png  setup-extras.png  setup-finish.png
tour-notch.png       tour-modules.png  tour-command-bar.png
```

The five `setup-*` shots sit under the quick start section and the three `tour-*` shots under the guided tour section. `scripts/make-shots.sh` renders them all. The nav and footer use `assets/icon-512.png` as the brand mark when it exists, and fall back to the drawn notch glyph when it doesn't.

A missing file shows a styled placeholder instead of a broken image, so the page can ship before the screenshots do. `scripts/render-gallery.sh` renders the app's surfaces with synthetic data.

## Deploy to GitHub Pages

`.github/workflows/pages.yml` publishes this folder with the official Pages actions (`configure-pages`, `upload-pages-artifact` and `deploy-pages`). It runs on every push to `main` that touches `site/**`, and on demand from the **Actions** tab. One-time setup: in the repository's **Settings → Pages**, set **Source** to **GitHub Actions**.

The site is served at <https://saahasp.github.io/Eave/>. `.nojekyll` keeps Pages from running Jekyll if the folder is ever published from a branch instead. If you use a custom domain or a different owner, update the canonical and Open Graph URLs in `index.html`.

## Open Graph image

`assets/og-image.svg` is the source for the 1200×630 `og-image.png` used by link previews. To re-render it, serve the folder as above and run:

```sh
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --hide-scrollbars \
  --window-size=1200,630 --screenshot=site/assets/og-image.png http://127.0.0.1:8787/assets/og-image.svg
```

## What's in here

| Path | Contents |
| --- | --- |
| `index.html` | All content and the SVG icon sprite |
| `styles.css` | Layout, the notch island, modules, and every animation, with reduced-motion fallbacks |
| `main.js` | The island's spring physics and interaction, scroll-driven tour, peeks, the quick-start and guided-tour demos, counters, pointer effects and the privacy demo |
| `assets/` | Open Graph image (SVG source and 1200×630 PNG), favicons, screenshots |
| `vendor/mona-sans/` | Island Sans, a Latin subset of Mona Sans (SIL Open Font License 1.1, see `OFL.txt`). Renamed as the license's Reserved Font Name clause requires for modified versions |

## Motion and accessibility

- The island uses the app's springs: opening at response 0.34 s and damping 0.9, closing critically damped at 0.26 s. CSS transitions use `linear()` curves sampled from the same springs where the browser supports them.
- Animations change only `transform`, `opacity`, `filter`, SVG path data and `clip-path`, except in the quick-start and guided-tour demos, which spring the size of a few small boxes (the mini island, the stage and the spotlight) inside a contained frame.
- Scroll reveals use CSS scroll-driven animations where supported and fall back to IntersectionObserver.
- With **Reduce motion** on, springs become short fades, loops stop, auto-peeks and the quick-start and tour demos start paused (the tour's arrow appears without drawing in and steps cross-fade), and pointer effects are off. Everything that motion shows is also stated in text.
- The notch is a keyboard-operable button (Return opens it, Esc closes it, arrow keys switch modules), and auto-peeks have a pause control.
