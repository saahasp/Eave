# Eave 2.8 · Sign In Once

Released December 2026. Design: [ADR 0031](adr/0031-sign-in-once-to-view-and-edit.md).

## What changed

- **One sign-in shows and edits.** **Continue with Google** now asks for view and edit access together. Eave can check off, add and change your tasks and the events in calendars you own right away, with no second setup.
- **Settings → Lists** (was Collections) has one choice for each list and calendar: **View and Edit**, **View Only** or **Hidden**. New lists you create in Google become editable automatically unless you make them view only.
- **Simpler Accounts.** The release build uses only Eave's own Google sign-in. The options to import your own OAuth client, and the developer test-write setup, are gone from builds that include Eave's sign-in. Apple Reminders' show/hide switch moved to its Accounts row, and the keyboard shortcut list in General is collapsed.
- If you signed in with 2.7.1, Settings → Accounts shows **Turn On Editing**. Choose it and approve once in your browser.

## Notes

- No new Google permissions beyond the ones already listed on Eave's consent screen. You can untick the editing permissions on Google's screen and Eave stays view-only.
- Until Google verifies Eave, choose **Advanced → Go to Eave** on Google's warning screen.
