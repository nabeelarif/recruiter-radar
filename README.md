<p align="center"><img src="docs/app-icon.png" width="160" alt="Recruiter Radar app icon: a radar sweep over an envelope, with blips in the app's stage colours"></p>

<h1 align="center">Recruiter Radar</h1>

A native macOS app (SwiftUI, Swift 6, macOS 14+) that tracks your job search by reading recruiter emails from one or more Gmail accounts. It turns them into a pipeline of opportunities, with stages, follow-up reminders, interview dates and duplicate detection.

Everything is stored locally on your Mac. The app talks only to Gmail (read-only) and, for emails that pass a local pre-filter (and your replies to interview invitations that have no time yet), the Anthropic API, **using your own keys**.

![Dashboard in dark mode](docs/screenshots/dashboard-dark.jpg)

| Light mode | Opportunity detail |
|---|---|
| ![Dashboard in light mode](docs/screenshots/dashboard-light.jpg) | ![Opportunity detail with interview banner, notes and timeline](docs/screenshots/opportunity-dark.jpg) |

![The same job pitched by different agencies, grouped as possible duplicates](docs/screenshots/duplicates-light.jpg)

<sub>Screenshots use the built-in demo data. Every company, recruiter and address is fictional.</sub>

## Try it without any keys

Build the app (see [Build & run](#build--run)), then launch it in demo mode:

```bash
open "path/to/Recruiter Radar.app" --args --demo
```

In Xcode: *Product ▸ Scheme ▸ Edit Scheme… ▸ Run ▸ Arguments* and add `--demo`. Demo mode loads fictional data into memory. It makes no network calls and doesn't touch your real data, settings or Keychain.

## What it does

- **Connects several Gmail accounts** (read-only). Each account checks all mail by default, including archived mail and mail that Gmail filters move out of the Inbox (not Spam, Bin, Drafts or Sent). Turn **Check all mail** off to limit it to chosen labels and an optional extra Gmail search. Accounts saved with custom labels or a search keep them.
- **Syncs** at launch, on a timer and with **Sync Now** (⌘R). The first sync covers your look-back window, and runs again if you change what an account checks. After that the Gmail History API fetches only what's new, including mail you've since moved out of Spam or, when checking labels, given a tracked label. With *Only download job-related mail* on and **Check all mail** on, new mail outside the Inbox is saved only if it passes the local pre-filter or belongs to a job thread. Big first syncs are paced under Gmail's per-user quota (≈250 messages/min) and resume if interrupted.
- **Detects recruiter mail in two steps:**
  1. A local pre-filter scores sender patterns (LinkedIn InMail vs. job alerts, ATS systems, calendar invites, staffing domains, people who've sent you job mail before) and keywords (RTR, C2C, interview, Calendly/Teams/Zoom/Meet…). Most mail never leaves your Mac.
  2. Candidates are sent to Claude with a strict JSON schema. The app validates every answer itself and retries once with the error. Results are cached per message, so nothing is processed twice.
- **Groups emails into opportunities.** It links by Gmail thread, by the same recruiter re-pitching a similar role (including LinkedIn's shortened names), by a colleague at the same agency, and by direct-application ATS emails for the same company and role. Your own replies in those threads are fetched too.
- **Needs your action:** when an email asks you to do something before your application can move on (book a time, reply, complete an assessment, send documents, sign), it's listed at the top of the Dashboard with any link and deadline from the email. It clears when you reply, when a later email overtakes it (such as a confirmed interview time), or when you click **Done**; a booking made through a link may not be detected. Requests older than 30 days drop off unless their deadline is still ahead. With notifications on, you're told when one arrives and then daily for 7 days. **Settings ▸ General ▸ Check Now** re-analyses recent emails that an older version analysed, at about one API request per email.
- **Calendar invites:** interview times come straight from the attached invite file (Google, Outlook and other .ics invites), read on your Mac. An updated invite replaces the earlier time and a cancellation removes it. All-day entries are ignored.
- **Tentative interviews:** when an invitation only proposes times and you reply agreeing to one, it shows as a *tentative* interview. The recruiter's own time (in an email or a calendar invite) replaces it; a fresh invitation, a rejection, or a reply of yours that cancels or changes the time removes it. Only replies in the same Gmail thread as the invitation, from the last 30 days, are checked.
- **Withdrawn rejections:** if a recruiter says a rejection was sent by mistake, the application goes back to its earlier stage. A stage you set by hand as Rejected or Withdrawn stays.
- **Stages:** Outreach → Discussing → RTR → Submitted → Interview 1/2/3+ → Offer, plus Rejected, Withdrawn and Gone quiet. An invitation to interview counts as Interview even before a time is set. The stage is inferred from the emails and never moves backwards. Change it by hand from the stage menu or by dragging a card on the Dashboard board. A manual stage sticks until a newer email clearly moves things on.
- **Possible duplicates:** the same job pitched by different agencies is grouped with a confidence level. That means the same or a similar company + title + location, or, for "undisclosed client" roles, a similar role description. **Merge** or **These Are Different** is remembered.
- **Follow-ups:** an opportunity needs follow-up when you sent the last message, or an interview happened and nothing has arrived since, for N business days (default 5). It's *Gone quiet* after M days (default 21). Neither applies while an interview is still ahead, and the days count from when it ends. Optional macOS notifications cover requests, follow-ups (daytime only) and interviews tomorrow (at 6 pm the evening before).
- **Your edits are safe.** Notes, merges, splits and manual stages are stored separately and reapplied whenever opportunities are rebuilt.

## Project layout

```
RecruiterRadar.xcodeproj      Xcode project (folder-synced groups: new files are picked up automatically)
RecruiterRadar/               SwiftUI app: AppModel, NotificationService, Views/ (Dashboard, Opportunities, Settings, Components)
Packages/RecruiterRadarCore/  All logic + tests
  Settings/      AppSettings, settings store, Keychain secret store
  Auth/          PKCE, Google OAuth requests, loopback redirect server, token provider
  Gmail/         Gmail REST client, query builder, MIME/email parsing, calendar invites
  Networking/    HTTP client, retry/backoff policy, per-account quota budget
  Persistence/   SwiftData models + RadarStore (@ModelActor)
  Sync/          SyncEngine (full sync + History API)
  Detection/     PreFilter, EmailPreparer, ClaudeExtractor, ExtractionParser, ExtractionPipeline
  Opportunities/ Stage rules, Similarity, OpportunityBuilder/Matcher, DuplicateDetector, FollowUpRules, search/filters
  Notifications/ NotificationPlanner
  Tests/…/Fixtures  fixture emails (LinkedIn InMail + job alert, calendar invite, Teams invite, re-pitch, RTR, rejection, noise…) and Claude responses
Config/                       Entitlements (App Sandbox, outgoing network, loopback listener for OAuth)
docs/                         Screenshots and AppIcon.svg (icon source; regenerate sizes with `rsvg-convert -w <px> docs/AppIcon.svg`)
scripts/                      Build/test helpers used by run.command
```

## Build & run

**Requirements:** a Mac on macOS 14 or later, and Xcode 16 or later. It's built and tested with Xcode 27.2 and Swift 6.4.

1. Clone the repo and open `RecruiterRadar.xcodeproj`.
2. Select the **RecruiterRadar** target ▸ *Signing & Capabilities*. Set **Team** to your own: a free Apple ID "Personal Team" works (Xcode ▸ Settings ▸ Accounts ▸ **+**). If Xcode complains the bundle ID is taken, change **Bundle Identifier** to something unique, e.g. `com.yourname.RecruiterRadar`.
3. Run (⌘R).

From the command line:

```bash
cd Packages/RecruiterRadarCore && swift test --no-parallel            # core test suite (232 tests)
cd ../.. && xcodebuild -project RecruiterRadar.xcodeproj -scheme RecruiterRadar \
  -destination 'platform=macOS' -allowProvisioningUpdates build      # app
```

> Signing with a team (not "Sign to Run Locally") gives the app a stable identity. macOS then remembers your **Always Allow** for its Keychain items across rebuilds.
> If `xcode-select -p` points at CommandLineTools, prefix commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

## Setup: bring your own keys

Recruiter Radar ships with **no credentials**. Each user creates:

| What | Where it comes from | Cost | Stored |
|---|---|---|---|
| Google OAuth **Client ID** + **Client secret** | Your own Google Cloud project | Free | macOS Keychain |
| **Anthropic API key** | Your own Claude Console account | Pay-as-you-go | macOS Keychain |

All of it is entered in **Settings ▸ API Keys** and never written to disk in plain text.

### 1. Create a Google Cloud project and enable the Gmail API

1. Open the [Google Cloud console](https://console.cloud.google.com/) and sign in with any Google account. It doesn't have to be the Gmail you'll track.
2. Project picker ▸ **New project** ▸ name it (e.g. "Recruiter Radar") ▸ **Create**, and select it.
3. Go to **APIs & Services ▸ Library**, search for **Gmail API** and click **Enable**.

### 2. Configure the Google Auth Platform (consent screen)

Open [**Google Auth Platform**](https://console.cloud.google.com/auth/overview). If it says it isn't configured yet, click **Get started**:

1. **App information:** app name (e.g. "Recruiter Radar") and your email as the user support email.
2. **Audience:** choose **External**. (*Internal* only exists for Google Workspace organisations.)
3. **Contact information:** your email. Agree to the Google API Services User Data Policy, then click **Create**.
4. **Data Access ▸ Add or remove scopes:** add `https://www.googleapis.com/auth/gmail.readonly` (shown as "View your email messages and settings") and **Save**. This is the only scope the app uses.
5. **Audience ▸ Test users ▸ Add users:** add **every Gmail address you'll connect**. Only listed test users can sign in while the app is in *Testing*.

### 3. Create a Desktop OAuth client

1. **Google Auth Platform ▸ Clients ▸ Create client.**
2. **Application type: Desktop app.** Give it any name and click **Create**.
3. Copy the **Client ID** (`…apps.googleusercontent.com`) and the **Client secret**. You can view or download them again from the client's page later.

No redirect URI is needed. Desktop clients accept the loopback address (`http://127.0.0.1:<port>`) that the app listens on during sign-in.

### 4. Get an Anthropic API key

1. Sign in or sign up at the [Claude Console](https://platform.claude.com/).
2. Go to **Settings ▸ Billing** and buy some credits. API usage is prepaid and separate from any Claude.ai subscription, and requests fail at a zero balance.
3. Go to [**Settings ▸ API keys**](https://platform.claude.com/settings/keys) ▸ **Create key**, name it (e.g. "Recruiter Radar") and copy the `sk-ant-…` value. It's only shown once.

**How much will it cost?** Only emails that pass the local pre-filter are sent, and each one is analysed once unless you ask for recent ones to be checked again. A short, bounded extract of it goes to Claude (see [Privacy](#privacy) for exactly what), which returns a short JSON answer. A few hundred recruiter emails is a small, one-time cost, and later syncs only add new mail. The model is configurable in Settings: the default is `claude-sonnet-5-5`, and `claude-haiku-5-5` is cheaper.

### 5. Connect everything in the app

1. **Settings ▸ API Keys:** paste the Google **Client ID** and **Client secret**, and the **Anthropic API key**. Click Save on each.
2. **Settings ▸ Accounts ▸ Add Gmail Account…:** your browser opens Google's sign-in. Pick an account you added as a test user.
   - You'll see "Google hasn't verified this app". That's expected for your own unverified project: click **Continue**.
   - Approve read-only access. The browser shows "You're signed in" and you can close the tab.
3. Repeat for each Gmail account. Syncing and analysis start automatically.
4. Optional: **Settings ▸ General** has the look-back window, sync interval, follow-up thresholds, "Only download job-related mail", theme and notifications.

### Publishing status and the 7-day sign-in limit

While your Google Auth Platform audience is in **Testing**, Google expires refresh tokens after **7 days**. When that happens, the account shows an orange dot and a **Sign In Again** button. One click re-authorises, and all local data is kept.

`gmail.readonly` is a *restricted* scope. Switching the app to **In production** for external users requires Google's verification, including a third-party security assessment. For personal use, staying in Testing and re-signing weekly is the practical option.

### How sign-in works

The installed-app OAuth flow with PKCE (S256):

1. The app opens a one-shot listener on `127.0.0.1:<random port>`.
2. It sends you to Google with `access_type=offline`.
3. It receives the authorization code on the loopback redirect.
4. It exchanges the code for tokens. Only the **refresh token** is stored (in the Keychain); access tokens live in memory.

## Troubleshooting

| Symptom | Fix |
|---|---|
| "Recruiter Radar wants to use your confidential information…" after every build | Sign with a team (see Build & run) and click **Always Allow** once. Ad-hoc builds change identity every time. |
| An account shows an orange dot / **Sign In Again** | The refresh token expired or was revoked. This happens every 7 days while the consent screen is in *Testing*. Sign in again; local data is kept. |
| "Gmail rate limit — resuming at …" | Normal on a big first sync. The app waits and continues by itself. Turning on *Only download job-related mail* (Settings → General) makes first syncs much smaller. |
| Emails "couldn't be analysed" | Check the Anthropic key, model and credit balance. Setup errors stop the run early. They, outages and rate limits don't use up an email's retries. An email that fails on its own is retried on later syncs, up to 3 times; after that, **Try Again** appears under the account in Settings → Accounts. |
| Nothing appears for an account | Check the look-back window and, if **Check all mail** is off, the labels / extra query in Settings → Accounts. |
| An email is missing | Check Spam and Bin, which are never scanned. |

## Privacy

- All data is stored locally in the app's sandbox container (SwiftData).
- Only emails that pass the local pre-filter are sent to Claude. For each one, that's your account address, the sender's name and address, any different Reply-To address, the date and your time zone, the subject, the title, time, status and meeting link of any calendar invite (or up to 1,500 characters of one the app can't read), and a cleaned plain-text body (quoted history removed, about 6,000 characters at most).
- Your own sent mail is sent to Claude in one case only: a reply, from the last 30 days, in a thread with an interview invitation whose time the recruiter hasn't given yet. The reply goes with the invitation and up to two later recruiter emails from that thread, each trimmed as above, to find out whether you agreed a time.
- Removing an account deletes its token and every email fetched from it.
- **Settings → General → Reset all data** deletes every downloaded email, analysis, note, merge, connected account, token, setting and pending notification. You can also choose to remove the Google OAuth client and Anthropic key. Gmail itself is never modified: the app only has `gmail.readonly`.
