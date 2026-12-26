# Google OAuth client for releases (maintainer guide)

This is for the maintainer of the public Eave release. It sets up the one Google Cloud project and Desktop OAuth client that release builds carry, so people who download the DMG connect Google Tasks and Calendar with one **Continue with Google** button. [ADR 0028](adr/0028-one-click-google-sign-in.md) records the design and the security reasoning. People building from source don't need any of this: they can bundle their own client the same way, or import one in Settings.

Google's console changes often. The names below match the **Google Auth Platform** pages in the Cloud console at the time of writing. If a page moved, search the console for the bold name.

## What you'll end up with

- A Google Cloud project, for example "Eave", owned by an account you'll keep.
- The Google Tasks API and Google Calendar API enabled.
- A consent screen (branding) for the app **Eave**, in production, with the scopes below.
- One **Desktop app** OAuth client. Its ID and secret go into GitHub Actions secrets and your ignored local xcconfig, never into git.
- Later: Google verification of the app, which is free for these scopes.

## Scopes Eave uses

| Scope | Used for | Google category |
| --- | --- | --- |
| `https://www.googleapis.com/auth/tasks.readonly` | Reading task lists and tasks | Sensitive |
| `https://www.googleapis.com/auth/calendar.calendarlist.readonly` | Reading the calendar list | Sensitive |
| `https://www.googleapis.com/auth/calendar.events.readonly` | Reading events | Sensitive |
| `openid` | Optional edits: verifying the account | Non-sensitive |
| `https://www.googleapis.com/auth/userinfo.email` | Optional edits: showing and pinning the account | Non-sensitive |
| `https://www.googleapis.com/auth/tasks` | Optional edits to approved task lists | Sensitive |
| `https://www.googleapis.com/auth/calendar.events.owned` | Optional edits to events on approved calendars you own | Sensitive |

**Continue with Google** requests all seven in one consent (ADR 0031): the first three to show tasks and events, the last four to check off and edit them. People can untick the edit scopes on Google's screen and Eave stays view-only. None of these is a **restricted** scope (restricted scopes are mostly Gmail and Drive, and need a paid third-party security assessment). Sensitive scopes need Google's verification, which is free. Check each scope's category on the **Data Access** page when you add it: the console labels them. If Google ever reclassifies one as restricted, stop and open an issue before shipping it.

## 1. Create the project and enable the APIs

1. Sign in to the [Google Cloud console](https://console.cloud.google.com/) with the account that should own Eave's client. Use an account you'll keep for years; ownership can be shared later under **IAM**.
2. Create a project named **Eave**. No billing account is needed.
3. Enable the [Google Tasks API](https://console.cloud.google.com/apis/library/tasks.googleapis.com) and the [Google Calendar API](https://console.cloud.google.com/apis/library/calendar-json.googleapis.com) for that project.

## 2. Configure the consent screen

Open **Google Auth Platform** (APIs & Services → OAuth consent screen) and choose **Get started** if asked.

1. **Branding**
   - **App name:** `Eave`
   - **User support email:** a support address you control, for example `support@example.com`. People see it on the consent screen.
   - **App logo:** leave it empty for now. A logo needs separate brand review and isn't required.
   - **Application home page:** `https://saahasp.github.io/Eave/`
   - **Application privacy policy link:** `https://saahasp.github.io/Eave/privacy.html` (the page in `site/privacy.html`; publish the site first so the link works)
   - **Application terms of service link:** optional; leave empty.
   - **Authorized domains:** `saahasp.github.io`
   - **Developer contact information:** your email address. Google uses it for verification and policy notices; it isn't shown to users.
2. **Audience**
   - **User type:** **External**.
   - It starts in **Testing**: only listed test users (up to 100) can sign in, and their sign-in expires after seven days. Add your own account under **Test users** to try it.
3. **Data Access** → **Add or remove scopes**. Add exactly the seven scopes in the table above (paste the URLs into **Manually add scopes** if they're not in the list). Don't add broader scopes such as `calendar` or `calendar.readonly`, or anything else: every scope has to be justified during verification. Save.

## 3. Create the Desktop client

1. **Google Auth Platform → Clients → Create client**.
2. **Application type:** **Desktop app**. **Name:** `Eave release`. Desktop clients use a loopback redirect, so there are no redirect URIs to enter.
3. Create, then copy the **Client ID** (ends in `.apps.googleusercontent.com`) and the **Client secret** (starts with `GOCSPX-`). If you download the JSON, keep it outside every git repository and delete it when done.

The secret of a Desktop client isn't confidential: it ships inside every copy of the app, and Google's installed-app flow relies on PKCE instead. Still keep it out of git, logs and screenshots so forks don't reuse your project's quota and verified name.

## 4. Give the client to the build

**GitHub Actions** (the tag-triggered release): in the repository, **Settings → Secrets and variables → Actions → New repository secret**, add:

- `EAVE_GOOGLE_CLIENT_ID` = the client ID
- `EAVE_GOOGLE_CLIENT_SECRET` = the client secret

**Your Mac** (local `scripts/release.sh`, `scripts/build.sh` and Xcode builds): copy `config/GoogleClient.local.xcconfig.example` to `config/GoogleClient.local.xcconfig` (ignored by git) and replace the two placeholders. Or export the two variables in the shell that runs `scripts/release.sh`.

Check before tagging:

```sh
EAVE_REQUIRE_GOOGLE_CLIENT=1 ./scripts/release.sh
./scripts/check-public.sh --untracked --strict
```

The release log says `Bundled Google client: yes (one-click sign-in)`, and `check-public` stays clean. Open the built app, go to **Settings → Accounts**, and confirm **Continue with Google** appears and completes with your test account.

## 5. Publish the app

Testing mode isn't usable for the public: users must be on the test list, and their sign-in expires every seven days. When the release with the bundled client is ready:

1. **Google Auth Platform → Audience → Publish app**, and confirm. The status becomes **In production**.
2. Until Google verifies the app, two things apply:
   - **The warning screen.** People see "Google hasn't verified this app" after choosing their account. They can continue with **Advanced → Go to Eave (unsafe)**. Say so in the release notes, with a screenshot, and that Eave's source is public. Choosing **Back to safety** usually returns to Eave as "Google access wasn't allowed".
   - **The 100-user cap.** An unverified app with sensitive scopes can be authorized by at most 100 users over the project's lifetime. The **Audience** page shows the count. After that, new people see "Access blocked" and Eave reports a timed-out sign-in that asks them to try again later. Existing users keep working.

## 6. Get verified (free for sensitive scopes)

Start this as soon as the app is published; review usually takes from a few days to several weeks.

1. **Verify the domain.** In [Google Search Console](https://search.google.com/search-console), add the property for the home page domain and verify it with the HTML-file or meta-tag method, using the same Google account that owns the Cloud project (or add that account as an owner). For a GitHub Pages site this is usually a URL-prefix property for `https://saahasp.github.io/`, which means placing Google's verification file at the root of the user site (a `saahasp.github.io` repository) rather than under `/Eave/`. A custom domain for the site is a fine alternative; if you switch, update the home page, privacy link and authorized domain to match.
2. **Check the policy page.** `https://saahasp.github.io/Eave/privacy.html` must be on the verified domain, linked from the home page (the site footer has a **Privacy** link), and describe exactly what the app accesses. It includes the Google API Services User Data Policy Limited Use statement. Keep it in sync with the scopes.
3. **Prepare a demo video.** Upload an unlisted YouTube video, in English, that shows: the Eave app; choosing **Continue with Google**; the consent screen with the app name and, in the address bar, the client ID; and each scope in use (Tasks and Calendar appearing in Today, and, if you list them, checking off a task and editing an event in a calendar the test account owns). Use a test account with synthetic data, not personal records.
4. **Write the justifications.** For each sensitive scope, one or two sentences: what feature uses it, why a narrower scope doesn't work, and that data stays on the Mac. For example, "`calendar.events.readonly`: Eave shows the user's events from every calendar they choose in its Today view and notch. `calendar.events.owned.readonly` would hide shared and subscribed calendars."
5. **Submit.** **Google Auth Platform → Verification Center → Prepare for verification**, review the branding, scopes, video link and justifications, and submit. Answer Google's emails from the developer contact address promptly; unanswered questions stall review.

Once verified, the warning screen and the 100-user cap go away. If you add or broaden a scope later, the new scope needs verification again before it reaches users.

## 7. Keep it healthy

- **Quotas.** All copies of Eave share this project's quotas. Watch **APIs & Services → Google Tasks API → Quotas** and the Calendar equivalent. The Tasks API's default daily quota is the smallest and the first you'd reach; request an increase from the quota page (free) when daily use passes about half of it. Eave already backs off on rate limits.
- **Secret rotation.** If the secret leaks somewhere it shouldn't or the client is abused, add a new secret on the client's page, update both GitHub secrets and your local xcconfig, ship a release, then disable the old secret. Older copies need the update, or their own client, to sign in again.
- **Don't delete the client.** Deleting it disconnects everyone who signed in with it.
- **Ownership.** Add a second owner under **IAM** so the project isn't lost with one account.
