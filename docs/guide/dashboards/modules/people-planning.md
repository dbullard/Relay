# People & Planning Modules

Modules for integrating Planning Center, Rosters, and assigning team members.

These modules help you manage people, roles, and service plans directly from your dashboard.

## Planning Center

The Planning Center module connects to your PCO account to display service rundowns. It updates automatically as your plans change, ensuring operators always see the latest schedule.

### Setup
1. Ensure your Planning Center account is connected in `Relay > Settings` → **Planning Center**.
2. Add the **Planning Center** module to a tile.
3. Select the Service Type and the specific Plan you want to monitor.

### Features
- **Live Tracking:** Highlights the current live item in the rundown.
- **Auto-Update:** Changes made in Planning Center are reflected on the dashboard automatically.
- **Timing:** Displays scheduled lengths and actual running times for items.

### Rundown layout
In the tile's settings you choose which columns show and how the rundown fits the tile:

- **Columns:** turn columns on or off and drag them into any order. Besides Time, Item, Leader, Key, Type, Length, Arrangement, BPM, CCLI, Sequence, Notes and My notes, you can show the item's **Description**, the **People** assigned to it with their positions, the song's **Author**, and its **Meter**.
- **Column width:** each column is **Fixed** (the width you drag it to), **Fit** (as wide as its widest content) or **Fill** (takes the room the other columns leave). Long text can wrap instead of being cut off.
- **Row spacing:** **Comfortable** or **Compact**.
- **Section headers:** **Full row**, **Compact** or **Hidden**.
- **When items don't fit:**
  - **Shrink:** text shrinks down to the smallest size you set, then the last items are counted as "+N more".
  - **Scroll:** text stays full size and the list scrolls in Live Mode, keeping the current item in view.
  - **Start at current item:** items before the current one drop off, so the next items always show. This needs a current item marker; without one the whole rundown shows.

---

## Planning Center LIVE

Follows the tab's plan in Planning Center LIVE: the item that's on now, a countdown, what's next and how the service is running against time. It reads LIVE through the Planning Center API with your sign-in, so there's no web page to log into. It only follows LIVE unless you turn on its Next and Back buttons.

### Setup
1. Connect Planning Center in `Relay > Settings` → **Planning Center**.
2. Choose the Service Type and Plan in the tab's settings.
3. Add the **Planning Center LIVE** module to a tile.

### Features
- **Countdown:** Count down the item's full planned length, to its planned end time in this service, or to the time it must end for the whole service to finish on time. The countdown turns orange in the warning window you choose, then red and counts up once the item runs over. An item with no planned length counts up instead.
- **Next item, service clock and who's running LIVE:** Each can be turned off. Short tiles drop the item description first, then the service clock, then the next item.
- **Next and Back buttons:** Off until you turn them on under **Control** in the tile's settings. They work in Live Mode.
  - **Control:** One person controls LIVE at a time. The tile says who, with **Take control** if your Planning Center account is allowed to. Relay never takes control by itself, and asks first if it would take it from someone. The raised-hand button releases it.
  - **Moving on:** **Next** names the item it goes to. If LIVE moved since the tile last showed it, or your connection was too slow, the press is ignored and the tile says why.
  - **Automations:** [LIVE item changed](../nodes/triggers.md) triggers fire once Planning Center confirms the move, including when you press Back. If you press Next twice within a trigger's cooldown (2 seconds by default), that trigger fires only for the first.
  - **Who can use it:** Administrators, editors, and people given LIVE control in the service type's settings. Only administrators can take control from someone else.
- **Updates:** Relay checks LIVE every 2–10 seconds (5 by default), while the countdown ticks every second. Every tile, trigger and value on one Mac shares a single check per plan, checks less often while LIVE isn't running, and slows down when Planning Center asks it to.
- **Values:** While a plan is followed, its tab publishes `planningcenter:<tab>:live:` values: `running`, `current_title`, `current_type`, `next_title`, `controller`, `service_time`, `remaining`, `remaining_seconds`, `elapsed_seconds`, `overrun` and `drift_seconds`.

---

## PCO Team Assignments

This module surfaces the people scheduled in Planning Center for specific roles.

### Setup
1. Add the **PCO Team Assignments** module to a tile.
2. Select the specific Plan and the Teams/Roles you want to display.

### Features
- **Visual Breakdown:** Clearly see who is serving in what capacity.
- **Confirmation Status:** Displays whether a team member has accepted, declined, or not yet responded to their scheduling request.

---

## Roster Team Assignments

If you aren't using Planning Center, Relay's built-in Rosters let you build your own teams locally.

### Setup
1. Click the **Rosters** button in the toolbar at the top of the dashboard window, then create a Roster and add members there.
2. Add the **Roster Team Assignments** module to a tile and select your Roster. The tile settings also have an **Open Rosters…** link.

### Features
- **Local Control:** Manage your teams entirely offline without relying on external APIs.
- **Dynamic Updates:** Changes to the Roster are immediately reflected on the dashboard.
- **Import:** Instead of entering members by hand, import a CSV, plain text, or (on Mac) Excel `.xlsx` file from the Rosters Manager's Import button. Choose **Replace** to overwrite the current roster or **Append** to add to it. Imports are capped at 12 columns and 250 rows per roster.

---

## Person

The Person module is a flexible tile that displays a specific role or individual.

### Setup
1. Add the **Person** module to a tile.
2. Manually assign a person, or link the module to a Picker for dynamic assignment.

### Features
- **Dynamic Roles:** Perfect for static positions (e.g., "Camera 1 Operator") that change hands week to week.
- **Wireless linking:** A person's assignment can carry a direct link to a specific wireless channel — not just a label. The assignment stores the wireless vendor (Shure or Sennheiser), the device, and the exact channel index, so the Person tile and the wireless channel it's tied to stay in sync automatically as assignments change.
- **PCO fields:** When sourced from Planning Center, a Person tile can show the assignment's position name, team name, and assignment slot — the team name and a small PCO badge can each be toggled on or off independently.
- **Photo styling:** Show or hide the photo background entirely, offset it within the tile, and set an overlay opacity so name/role text stays readable over a photo.
- **Header position:** Place the name/role/initials block at the top of the tile (default) or as a footer at the bottom.
- **Automation Ready:** You can update the person displayed in this module via automation workflows.
