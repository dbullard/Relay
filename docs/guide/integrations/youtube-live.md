# YouTube Live: monitor stream health and viewers

Monitor viewer count, broadcast status, and stream health for a live broadcast from your dashboard.

> [!WARNING]
> The YouTube Live Stream Monitor is a Preview feature (turn on **Settings → Preview Features** and restart), and needs your own Google OAuth client ([setup steps](../../INTEGRATIONS.md#youtube-stream-monitor)). Test it before you rely on it in a live show.

Keep an eye on your live broadcasts directly from your dashboard, so you can confirm your stream is healthy and see how many people are watching.

## Setup

1. Add a **YouTube Live Stream Monitor** module to a tile.
2. In the inspector, authenticate Relay with your Google/YouTube account.
3. Use the broadcast picker to select your active or upcoming stream.

## Features

- **Viewers:** Concurrent viewers while the broadcast is live.
- **Broadcast status:** Whether the broadcast is upcoming, live, or complete.
- **Stream health:** YouTube's health rating for the incoming stream (good, OK, bad, or no data), and the first configuration issue YouTube reports, if any.
- **Refresh rate:** Set **Poll every** in the inspector, from 10 to 60 seconds. Faster polling uses more of your Google API quota.
- **Open in YouTube:** The **Open** button opens the broadcast's watch page.
- **Fast loading:** The broadcast picker loads results quickly and filters out streams that have already ended.
- **Persistence:** Your previously selected broadcast stays in the picker even if it momentarily drops from the active results list.

## Limits

- The broadcast picker lists broadcasts on the channel you signed in with (up to 50). Broadcasts on a Brand Account you manage don't appear unless you sign in as that Brand Account.
- Likes, chat activity, and incoming bitrate aren't shown.
