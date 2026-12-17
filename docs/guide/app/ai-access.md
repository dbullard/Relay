# AI Access: ask an AI app about your dashboard

AI Access lets an AI app on your Mac, such as Claude, look at Relay and answer questions about it: why a tile is blank, what an automation does, or why an alert didn't fire on Sunday. It is a Preview feature on Relay for Mac, and it's off until you turn it on.

## What it can and can't do

An AI app can look at:

- your tabs and tiles, and which device and channel each one shows
- your automations: each trigger, the steps after it, and their settings
- the devices Relay knows and whether each is answering
- live values, such as a mic's battery
- the automation history (see [below](#automation-history))

It can't change or control anything. It can't send a command, fire a trigger, edit a tile or turn Live Mode on. When something needs changing, it tells you what to change.

It also doesn't add any traffic to your network. It reads only what Relay already knows, and never connects to a device.

## What leaves your Mac

Relay itself sends nothing. It answers the AI app on your Mac, and **that app sends what it reads to the company that makes it**, the same as anything else you show it. Check that company's privacy terms if that matters to you.

While AI Access is on, any program running under your Mac login could ask Relay the same questions. Other people on your network, and other users of the Mac, can't.

| Always visible | Only if you turn it on | Never shared |
|---|---|---|
| Names you typed into tabs, tiles, automations and devices; device models and whether they're online; settings such as a battery limit | People's names, device addresses, and the text of messages, rundowns and transcripts | Passwords, sign-ins and keys |

Names you typed are always visible, so if you've named a tile after a person, the AI app sees that name.

## Turn it on

1. Open `Relay > Settings` and choose **AI Access**.
2. Turn on **Let AI apps on this Mac read Relay**.
3. Under **Also share**, turn on only what you need. Anything left off shows up as "hidden".

These settings belong to this Mac. They aren't saved in dashboard files, so opening someone else's dashboard can't turn them on.

## Connect Claude

Relay must be in your Applications folder first.

**Claude Code**

1. Under **Connect an app**, click **Copy** next to Claude Code.
2. Paste it into Terminal and press Return.
3. Start Claude Code again if it was open.

**Claude desktop app**

1. Click **Copy** next to Claude desktop app.
2. In Claude, open `Settings > Developer` and click **Edit Config**. It shows you a file named `claude_desktop_config.json`.
3. Open the file in a text editor, paste, and save. If the file already lists other `mcpServers`, add only the `"relay"` part to that list.
4. Quit and reopen Claude.

Other AI apps that can start a local MCP server work too. Give them the command `/Applications/Relay.app/Contents/Helpers/relay-mcp`.

Keep Relay open while you ask. The AI app can't open it for you.

## Questions to try

- "What's wrong with my Relay dashboard?"
- "Why is the tile on my Wireless tab blank?"
- "Why didn't my battery alert fire on Sunday morning?"
- "Walk me through what happens when the timer trigger fires."
- "Which automations use the stage console?"

Give it a time when you ask about something that happened. If you have both a wireless trigger and alerts in a Wireless Overview tile, say which one you mean.

## See what was asked

**Recent requests** on the same page lists the last questions AI apps asked: when, which app, what about, and how much Relay sent back. The list is cleared when you quit Relay.

## Automation history

Relay notes when your automations ran, whether each action was sent, and why not if it wasn't. It also notes when Relay and Live Mode were on, which is often the answer to "why didn't it fire?". It does this whether or not AI Access is on, so the history is there when you need it.

- It stays on this Mac, for 14 days.
- It doesn't include device names, addresses or message text.
- Checks made by a Value trigger aren't recorded, only the times it fired.
- If another computer runs the automations, the history is on that computer. Ask there.

To delete it, click **Clear History…** and confirm. Your automations aren't changed, and Relay keeps recording new runs.

## During a service

Relay answers more slowly in Live Mode, so that questions can't get in the way of the show. If an AI app asks too often, it is told to wait a minute.

## Turn it off

Turn off **Let AI apps on this Mac read Relay**. It takes effect at once. To disconnect Claude as well, run `claude mcp remove --scope user relay` in Terminal for Claude Code, or delete the `"relay"` part from the Claude desktop app's file.

## Troubleshooting

### What the AI app may tell you

| Message | What to do |
|---|---|
| Relay isn't open on this Mac. | Open Relay and ask again. |
| AI Access is off. | Turn it on in `Relay > Settings > AI Access`. |
| Relay was updated. | Quit and reopen the AI app. |
| Relay is busy. | Wait a moment and ask again. |
| Relay is in Live Mode, so it answers more slowly. | Wait a minute. |

### Claude doesn't mention Relay at all

- Quit and reopen Claude after connecting it.
- If you moved Relay since you connected Claude, click **Copy** again and redo the steps. The copied text contains Relay's location.
- In Claude Code, type `/mcp` to see whether `relay` is connected.

### The page says "Another copy of Relay is open"

Only one copy can answer AI apps. Quit the other one, then click back into this one.

### An answer looks wrong

An AI app can misread what Relay tells it. Check the tile or automation yourself before you change anything, and [open an issue](https://github.com/dbullard/Relay/issues/new/choose) if Relay gave it wrong facts.
