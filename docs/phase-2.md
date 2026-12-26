# Phase 2 Google read sync

The app has independent read-only connections for Google Tasks and Google Calendar. Settings imports the desktop OAuth JSON into Keychain, opens Google consent in the browser, and supports refresh, reconnect, and disconnect. Today can display previously synced records offline. Disconnect clears the local grant and its cached records. For remote revocation, use the Google Account connections page.

## Set up a test project

1. Use a dedicated Google account with synthetic data. In Google Tasks, create a list named **Eave Test** and add one dated task and one completed task. In Google Calendar, create a secondary calendar named **Eave Test** and add a timed event, an all-day event, and a recurring event within the next seven days.
2. Sign in to [Google Cloud Console](https://console.cloud.google.com/) and create a project named **Eave Test**. Enable the [Google Tasks API](https://console.cloud.google.com/apis/library/tasks.googleapis.com) and [Google Calendar API](https://console.cloud.google.com/apis/library/calendar-json.googleapis.com) in that project.
3. Open **Google Auth Platform**. Under **Branding**, enter an app name and the required support and contact email addresses. Under **Audience**, select **External**, keep the app in **Testing**, and add the dedicated Google account under **Test users**.
4. Under **Data Access**, add these scopes. Add them manually if they are absent from the picker.

   | Access | Scope |
   | --- | --- |
   | Google Tasks | `https://www.googleapis.com/auth/tasks.readonly` |
   | Calendar list | `https://www.googleapis.com/auth/calendar.calendarlist.readonly` |
   | Calendar events | `https://www.googleapis.com/auth/calendar.events.readonly` |

5. Under **Clients → Create client**, choose **Desktop app**, name it **Eave macOS**, and download its JSON. Keep it outside the checkout. The desktop client uses an ephemeral loopback port, so the client setup needs no manually registered redirect URL.
6. Open `Eave.xcodeproj` in Xcode and run **EaveDev** with your Personal Team. In Eave, open **Settings → Google connections**, click **Import Desktop OAuth JSON**, and select the downloaded file. Click **Connect** for Google Tasks, then for Google Calendar. Select the dedicated Google account in both consent flows. Testing-mode grants can expire after seven days.

[Consent screen and scopes](https://developers.google.com/workspace/guides/configure-oauth-consent) · [Desktop client setup](https://developers.google.com/workspace/guides/create-credentials) · [Desktop OAuth](https://developers.google.com/identity/protocols/oauth2/native-app)

## Local verification

Nine targeted tests passed for scope and callback validation, token exchange and expiry, pagination, task changes and deletion, Calendar 410 recovery, timed and all-day recurring projection, and connection-scoped cache reopening after a failed request. The arm64 standalone Release bundle built and passed strict signature verification. The managed session could not build the Apple Development target. The live run was completed separately on the Mac.

## Live verification results

The maintainer confirmed that an existing Google account connected successfully and all Stage A live read-only checks passed. The checklist records the user-reported results.

- [x] Decline one consent request and confirm Settings reports the denial. Retry and connect both sources. Confirm the synthetic records and their dates and completion states in Today.
- [x] Edit and delete synthetic records in Google, including a single recurring instance. Click **Refresh** and confirm Today reflects the provider changes.
- [x] Quit Eave, go offline, then relaunch. Confirm the cached records and last sync time are visible. Restore connectivity and refresh. A new process must obtain its access token from the Keychain-backed refresh grant.
- [x] Disconnect one source. Confirm its cache disappears and the other source still syncs. Use [Google Account connections](https://myaccount.google.com/connections) to revoke the test grant. Confirm the remaining source requests reconnection when its access token refreshes.

Stage A is accepted. See [Google writes and Apple Reminders](phase-3.md) for the current implementation and live verification steps. Phase 1’s pending checks stay in the [Phase 1 plan](phase-1-plan.md).
