# Eave 2.9 · Smooth Start

Released December 2026. Design: [ADR 0030](adr/0030-guided-tour.md) (guided tour), [ADR 0032](adr/0032-agent-usage-codex-and-connect.md) (agent usage).

## What changed

- **Allowing Eave is one click.** The disk image now has an **Allow Eave** link. After macOS blocks the first launch, double-click it and System Settings opens at Privacy & Security, already scrolled to **Open Anyway**. The website has the same button, with a picture of where to click.
- **Weather asks when you click.** Settings → Notch and the quick start show **Allow Location…** until macOS has asked, and **Open Location Settings…** if location was turned off. You no longer need to turn weather off and on again. Eave also notices when you come back from System Settings.
- **A tour of the whole notch.** The guided tour now goes through every module you have on, then the pin, Notch settings, closing, live activities, the command bar, the menu bar and Settings. It shows "3 of 21" with Back, Next and Skip, and every step has **Show Me** so you can't get stuck. Eave puts the notch back the way it was afterwards.
- **Click anywhere to keep the notch open.** With **Expand and pin on click** on, clicking anywhere on a hover preview now pins it, not just its buttons.
- **Agents connects in one click and shows your usage.** **Connect Claude Code** and **Connect Codex** open a panel already in the right folder; click **Allow Access**. The Agents module shows tokens for today, this week and this month with an estimated cost, a daily trend, the top projects and models, and sessions that are running now. Finished Codex sessions, which Codex compresses, are included.

## Notes

- No new permissions or entitlements. Agent usage reads only token counts, model names and project folder names, on your Mac.
- Eave now includes Zstandard's decoder (BSD license) to read compressed Codex logs. See `THIRD_PARTY_NOTICES.md`.
- Costs are estimates from a built-in price table. Models it doesn't know show tokens only.

## 2.9.1

- **Allow Eave works on double-click.** macOS won't open a link file that points at System Settings, so the disk image now has a small **Allow Eave** page instead. It opens in your browser and takes you straight to Privacy & Security → Open Anyway.
- **Allow Location everywhere.** The weather card in the quick start's Add more page, the Weather step and Settings → Notch all show **Allow Location…** (or **Open Location Settings…**) based on the real permission, even before the notch reports it.
- **Agents puts what's running first.** A single line shows today's estimated spend with this week and month beside it. Running agents come next, and the full usage card opens from that line when you want it.
