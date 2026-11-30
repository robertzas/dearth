# Google Calendar on a private Hub, step by step

This guide connects Google Calendar (and, if you like, Google Tasks) to a
Dearth Hub that stays on your home network. Nothing gets opened to the
internet: no port forwarding, no domain, no tunnel. Plan on about 15
minutes, once.

**How it stays private.** The Hub only makes outgoing calls to Google, the
way a browser does. Signing in needs one trick: when you allow access,
Google sends your browser to `http://localhost/dearth-oauth?code=…`. That
page doesn't load, because nothing answers there. You copy its address and
paste it into Dearth, and the Hub trades the one-time code for access.
Google never contacts the Hub.

**What you need**

- The Hub running, and an admin device paired to it. A phone or laptop
  with `http://<hub>:8080` open is easiest: step 4 copies an address out
  of a browser, which is fiddly on a wall display.
- A Google account for the Cloud project. Any account works; it doesn't
  have to be the one whose calendars you sync.

## 1. Make sure the Hub isn't set to a public address

From any computer on your network:

```bash
curl http://<hub>:8080/api/health
```

The reply should end in `"publicUrl":null`. If it shows an address such as
`https://dearth.example.com`, open the Hub's `.env`, delete the
`DEARTH_PUBLIC_URL=…` line (older copies of `.env.example` set that
placeholder) and restart the Hub:

```bash
docker compose up -d
```

Hubs released after 2026-11-30 ignore the placeholder by themselves and
log a warning, but remove the line anyway.

## 2. Make your own Google sign-in app (Google Cloud)

Google lets Dearth in only through an OAuth client that belongs to you.
It's free and takes no billing account. Open
[console.cloud.google.com](https://console.cloud.google.com), signed in to
your Google account.

1. **Create a project.** Use the project picker at the top → **New
   project**, name it `Dearth` → **Create**, then make sure it's the
   selected project.
2. **Enable the APIs.** Go to **APIs & Services → Library**, search for
   and **Enable** each one you want:
   - **Google Calendar API** (required).
   - **Google Tasks API**, to sync lists (Settings → Lists).
   - **Photos Picker API**, for Google Photos.
3. **Name the app.** Go to **Google Auth Platform**. If it says it isn't
   configured yet, click **Get started**: app name `Dearth`, your email
   as the support email, **External** as the audience, your email again
   as the contact, accept the policy → **Create**. (Otherwise set these in
   **Branding** and **Audience**.)
4. **Publish it.** In **Audience**, click **Publish app** and confirm, so
   the status reads **In production**. Don't skip this: Google ends a
   "Testing" app's sign-ins after 7 days and sync stops. You don't need
   Google's verification for a family; you'll just click past a warning
   once per account in step 4.
5. **Add the permissions.** In **Data Access → Add or remove scopes**,
   filter for and tick these, then **Update** and **Save**:
   - `…/auth/calendar.calendarlist.readonly` and `…/auth/calendar.events`
     (required).
   - `…/auth/calendar.app.created` and `…/auth/calendar.acls`, for the
     shared Family calendar Dearth offers to make.
   - `…/auth/tasks`, for list sync.
   - `…/auth/photospicker.mediaitems.readonly`, for Google Photos.
6. **Create the client.** In **Clients → Create client**:
   - Application type: **Web application**. Name: `Dearth Hub`.
   - Under **Authorized redirect URIs**, click **Add URI** and enter
     exactly `http://localhost/dearth-oauth` (`http`, no port, no
     trailing slash). Dearth shows the same address, with a Copy button,
     in step 3.
   - Leave **Authorized JavaScript origins** empty and click **Create**.
7. **Keep the client ID and secret.** Copy both now, or download the JSON.
   Google may not show the secret again. If it's lost, open the client and
   add a new secret.

## 3. Give the client to Dearth

On the admin device, open **Settings → Calendars → Set up Google
sign-in**. The sheet repeats the steps above and shows the redirect URI;
it should read `http://localhost/dearth-oauth`. If it shows an
`https://` address, go back to step 1.

Paste the **Client ID** (it ends in `.apps.googleusercontent.com`) and
the **Client secret** (it starts with `GOCSPX-`), then tap **Save**. The
Hub stores the secret encrypted with `dearth_key` and never sends it to a
display.

## 4. Connect a Google account

1. In **Settings → Calendars**, tap **Connect Google Calendar**, then
   **Open sign-in page**.
2. Pick the Google account whose calendars you want on the wall.
3. Google says **"Google hasn't verified this app"**. That's your own app
   from step 2: click **Advanced**, then **Go to Dearth (unsafe)**.
4. Allow access. If Google lists the permissions with checkboxes, tick
   them all (or **Select all**) and click **Continue**.
5. The browser lands on **"This site can't be reached"** (or "Unable to
   connect"). That's expected. Copy the **whole address** from the address
   bar. It starts with `http://localhost/dearth-oauth?` and includes
   `code=` and `state=`.
6. Back in Dearth, paste it into the box and tap **Connect**. A toast says
   **Connected you@gmail.com**.

The code works once and expires after 15 minutes. If anything goes wrong,
start again from **Connect Google Calendar**.

Repeat step 4 for each grown-up whose Google account should sync.

## 5. Pick the calendars

Their calendars appear under **Settings → Calendars** a moment later.
Turn off any you don't want on the wall, and choose the default calendar
for events added on a display. Dearth then offers to make a shared
**Family** calendar in Google (it asks for its extra permission at that
point); you can also do this later under **Add calendars**.

To sync lists too, open **Settings → Lists** and connect Google Tasks
there. It asks for one more permission the same way, ending again with a
pasted address.

For Google Photos, open **Settings → Photos → Add photos from Google
Photos**. The first time, it asks for the Google Photos permission the same
way. Then it shows a QR code: scan it with your phone, pick the photos in
Google Photos (up to 2,000 at a time) and tap **Done**. They reach the photo
frame within a few minutes. Google lets apps see only the photos you pick,
so new photos in an album don't come over by themselves. Pick again
(**Pick more from Google Photos**) whenever you want to add more.

## What syncs, and how fast

- Events added or edited on a display reach Google within a few seconds.
- Changes made in Google reach Dearth on the Hub's next check, every 10
  minutes. Instant updates would need Google to reach the Hub from the
  internet (below), which this setup avoids on purpose.

## If something goes wrong

| What you see | What to do |
|---|---|
| The browser goes to `https://dearth.example.com/…` or another address that isn't yours | The Hub has a placeholder `DEARTH_PUBLIC_URL`: do step 1. |
| `Error 400: redirect_uri_mismatch` | The client's redirect URI isn't exactly `http://localhost/dearth-oauth`. Fix it in **Clients**, wait a minute, start again. |
| `Error 403: access_denied` mentioning testers | The app is still in Testing: publish it (step 2.4). |
| "That address has no sign-in code" | You copied only part of the address, or the page before the redirect. Copy the whole address bar after allowing access. |
| "This sign-in link expired" | More than 15 minutes passed, the Hub restarted, or you pasted an older address. Start again. |
| "Sign-in was cancelled" | You clicked Cancel at Google. Start again and allow access. |
| "Google did not return offline access" | In your Google Account, open **Security → Third-party apps & services**, remove Dearth, then connect again. |
| Sync stopped after a week | The app was in Testing. Publish it, then connect each account again. |
| Saved a new client | Accounts connected through the old client stop syncing: connect them again. |

## Optional: instant updates from Google

Only if you already publish services over HTTPS (a reverse proxy or a
tunnel). Set `DEARTH_PUBLIC_URL` to the Hub's real public address, change
the client's redirect URI to `https://<your-domain>/api/oauth/google/callback`,
and restart the Hub. Sign-in then finishes in the browser with no copying,
and Google tells the Hub about changes as they happen. Publish only these
two paths, and keep the rest of the Hub on your network or VPN:

- `/api/webhooks/google/calendar`: each request is checked against a
  random token per calendar.
- `/api/oauth/google/callback`: it needs a one-time sign-in state that
  expires after 15 minutes.
