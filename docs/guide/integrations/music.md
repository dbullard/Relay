# Music: control Spotify and Apple Music from Relay

Play, pause, skip, set the volume and fade walk-in or background music from a dashboard tile, a Button tile or an automation.

> [!WARNING]
> The **Music Player** tile carries a Preview badge: it is new and hasn't been tested much in real services yet. It's available without turning on Preview features. Test it in your own setup before you rely on it in a live show.

## Two ways to control music

Relay has three players, set up under **Settings → Music**:

| Player | Where the music plays | What it needs |
|---|---|---|
| **Spotify** | The Spotify app on the Mac running Relay | Spotify open on that Mac, and the macOS Automation permission |
| **Apple Music** | The Music app on the Mac running Relay | Music open on that Mac, and the macOS Automation permission |
| **Spotify account** | Spotify on another computer (or phone), through Spotify Connect | Your own Spotify developer app, a Spotify Premium account, and Spotify open on the other computer, signed in to the same account |

Apple Music can only be controlled on the Mac running Relay: Apple offers no way to control it on another computer.

## On this Mac: Spotify or Apple Music

There is nothing to sign in to. The first time Relay controls the app, macOS asks whether Relay may control it.

1. Open **Settings → Music**. Under **On This Mac**, each app shows its status: **Not installed**, **Not open**, **Not allowed yet** or **Allowed**.
2. If the app isn't open, choose **Open Spotify** (or **Open Music**).
3. Choose **Allow Control**, then **OK** in the macOS prompt.

If you chose **Don't Allow** earlier, the row says **Turned off in System Settings**. Choose **Open System Settings** and turn on the app under **Relay** in **Privacy & Security → Automation**.

## On another computer: the Spotify account player

Use this when the music plays from a different computer than the one running Relay, for example a hallway PC.

Relay is open source and ships no Spotify credentials, so each church registers its own free Spotify developer app once. See also [Integrations that need your own credentials](../../INTEGRATIONS.md#spotify).

### Register your Spotify developer app

1. Sign in at [developer.spotify.com](https://developer.spotify.com/dashboard) with any Spotify account and create an app. Under the APIs it uses, tick **Web API**.
2. Add this **Redirect URI** to the app exactly: `app.relay.spotify://callback`. Relay shows it under **Settings → Music → Spotify developer app**, with a **Copy** button.
3. Under **User Management**, add the email of the Spotify account the music computer uses. A new Spotify app is in development mode, which only lets the accounts listed there sign in.
4. Copy the app's **Client ID**. No client secret is used.

### Sign in and pick the computer

1. In Relay, open **Settings → Music**, expand **Spotify developer app** and paste the **Client ID**.
2. Choose **Sign In…** and sign in as the account the music computer uses.
3. Open Spotify on the music computer, signed in to the same account.
4. Under **Computer**, choose that computer, or leave **Whichever is playing** to control whichever device is active. Choose the refresh button if it isn't listed yet.

The sign-in is stored in your Keychain. Spotify Connect only controls a device where Spotify is open, and playback control needs Spotify Premium.

## The Music Player tile

Add **Music Player** from the **Audio** category in the module picker. In the tile's settings:

- **Player:** Spotify or Apple Music on this Mac, or the Spotify account.
- **Album art**, **Volume slider** and **Fade Out button:** show or hide each.
- **Playlists menu:** for Apple Music and the Spotify account, a menu that starts one of the account's playlists from the tile.
- **Fade length:** how long the tile's **Fade Out** takes. Fade Out fades to silence, pauses, then puts the volume back so the next Play isn't silent. Press it again during a fade to stop the fade.
- **Allow while editing:** the controls work only in Live Mode unless you turn this on.

The tile shows the song, artist, artwork and whether it's playing, paused or fading. With the Spotify account player it also shows which playlist the song is playing from. When a player isn't ready, the tile says why and offers the one button that fixes it, such as **Allow Control** or **Open Music Settings…**.

## Music commands in Button tiles and automations

A Button tile action and the **Music Player** action node in [Automation View](../dashboards/automation.md) send the same commands:

- **Play**, **Pause**, **Play/Pause**, **Next Track**, **Previous Track**
- **Play Playlist, Album or Track:** Spotify players take a link: in Spotify, choose **Share → Copy link to playlist** (or album, or song) and paste it. The Spotify account player can also pick from the account's playlists. Apple Music plays one of the Music app's playlists on this Mac. It starts from the beginning.
- **Set Volume**, **Fade to Volume**
- **Fade Out and Pause:** optionally puts the volume back after pausing.
- **Play and Fade In:** sets the volume to 0, plays, then fades up.
- **Shuffle On/Off**, **Repeat On/Off**

The **Music Player** trigger fires when the player's **Track Changed**, **Playback Started**, **Playback Paused or Stopped**, or **Player Closed or Offline**.

## Shared values

Each player publishes [shared values](../dashboards/variables.md), named with its prefix (`spotify`, `apple_music` or `spotify_account`):

- `…_connected`, `…_playing`, `…_state` and `…_volume`
- `…_title`, `…_artist`, `…_album` and `…_now_playing`, while something is loaded
- `…_playing_from`: the playlist's name, with the Spotify account player

## Limits

- Playlists: the Spotify account player lists the account's own playlists and the ones it follows (up to 200). Spotify only shows the full track list for playlists the account owns or collaborates on; followed playlists can still be played.
- If you signed in before playlists were supported, sign in again so Relay may read them.
- Spotify on this Mac can't list playlists: play one by pasting its link.
- On iPad, only the Spotify account player works. The apps on a Mac can't be controlled from an iPad.

## Related

- [Audio modules](../dashboards/modules/audio-visual.md#music-player-preview)
- [Action nodes](../dashboards/nodes/actions.md#music-player) and [trigger nodes](../dashboards/nodes/triggers.md#music-player)
- [Permissions](../app/permissions.md)
