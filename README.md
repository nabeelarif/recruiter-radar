# Recruiter Radar

A native macOS app (SwiftUI, Swift 6, macOS 14+) that tracks job applications by reading recruiter emails from multiple Gmail accounts. Everything is stored locally. The app only talks to Gmail (read-only) and, for emails that pass a local pre-filter, the Anthropic API.

## What it does

- **Connects several Gmail accounts** (read-only). Each account has its own labels and an optional extra Gmail search.
- **Syncs** at launch, on a timer and with **Sync Now** (⌘R). The first sync covers your look-back window. After that the Gmail History API fetches only what's new. Big first syncs are paced under Gmail's per-user quota (≈250 messages/min) and resume if interrupted.
- **Detects recruiter mail in two steps:**
  1. A local pre-filter scores sender patterns (LinkedIn InMail vs. job alerts, ATS systems, calendar invites, staffing domains) and keywords (RTR, C2C, interview, Calendly/Teams/Zoom/Meet…). Most mail never leaves your Mac.
  2. Candidates are sent to Claude with a strict JSON schema. The app validates every answer itself and retries once with the error. Results are cached per message, so nothing is processed twice.
- **Groups emails into opportunities.** It links by Gmail thread, by the same recruiter re-pitching a similar role (including LinkedIn's shortened names), by a colleague at the same agency, and by direct-application ATS emails for the same company and role. Your own replies in those threads are fetched too.
- **Stages:** Outreach → Discussing → RTR → Submitted → Interview 1/2/3+ → Offer, plus Rejected, Withdrawn and Gone quiet. The stage is inferred from the emails and never moves backwards. Change it by hand from the stage menu or by dragging a card on the Dashboard board. A manual stage sticks until a newer email clearly moves things on.
- **Possible duplicates:** the same job pitched by different agencies is grouped with a confidence level. That means the same or a similar company + title + location, or, for "undisclosed client" roles, a similar role description. **Merge** or **These Are Different** is remembered.
- **Follow-ups:** an opportunity needs follow-up when you sent the last message, or an interview happened and nothing has arrived since, for N business days (default 5). It's *Gone quiet* after M days (default 21). Optional macOS notifications cover follow-ups (daytime only) and interviews tomorrow (at 6 pm the evening before).
- **Your edits are safe.** Notes, merges, splits and manual stages are stored separately and reapplied whenever opportunities are rebuilt.

## Project layout

```
RecruiterRadar.xcodeproj      Xcode project (folder-synced groups: new files are picked up automatically)
RecruiterRadar/               SwiftUI app: AppModel, NotificationService, Views/ (Dashboard, Opportunities, Settings, Components)
Packages/RecruiterRadarCore/  All logic + tests
  Settings/      AppSettings, settings store, Keychain secret store
  Auth/          PKCE, Google OAuth requests, loopback redirect server, token provider
  Gmail/         Gmail REST client, query builder, MIME/email parsing
  Networking/    HTTP client, retry/backoff policy, per-account quota budget
  Persistence/   SwiftData models + RadarStore (@ModelActor)
  Sync/          SyncEngine (full sync + History API)
  Detection/     PreFilter, EmailPreparer, ClaudeExtractor, ExtractionParser, ExtractionPipeline
  Opportunities/ Stage rules, Similarity, OpportunityBuilder/Matcher, DuplicateDetector, FollowUpRules, search/filters
  Notifications/ NotificationPlanner
  Tests/…/Fixtures  fixture emails (LinkedIn InMail + job alert, calendar invite, Teams invite, re-pitch, RTR, rejection, noise…) and Claude responses
Config/                       Entitlements (App Sandbox, outgoing network, loopback listener for OAuth)
scripts/                      Build/test helpers used by run.command
```

## Build & run

1. Open `RecruiterRadar.xcodeproj` in Xcode 16 or later (built with Xcode 27.2 / Swift 6.4, deployment target macOS 14).
2. Under *Signing & Capabilities*, pick your team. A free **Personal Team** works; the project is set to `9989MK255Q`.
3. Run the **RecruiterRadar** scheme.

From the command line:

```bash
cd Packages/RecruiterRadarCore && swift test --no-parallel            # core test suite
xcodebuild -project RecruiterRadar.xcodeproj -scheme RecruiterRadar \
  -destination 'platform=macOS' -allowProvisioningUpdates build      # app
```

`run.command` (double-click) runs the script named in `.rr/task` (`test`, `launch`, `diag`, `icon`) and writes `.rr/last.log`.

> If `xcode-select -p` points at CommandLineTools, the scripts set `DEVELOPER_DIR` to Xcode for you.
> The core tests run serially (`--no-parallel`) because SwiftData doesn't cope well with many in-memory containers being created concurrently.

## Google Cloud setup (one time)

1. Go to <https://console.cloud.google.com/> and **create a project** (e.g. "Recruiter Radar").
2. **Enable the Gmail API:** APIs & Services → Library → search "Gmail API" → Enable.
3. **Configure the OAuth consent screen** (Google Auth Platform → Branding / Audience):
   - User type: **External**. ("Internal" is only available to Google Workspace organisations.)
   - App name and support email: anything you like.
   - Data access / scopes: add `https://www.googleapis.com/auth/gmail.readonly`.
   - Audience → **Test users**: add **every Gmail address** you'll connect (both now, plus any you add later).
4. **Create the client:** Clients → Create client → Application type **Desktop app** → Create. Copy the **Client ID** and **Client secret**.
5. In Recruiter Radar → **Settings → API Keys**, paste the Client ID and Client secret and click Save. Both go into your macOS Keychain.
6. **Settings → Accounts → Add Gmail Account…** opens your browser. Pick the account, approve read-only access, and you'll be sent back to the app (via a loopback redirect on `127.0.0.1`).

### Publishing status and the 7-day token caveat

While the consent screen's publishing status is **Testing**, Google expires refresh tokens after **7 days**. When that happens, the account shows an orange dot and **Sign In Again**. Re-authorising takes one click and keeps all local data.

`gmail.readonly` is a *restricted* scope. Moving the app to **In production** for external users requires Google's verification, including a security assessment. For a personal tool, staying in Testing and re-signing weekly is the practical option.

### How the OAuth flow works

Installed-app flow with PKCE (S256). The app opens a one-shot listener on `127.0.0.1:<random port>`, sends you to Google with `access_type=offline`, receives the code on the loopback redirect, and exchanges it for tokens. Only the **refresh token** is stored (Keychain). Access tokens stay in memory.

## Anthropic API key

Settings → API Keys → Anthropic → paste your key from <https://console.anthropic.com/> and Save (stored in Keychain). The model is configurable (default `claude-sonnet-5-5`).

## Troubleshooting

| Symptom | Fix |
|---|---|
| "Recruiter Radar wants to use your confidential information…" after every build | Sign with a team (see Build & run) and click **Always Allow** once. Ad-hoc builds change identity every time. |
| An account shows an orange dot / **Sign In Again** | The refresh token expired or was revoked. This happens every 7 days while the consent screen is in *Testing*. Sign in again; local data is kept. |
| "Gmail rate limit — resuming at …" | Normal on a big first sync. The app waits and continues by itself. Turning on *Only download job-related mail* (Settings → General) makes first syncs much smaller. |
| Emails "couldn't be analysed" | Check the Anthropic key and model in Settings → API Keys. Configuration errors stop the run early and don't use up retries; other failures are retried on the next sync (up to 3 times). |
| Nothing appears for an account | Check its labels / extra query in Settings → Accounts, and the look-back window. |

## Privacy

- All data is stored locally in the app's sandbox container (SwiftData).
- Only emails that pass the local pre-filter are sent to Claude, as subject, sender, date and a truncated plain-text body.
- Your own sent mail is never sent to Claude.
- Removing an account deletes its token and every email fetched from it.
- **Settings → General → Reset all data** deletes every downloaded email, analysis, note, merge, connected account, token, setting and pending notification. You can also choose to remove the Google OAuth client and Anthropic key. Gmail itself is never modified: the app only has `gmail.readonly`.
