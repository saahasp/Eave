# Eave 2.7 · Easy Setup

Eave 2.7 makes the first run take about a minute.

## What's new

- **Quick start.** A fresh install opens a five-screen setup: Welcome, Your Notch, Connect Google, Add More and Quick Tour, then All Set. Every detailed setting is still available under **Customize More** ([ADR 0027](adr/0027-first-run-setup.md)).
- **One-click Google.** **Continue with Google** connects Tasks and Calendar with a single approval in the browser. Release builds include Eave's own Google sign-in when the maintainer has configured it; source builds can still use their own key file ([ADR 0028](adr/0028-one-click-google-sign-in.md), [maintainer guide](google-oauth-maintainer.md)).
- **Add More cards.** Canvas (with a how-to for finding the Calendar Feed link), Apple Reminders, notifications, weather and music, each optional. macOS asks for a permission only when you press that card's button.
- **Guided tour.** A spotlight and animated arrows over the real screen show the notch, pinning, modules, live activities, the command bar and the menu bar. Steps advance when you do the thing. Rerun it from **Help → Take the Tour** or the menu bar ([ADR 0030](adr/0030-guided-tour.md)).
- **Battery time remaining** in the System module and the low-battery alert.
- **Privacy page** for Google sign-in at `site/privacy.html`.

## Upgrading

Drag the new Eave over the old one in Applications. Your settings, local data and Google and Canvas connections carry over; macOS may ask once to allow Eave to use each saved sign-in. Setup doesn't reopen; run it from **Settings → General → Run Setup Again…**.

## Manual checks

A real Google sign-in with the bundled client, the tour's hover, pin and keyboard steps on hardware, permission prompts, a real Canvas feed, VoiceOver, Reduce Motion and Increase Contrast.

## 2.7.1

- Release builds include Eave's own Google sign-in, so **Continue with Google** works without a key file. Until Google verifies the app, the consent page shows "Google hasn't verified this app": choose **Advanced → Go to Eave**.
- Tagged release builds now fail if the Google sign-in secrets are configured but the client isn't bundled.
