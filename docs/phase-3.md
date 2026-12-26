# Google writes and Apple Reminders

Google read-only acceptance passed on the existing Google account. Google writes use separate consent. Google and Apple test writes are limited to explicitly authorized disposable collections. Personal Google writes require fresh approval for each eligible collection. Personal Apple Reminders lists remain read-only. Apple Reminders uses macOS's own permission and store.

## Stage B test consent

1. In the same Google Cloud project, under **Google Auth Platform → Data Access**, keep your read scopes and add:
   
   | Access | Scope |
   | --- | --- |
   | Verify the test account ID | `openid` |
   | Verify its email | `https://www.googleapis.com/auth/userinfo.email` |
   | Google Tasks read and write | `https://www.googleapis.com/auth/tasks` |
   | Owned Google Calendar events read and write | `https://www.googleapis.com/auth/calendar.events.owned` |

   Eave also requests your existing `https://www.googleapis.com/auth/calendar.calendarlist.readonly` scope to verify the destination. Keep the OAuth audience in **Testing** and reuse the same Desktop app client JSON. Your Google account must still be in **Test users**.

2. Create a disposable task list and a new secondary calendar, both named **Eave Test**, in the Google account you already use for reads. Run **EaveDev** in Xcode. In **Settings → Collections → Manage Google test writes and personal approvals**, click **Connect Google for Test Writes** and select your account in Google’s chooser. If the account is already shown, use **Reload Test Collections**. Pick the two disposable collections by ID, confirm both contain only test data, and click **Authorize Selected Collections**. Settings displays the pinned IDs. Your other Google collections remain available for reads. Google consent scopes cover the account, and Eave enforces the exact-ID write restriction. The default Tasks list and primary Calendar are excluded even if renamed **Eave Test**.

3. In Tasks, create, edit, complete, reopen, and delete a test task, including setting and clearing its due date. In Calendar, create, edit, and delete timed and all-day events. Confirm the changes in Google Tasks and Calendar, including the exclusive all-day end and elapsed times across date boundaries. Recurring series, occurrences, attendees, and special event types remain read-only.

4. With the Change editor open for a synthetic item, go offline, submit a change, quit, and relaunch. Confirm the change is under **Sync Activity**. With another device, edit the same field in Google, then reconnect the Mac and confirm a conflict rather than an overwrite. Repeat with different fields and verify they merge. If the queue shows an uncertain Tasks create, inspect the test list in Google before discarding its local entry. Calendar replays use the original event ID.

5. From Google or a second device, add and remove synthetic records, then use **Refresh** in Tasks or Calendar. If the write grant expires, use **Reconnect Google for Test Writes** with the same account to resume its queue. **Disconnect Write Access** removes the local grant and preserves pending entries. Google Account settings can revoke consent remotely.

Settings records fresh collection-specific Google write approvals. The live Google Tasks probe returned HTTP 412 on two stale PATCH and two stale DELETE requests, and each readback preserved the independent edit. Personal writes to existing items require a usable ETag. Eave treats HTTP 412 as a conflict and does not retry unconditionally. The probe details and Google Calendar and EventKit decisions are in the [readiness log](production-readiness.md).

[Google OAuth consent](https://developers.google.com/workspace/guides/configure-oauth-consent) · [Calendar conditional writes](https://developers.google.com/workspace/calendar/api/guides/version-resources)

## Stage C macOS consent

In Apple Reminders, create a disposable list named **Eave Test Reminders**. In the signed Eave build, select **Settings → Accounts → Apple Reminders → Grant Reminders Access** and approve the macOS prompt. If you deny it first, verify the Settings message before enabling Eave in **System Settings → Privacy & Security → Reminders**.

In **Settings → Collections → Apple Reminders**, choose **Enable Test Writes** for the disposable list and confirm its ID. If the list already has a saved personal approval, confirming test writes replaces that approval for the same list and source. Use only that list for verification. In Reminders, create a reminder, edit its notes and due date, complete and reopen it, and delete it. Confirm the results in Apple Reminders. Edit another test reminder in Apple Reminders and verify Reminders refreshes. Give it a due date today and verify it appears on Today. If using an iCloud list, repeat an edit from another device. Revoke permission and confirm Eave removes the Reminders projection when it next activates. Confirm Google Tasks continues to load in its workspace.

[Apple EventKit permission flow](https://developer.apple.com/documentation/eventkit/accessing-the-event-store)

## Verification status

The standalone arm64 Release bundle built and passed strict signature verification. Nineteen targeted tests covered Google reads, OAuth scope contracts, write safety, retries, queue persistence, and reminder date semantics. Six existing persistence tests passed against the SQLite migration. Twelve targeted write tests passed after the collection authorization change, including rejection of unpinned IDs, legacy queue entries, the default task list, and the primary calendar. See [core readiness](production-readiness.md) for later live Google write results. Apple Reminders is connected through macOS. The [core readiness log](production-readiness.md) records the live disposable-list CRUD, completion, reopen, due date, external completion, and stale-draft rejection results. The workspace and collection permissions pass 22 targeted tests, including the locked production gate, queue isolation, excluded Google reads, and countdown completion persistence.


## Deferred live acceptance

Stage B and Stage C acceptance is in progress. See [the core readiness log](production-readiness.md) for the completed Google smoke tests and outstanding portions of each checklist item. See the readiness log for independently released Google gates and the restricted EventKit gate.

- [ ] Google consent and refresh on the intended account. Reject the default Tasks list, primary calendar, and unselected IDs in test mode, including same-name collections.
- [x] Google Tasks disposable round trips and live conditional PATCH and DELETE. Stale ETags returned HTTP 412 and preserved provider state.
- [ ] Google Calendar test-calendar round trips for timed and all-day CRUD, time zones and exclusive ends. Confirm recurring instances, guest events, and special event types expose no edit action.
- [ ] Google remote changes from a second device, offline enqueue and relaunch, retry, overlapping-field conflict, independent-field merge, ambiguous Task-create recovery without duplicate insertion, and Calendar replay by stable ID.
- [ ] Confirm a test queue cannot replay against another account, another pair of test IDs, or any personal approval. Fixtures verify legacy approval isolation, revocation, and authorization generations. Disposable read exclusions were verified live and in cache fixtures.
- [ ] EventKit unavailable, denied and revoked states, including removal of the Reminders projection after revocation. Test iCloud changes to a synthetic reminder from another device when available. Local CRUD, completion, reopening, date-only and timed fields, external completion and stale-save rejection passed in signed EaveDev.
- [ ] Verify the six workspace destinations, filters, timer and menu bar continuity, and countdown completion and reopening on-device. The outstanding [Phase 1 checks](phase-1-plan.md), broader accessibility review, and performance profiling remain deferred.

## Long-term Google OAuth

Google Personal mode supports Desktop OAuth clients and exempts them from the seven-day External Testing token limit. Only the creating Google account can authorize the client. Existing External projects cannot be converted. The Google API connection currently in Eave was kept during this milestone.

1. Sign in with the same Google account used in Eave. Open the [Personal mode onboarding page](https://console.cloud.google.com/auth/overview/personal). Select **Create a new Personal mode project**, choose **Desktop app**, review Google's terms and finish onboarding. Download the OAuth JSON and keep it outside the repository. Use the native Desktop loopback configuration.
2. With the new project selected, enable the [Google Tasks API](https://console.cloud.google.com/apis/library/tasks.googleapis.com) and [Google Calendar API](https://console.cloud.google.com/apis/library/calendar-json.googleapis.com). Confirm **Google Auth Platform → Audience** shows Personal.
3. Under **Google Auth Platform → Data Access**, configure the scopes below where applicable. The read and write grants stay separate in Eave.

   | Grant | Scopes |
   | --- | --- |
   | Tasks read | `https://www.googleapis.com/auth/tasks.readonly` |
   | Calendar read | `https://www.googleapis.com/auth/calendar.calendarlist.readonly`, `https://www.googleapis.com/auth/calendar.events.readonly` |
   | Disposable test writes | `openid`, `https://www.googleapis.com/auth/userinfo.email`, `https://www.googleapis.com/auth/tasks`, `https://www.googleapis.com/auth/calendar.calendarlist.readonly`, `https://www.googleapis.com/auth/calendar.events.owned` |

4. Run signed **EaveDev**. Open **Settings → Accounts → Advanced Google setup → Replace Desktop OAuth Configuration…** and select the new file. Import sets the client for future sign-ins. Existing grants retain their current client and refresh token in Keychain.
5. In **Advanced Google setup**, use **Reconnect Google Tasks…**, then **Reconnect Google Calendar…** with the same account. Check the last-sync timestamp and cached data for each workspace after each reconnect. Reconnect validates the candidate refresh token and reads before replacing that grant. The advanced section shows **Imported OAuth client** for migrated grants and **Previous OAuth client** for older grants.
6. If using test writes, go to **Settings → Collections → Manage Google test writes and personal approvals → Reconnect Google for Test Writes…**. Use the same verified account. Existing disposable selections are revalidated by ID. Inspect Sync Activity before and after reconnecting.
7. Quit and relaunch. Refresh both sources and confirm both last-sync times advance. Open **Manage Google test writes and personal approvals**, verify the client status and original pinned IDs, and use **Reload Eligible Collections** to exercise the saved write grant. Test a change in the pinned disposable collections only. Keep the previous project and JSON available for rollback. To return to the old configuration, reimport its Desktop JSON and reconnect the affected grants.
8. Record one more refresh of each grant more than seven days after initial Personal mode consent. Treat this as a durability observation. The independent provider decisions are recorded in the readiness log.

Personal mode consent and cutover passed for both read grants and the test-write grant. Signed EaveDev reopened with the imported client associated with all three grants. Both reads refreshed, eligible write collections reloaded, and test-only changes round-tripped through Tasks and Calendar with the original pin IDs. Refresh beyond seven days remains a follow-up observation.

[Google Auth Platform Personal mode](https://support.google.com/cloud/answer/15544987) · [Google refresh token expiration](https://developers.google.com/identity/protocols/oauth2#expiration)

## Authorize an eligible personal Google collection

1. In signed EaveDev, open **Settings → Collections** and turn on reads for the intended Google Tasks list or owned Google Calendar.
2. Expand **Manage Google test writes and personal approvals** and choose **Reload Eligible Collections**.
3. Verify the displayed Google account and exact collection ID. Next to that collection, click **Approve Writes…** and confirm **Approve This Collection**. Repeat for each intended collection. Historical approvals are inactive.
4. Before saving, check the destination in the workspace. **Revoke Approval** blocks new writes and queued dispatch. Reapproving issues a new authorization, so earlier queued writes stay blocked. A request already sent to Google cannot be recalled.

Personal Apple Reminders lists are read-only. Disposable test approvals remain separate from personal approvals.
