using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>Settings for the wireless and mixer modules.</summary>
internal sealed partial class ModuleCards
{
    private const string DevicesPage = "External Devices";

    private IReadOnlyList<DeviceProfile> Devices(string kind) => [.. Gear.Connections.Devices.Where(d => d.Kind == kind)];

    // Shure and Sennheiser

    public Control[] Shure(ModuleModel module)
    {
        var edit = Beside(module, "Shure", "shureConfig");
        var config = module.Json.Obj("shureConfig");
        bool On(string key, bool usual = true) => config?.Bool(key) ?? usual;
        var channels = Devices(DeviceProfile.Shure).SelectMany(d => Enumerable.Range(1, d.Channels).Select(n => (Device: d, Channel: new ChannelRef(d.Id, n)))).ToList();
        var chosen = ChannelRef.From(config?.Obj("selectedChannel"));
        var picked = channels.FirstOrDefault(c => chosen is { } r && Json.SameId(c.Device.Id, r.DeviceId) && c.Channel.Channel == r.Channel).Device;
        var source = Ui.Card("Channel", Source("Source", [.. channels.Select(c => ($"{c.Device.Id}|{c.Channel.Channel}", c.Device.ChannelLabel(c.Channel.Channel)))], $"{chosen?.DeviceId}|{chosen?.Channel}",
            "No Shure channels yet. Add a Shure receiver or transmitter to pick one.", DevicesPage, id => edit.Set("selectedChannel", channels.First(c => $"{c.Device.Id}|{c.Channel.Channel}" == id).Channel.ToJson())));
        if (channels.Count == 0) return [source];
        bool offNetwork = picked?.Model?.Id == "PSM900", iem = picked?.Model?.Id is "PSM900" or "P10T";
        return
        [
            source,
            Ui.Card("Display", edit.Toggle("Show channel name", "showChannelName", On("showChannelName")), edit.Toggle("Show device name", "showDeviceName", On("showDeviceName")),
                offNetwork ? null : edit.Toggle("Show IP:Port", "showIPPort", On("showIPPort", false)),
                offNetwork ? null : edit.Toggle("Show frequency", "showFrequency", On("showFrequency")),
                iem ? null : edit.Toggle("Show battery level", "showBattery", On("showBattery")),
                offNetwork ? null : edit.Toggle(iem ? "Show RF status" : "Show RF strength", "showRFStrength", On("showRFStrength")),
                offNetwork ? null : edit.Toggle("Show audio meter", "showAudioMeter", On("showAudioMeter"))),
        ];
    }

    public Control[] Sennheiser(ModuleModel module)
    {
        var edit = Beside(module, "Sennheiser", "sennheiserConfig");
        var config = module.Json.Obj("sennheiserConfig");
        bool On(string key, bool usual = true) => config?.Bool(key) ?? usual;
        var running = Gear.Sennheiser.Running.ToList();
        SennheiserState? State(DeviceProfile d) => running.FirstOrDefault(r => Json.SameId(r.DeviceId, d.Id))?.State;
        var channels = Devices(DeviceProfile.Sennheiser).SelectMany(d => Enumerable.Range(1, Math.Max(d.Channels, State(d)?.Channels.Select(c => c.Number).DefaultIfEmpty().Max() ?? 0))
            .Select(n => (Id: $"{d.Id}|{n}", Device: d, Number: n))).ToList();
        string? device = config?.Str("externalDeviceID");
        void Pick(string id)
        {
            var c = channels.First(c => c.Id == id);
            session.Edit("Change Sennheiser Settings", () =>
            {
                var s = module.Config("sennheiserConfig");
                (s["externalDeviceID"], s["channelIndex"]) = (c.Device.Id, c.Number);
                // A Spectera numbers its channels as they come, so the channel's own id is kept too.
                if (State(c.Device)?[c.Number]?.RemoteId is { } remote) s["channelRemoteID"] = remote;
                else s.Remove("channelRemoteID");
            }, All, "channel-" + module.Id);
        }
        return
        [
            Ui.Card("Channel", [.. Source("Channel", [.. channels.Select(c => (c.Id, $"{c.Device.Name} — {State(c.Device)?[c.Number]?.Name ?? $"CH {c.Number}"}"))], $"{device}|{config?.Int("channelIndex") ?? 1}",
                "No Sennheiser receivers yet. Add one to pick a channel.", DevicesPage, Pick), device is null ? null : Note("How often the receiver is checked is set on the receiver in External Devices.")]),
            Ui.Card("Display", edit.Toggle("Show channel name", "showChannelName", On("showChannelName")), edit.Toggle("Show device name", "showDeviceName", On("showDeviceName")),
                edit.Toggle("Show IP:Port", "showHost", On("showHost", false)), edit.Toggle("Show frequency", "showFrequency", On("showFrequency")), edit.Toggle("Show battery level", "showBattery", On("showBattery")),
                edit.Toggle("Show RF strength", "showRF", On("showRF")), edit.Toggle("Show audio meter", "showAudio", On("showAudio"))),
        ];
    }

    // Shure Overview

    private readonly HashSet<string> openNames = [];

    public Control[] Overview(ModuleModel module)
    {
        var s = new OverviewSettings(module.Json.Obj("shureOverviewConfig") ?? []);
        var edit = Beside(module, "Shure Overview", "shureOverviewConfig");
        Control Number(string label, string key, int value, int min, int max, string unit) =>
            Ui.Setting(label, Ui.Row(6, Ui.Number(label, value, min, max, v => edit.Set(key, (int)Math.Round(v))), Ui.Text(unit, 12, 400, Ui.Secondary)));

        var devices = new List<Control?>
        {
            edit.Toggle("Include Sennheiser", "includeSennheiser", s.IncludesSennheiser),
            edit.Choice("Show", "deviceScope", [("allShureDevices", s.IncludesSennheiser ? "All devices" : "All Shure devices"), ("selectedDevices", "Selected devices")], s.AllDevices ? "allShureDevices" : "selectedDevices"),
        };
        var all = Gear.Connections.Devices.Where(d => d.Kind == DeviceProfile.Shure || s.IncludesSennheiser && d.Kind == DeviceProfile.Sennheiser).ToList();
        if (all.Count == 0) devices.AddRange(Source("Device", [], null, "No wireless receivers yet.", DevicesPage, _ => { }));
        if (!s.AllDevices)
            foreach (var device in all)
                devices.Add(Ui.Setting(device.Name, Ui.Switch(device.Name, s.DeviceIds.Any(id => Json.SameId(id, device.Id)), on =>
                    edit.Set("selectedDeviceIDs", new JsonArray([.. s.DeviceIds.Where(id => !Json.SameId(id, device.Id)).Concat(on ? [device.Id] : []).Select(id => (JsonNode)id!)])))));
        if (s.IncludesSennheiser) devices.Add(Note("Preview: not yet tested with real Sennheiser receivers. Battery, RF and on/off may read wrong."));

        var cards = new List<Control>
        {
            Ui.Card("Devices", [.. devices]),
            Ui.Card("Layout", Ui.Setting("Style", Ui.Segments([("list", "List", ""), ("cards", "Cards", "")], s.Cards ? "cards" : "list", v => edit.Set("displayStyle", v))),
                s.Cards ? Ui.Setting("Card size", Ui.Segments([("small", "Small", ""), ("medium", "Medium", ""), ("large", "Large", "")], s.CardSize, v => edit.Set("cardSize", v))) : null,
                edit.Choice("Opens on", "defaultTab", [("auto", "Auto"), ("mics", "Mics"), ("iems", "IEMs")], s.Tab),
                edit.Choice("Sort by", "sortOrder", [("severity", "Severity"), ("deviceChannel", "Device and channel"), ("name", "Name"), ("battery", "Battery"), ("rf", "RF")], s.Sort)),
            Ui.Card("Display", edit.Toggle("Hide offline channels", "hideOfflineChannels", s.HidesOffline), edit.Toggle("Show frequency", "showFrequency", s.ShowsFrequency), edit.Toggle("Show device name", "showDeviceName", s.ShowsDevice),
                edit.Toggle("Show summary status chips", "showSummaryStatusChips", s.ShowsChips), edit.Toggle("Show channel status pill", "showChannelStatusPill", s.ShowsPill),
                edit.Toggle("Show last updated time", "showLastUpdatedTimestamp", s.ShowsUpdated),
                Ui.Setting("Audio activity", Ui.Choice("Audio activity", [(0, "Off"), (1, "Signal light"), (2, "Meter")], s.Audio, v => edit.Set("audioActivityMode", v)))),
            Ui.Card("Warning levels", Number("Low battery", "lowBatteryWarningPercent", s.LowBattery, 1, 99, "%"), Number("Critical battery", "criticalBatteryPercent", s.CriticalBattery, 1, 99, "%"),
                Number("Low RF", "lowRFWarningThreshold", s.LowRf, 0, 5, "bars"), Number("Critical RF", "criticalRFThreshold", s.CriticalRf, 0, 5, "bars"),
                Number("Stale timeout", "staleTelemetryTimeoutSeconds", (int)Math.Round(s.StaleAfter), 2, 90, "s"), Note("A channel with no update for the stale timeout shows as stale.")),
        };
        if (s.Devices(Gear.Connections.Devices) is { Count: > 0 } shown) cards.Add(ChannelNames(module, s, shown));

        cards.Add(Ui.Card("Alerts", edit.Toggle("Alert me when a channel needs attention", "alertsEnabled", s.Alerts),
            !s.Alerts ? null : edit.Toggle("Play a sound", "alertSoundEnabled", s.AlertSound), !s.Alerts ? null : edit.Toggle("Battery low or critical", "alertOnBattery", s.AlertsBattery),
            !s.Alerts ? null : edit.Toggle("RF critical, interference or encryption mismatch", "alertOnRF", s.AlertsRf), !s.Alerts ? null : edit.Toggle("Receiver loses connection", "alertOnConnectionLost", s.AlertsLost),
            !s.Alerts ? null : edit.Toggle("Battery won't last the service", "alertOnServiceShortfall", s.AlertsShort, s.ServiceSource != "off"),
            Note("Alerts use the warning levels above and run while this tile is live. Each problem alerts once, and again if it gets worse.")));

        bool times = s.ServiceSource == "fixedTime";
        TimePicker? end = null;
        if (times)
        {
            end = new TimePicker { SelectedTime = TimeSpan.FromMinutes(s.ServiceEnd), HorizontalAlignment = HorizontalAlignment.Right, MinWidth = 0 };
            AutomationProperties.SetName(end, "End time");
            end.SelectedTimeChanged += (_, e) => { if (e.NewTime is { } t && (int)t.TotalMinutes != s.ServiceEnd) edit.Set("serviceEndMinutesAfterMidnight", (int)t.TotalMinutes); };
        }
        cards.Add(Ui.Card("Battery check", edit.Choice("Service ends", "serviceCheckSource", [("planningCenter", "From Planning Center"), ("fixedTime", "At a set time"), ("off", "Off")], s.ServiceSource),
            end is null ? null : Ui.Setting("End time", end), s.ServiceSource == "off" ? null : Number("Spare time", "batteryReserveMinutes", s.Reserve, 0, 120, "min"),
            s.ServiceSource == "off" ? null : Note((times ? "" : "Uses the service times of this tab's Planning Center plan. ") + "Receivers that only report a battery percentage can't be checked.")));
        cards.Add(Ui.Card("Frequency check", edit.Toggle("Check frequencies for conflicts", "frequencyCheckEnabled", s.ChecksFrequencies),
            s.ChecksFrequencies ? Number("Minimum spacing", "minimumChannelSpacingKHz", s.Spacing, 100, 1000, "kHz") : null, s.ChecksFrequencies ? Number("Intermod margin", "intermodMarginKHz", s.Margin, 25, 500, "kHz") : null,
            Note("Flags channels set too close together, and two transmitters whose third-order intermod (2 × f1 − f2) lands on another channel. Lower the spacing for receivers in high-density mode. This checks the current plan; it doesn't scan the room.")));
        cards.Add(ChargerCard(module, s, edit));
        return [.. cards];
    }

    private Border ChannelNames(ModuleModel module, OverviewSettings s, IReadOnlyList<DeviceProfile> devices)
    {
        bool open = openNames.Contains(module.Id);
        var fold = Ui.Button(Ui.Row(8, Ui.Icon(open ? Icons.ChevronDown : Icons.ChevronRight, 12, Ui.Secondary), Ui.Text(open ? "Hide channels" : "Show channels")), () =>
        {
            if (!openNames.Remove(module.Id)) openNames.Add(module.Id);
            refresh();
        });
        (fold.Padding, fold.HorizontalAlignment) = (new(2), HorizontalAlignment.Left);
        var rows = new List<Control> { fold };
        // Names come from the Person tiles, as on the Mac.
        var people = context.File()?.Tabs.SelectMany(t => t.Tiles).SelectMany(t => t.Modules).Where(m => m.Type == "person").Select(m => m.Settings.Str("name")?.Trim() ?? "").Where(n => n.Length > 0).Distinct().ToList() ?? [];
        if (open)
            foreach (var device in devices)
                for (int channel = 1; channel <= device.Channels; channel++)
                {
                    string key = OverviewSettings.NameKey(device.Name, channel), own = device.IemName(channel) ?? device.HeardName(channel) ?? $"CH {channel}";
                    string? given = s.GivenName(device.Name, channel, $"{device.Id}-{channel}");
                    bool custom = s.Json.Obj("channelPersonAssignments")?.Str(key) == OverviewSettings.Custom || given is not null && !people.Contains(given);
                    void Give(string? person, string? name, SessionChange kind = All) => session.Edit("Change Shure Overview Settings", () =>
                    {
                        var config = module.Config("shureOverviewConfig");
                        foreach (var (list, value) in new[] { ("channelPersonAssignments", person), ("customChannelNames", name) })
                        {
                            if (config.Obj(list) is not { } names) config[list] = names = [];
                            if (value is null) names.Remove(key);
                            else names[key] = value;
                        }
                    }, kind, $"{key}-{module.Id}");

                    var choices = new List<(string, string)> { ("", "Channel name") };
                    choices.AddRange(people.Select(p => (p, p)));
                    choices.Add((OverviewSettings.Custom, "Custom"));
                    var pick = Ui.Choice($"Name for {own}", choices, custom ? OverviewSettings.Custom : given ?? "", v => Give(v.Length == 0 ? null : v, v == OverviewSettings.Custom ? given ?? "" : null));
                    pick.MaxWidth = 160;
                    rows.Add(Ui.Split(Ui.Column(2, Ui.Text(own), Ui.Text(device.Name, 11, 400, Ui.Secondary)), pick));
                    if (custom) rows.Add(Ui.Field($"Custom name for {own}", given ?? "", v => Give(OverviewSettings.Custom, v, SessionChange.Content), "Custom name"));
                }
        rows.Add(Note("Show a person from the dashboard, or your own name, instead of the receiver's channel name."));
        return Ui.Card("Channel names", [.. rows]);
    }

    private Border ChargerCard(ModuleModel module, OverviewSettings s, Editor edit)
    {
        void Change(Action<JsonArray> change, SessionChange kind, string key) => session.Edit("Change Shure Overview Settings", () =>
        {
            var config = module.Config("shureOverviewConfig");
            if (config.Arr("chargers") is not { } list) config["chargers"] = list = [];
            change(list);
        }, kind, key);

        var rows = new List<Control>();
        foreach (var charger in s.Chargers)
        {
            void Set(string key, string value) => Change(list =>
            {
                if (list.OfType<JsonObject>().FirstOrDefault(c => Json.SameId(c.Str("id"), charger.Id)) is { } mine) mine[key] = value;
            }, SessionChange.Content, $"{key}-{charger.Id}");
            var name = Ui.Field("Charger name", charger.Name, v => Set("name", v), "Name");
            var host = Ui.Field("Charger IP address", charger.Host, v => Set("host", v.Trim()), "IP address");
            var remove = Ui.Glyph(Icons.MinusCircle, $"Remove {(charger.Name.Length > 0 ? charger.Name : "charger")}", () => Change(list =>
            {
                if (list.OfType<JsonObject>().FirstOrDefault(c => Json.SameId(c.Str("id"), charger.Id)) is { } mine) list.Remove(mine);
            }, All, "remove-" + charger.Id));
            var row = new Grid { ColumnDefinitions = new("*,*,Auto"), ColumnSpacing = 6, Children = { name, host, remove } };
            Grid.SetColumn(host, 1);
            Grid.SetColumn(remove, 2);
            rows.Add(row);
        }
        var add = Ui.Plain("Add charger", () => Change(list => list.Add((JsonNode)ChargerProfile.Create()), All, "add-" + Json.NewId()));
        add.HorizontalAlignment = HorizontalAlignment.Left;
        rows.Add(add);
        rows.Add(Note("Shure SBC220, SBC240 and SBC840 networked chargers. Relay connects on port 2202 while this tile is live. Preview: not yet tested with a real charger."));
        return Ui.Card("Chargers", [.. rows]);
    }

    // Console Meters

    private readonly Dictionary<string, string> searches = [];

    public Control[] Meters(ModuleModel module)
    {
        var s = ConsoleMetersSettings.From(module);
        var edit = Inside(module, "Console Meters");
        var consoles = Gear.Connections.Devices.Where(ConsoleMetersSettings.IsSupported).ToList();
        var device = s.Device(consoles);
        var source = device is null ? null : Gear.Klang.Running.Cast<IMeterSource>().Concat(Gear.Consoles.Running).FirstOrDefault(m => m.Address == device.Endpoint.Host);
        var picker = new List<Control?>(Source("Console", [.. consoles.Select(c => (c.Id, c.Name))], device?.Id, "Add an X32, M32, WING or DiGiCo console, or a KLANG processor.", DevicesPage, id => edit.Set("deviceID", id)));
        if (device is not null)
        {
            string host = device.Endpoint.Host;
            var (color, words) = !device.IsEnabled ? (Brushes.Gray, "Turned off in Settings › External Devices") : host.Length == 0 ? (Brushes.Orange, "No address set in Settings › External Devices")
                : source is null ? (Brushes.Gray, $"Meters start when the module is on screen · {host}") : source.Failure is { } failure ? (Ui.Red, failure)
                : source.Frame is null ? ((IBrush)Brushes.Gray, $"Connecting to {host}…") : (Brushes.LimeGreen, $"Meters live · {host}");
            var line = Ui.Wrapped(words, 11);
            picker.Insert(1, new DockPanel { Children = { ConsoleMetersView.Dot(color), line } });
            if (device.Kind == DeviceProfile.Klang) picker.Insert(2, Note("One meter per in-ear mix: the louder side of its output."));
            else if (device.Model?.Id == "DiGiCo") picker.Insert(2, Note($"Uses console port {device.Endpoint.Port}, reply port {device.DigicoReplyPort}."));
        }

        bool rows = s.Style != "bridge", dynamics = device?.Model?.Id is "Behringer_X32" or "Midas_M32" or "Behringer_Wing";
        return
        [
            Ui.Card("Console", [.. picker]),
            Ui.Card(device?.Kind == DeviceProfile.Klang ? "Mixes" : "Channels", MeterChannels(module, s, device, ConsoleMetersView.Names(source))),
            Ui.Card("Display", Ui.Setting("Style", Ui.Segments([("automatic", "Automatic", ""), ("bridge", "Bridge", ""), ("rows", "Rows", "")], s.Style, v => edit.Set("style", v))),
                edit.Toggle("Channel names", "showChannelNames", s.ShowsNames), rows ? edit.Toggle("dB numbers on rows", "showDBValues", s.ShowsValues) : null, edit.Toggle("Peak hold", "showPeakHold", s.ShowsPeaks),
                dynamics ? edit.Toggle("Compressor and gate", "showDynamics", s.ShowsDynamics) : null,
                dynamics ? Note("Orange shows gain reduction, up to 18 dB. The gate light is green when open, yellow while closing and red when shut. Each one shows only while it's switched in.") : null),
        ];
    }

    private Control[] MeterChannels(ModuleModel module, ConsoleMetersSettings s, DeviceProfile? device, IReadOnlyDictionary<int, string> names)
    {
        const int bank = 8, visible = 4;
        int most = device is null ? 256 : ConsoleMetersSettings.Most(device), listed = device?.Model?.Id == "DiGiCo" ? Math.Max(128, names.Keys.DefaultIfEmpty().Max()) : Math.Min(most, 256);
        if (device is null) listed = 32;
        var shown = s.Channels(most);
        void Save(int first, int count, IReadOnlyList<int>? picked) => session.Edit("Change Console Meters Settings", () =>
        {
            var json = module.Settings;
            (json["firstChannel"], json["channelCount"]) = (first, count);
            if (picked is null) json.Remove("pickedChannels");
            else json["pickedChannels"] = new JsonArray([.. picked.Select(n => (JsonNode)n)]);
        }, All, "channels-" + module.Id);
        void Range(int first, int last)
        {
            (first, last) = (Math.Clamp(Math.Min(first, last), 1, most), Math.Clamp(Math.Max(first, last), 1, most));
            Save(first, Math.Min(last - first + 1, ConsoleMetersSettings.MostShown), null);
        }

        var banks = Ui.Row(6);
        for (int first = 1; first <= listed && first <= bank * visible; first += bank)
        {
            int from = first, to = Math.Min(first + bank - 1, listed);
            bool on = s.Picked is null && shown[0] == from && shown[^1] == to;
            var button = Ui.Button(Ui.Text($"{from}–{to}", 11), () => Range(from, to), null, 99, on ? new SolidColorBrush(Ui.AccentColor, 0.35) : Ui.White(0.07));
            button.Padding = new(9, 4);
            AutomationProperties.SetName(button, $"Channels {from} to {to}");
            banks.Children.Add(button);
        }
        if (listed > bank * visible)
        {
            var menu = new MenuFlyout();
            for (int first = bank * visible + 1; first <= listed; first += bank)
            {
                int from = first, to = Math.Min(first + bank - 1, listed);
                var item = new MenuItem { Header = $"{from}–{to}" };
                item.Click += (_, _) => Range(from, to);
                menu.Items.Add(item);
            }
            var more = Ui.Button(Ui.Row(3, Ui.Text("More", 11), Ui.Icon(Icons.ChevronDown, 10, Ui.Secondary)), () => { });
            (more.Flyout, more.Padding) = (menu, new(4));
            banks.Children.Add(more);
        }

        var range = Ui.Row(6, Ui.Text("From"), Ui.Number("First channel", shown[0], 1, most, v => Range((int)v, Math.Max((int)v, shown[^1])), 52),
            Ui.Text("to"), Ui.Number("Last channel", shown[^1], 1, most, v => Range(Math.Min(shown[0], (int)v), (int)v), 52));
        if (s.Picked is not null) range.Children.Add(Ui.Label(Ui.Text("Picked", 11, 400, Ui.Secondary), "Channels picked one by one. Typing a range or choosing a bank replaces them."));

        bool full = shown.Count >= ConsoleMetersSettings.MostShown;
        var list = Ui.Column(0);
        void Fill(string search)
        {
            searches[module.Id] = search;
            string query = search.Trim();
            list.Children.Clear();
            for (int n = 1; n <= listed; n++)
            {
                int channel = n;
                string name = names.GetValueOrDefault(n) ?? "";
                if (query.Length > 0 && !$"{n}".StartsWith(query, StringComparison.Ordinal) && !name.Contains(query, StringComparison.CurrentCultureIgnoreCase)) continue;
                bool on = shown.Contains(n);
                var number = Ui.Text($"{n}", 13, 400, Ui.Secondary);
                number.Width = 28;
                var row = Ui.Button(Ui.Row(8, Ui.Icon(on ? Icons.SquareCheck : Icons.Square, 14, on ? Ui.Accent : Ui.Secondary), number, Ui.Text(name)), () =>
                {
                    var picked = (on ? shown.Where(c => c != channel) : shown.Append(channel)).Order().ToList();
                    bool run = picked[^1] - picked[0] + 1 == picked.Count;
                    Save(picked[0], picked.Count, run ? null : picked);
                }, null, 4);
                (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding, row.MinHeight, row.IsEnabled) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(8, 2), 26, on ? shown.Count > 1 : !full);
                AutomationProperties.SetName(row, name.Length > 0 ? $"Channel {n}, {name}" : $"Channel {n}");
                AutomationProperties.SetItemStatus(row, on ? "Selected" : "");
                list.Children.Add(row);
            }
        }
        string before = searches.GetValueOrDefault(module.Id) ?? "";
        Fill(before);
        var scroller = new ScrollViewer { Content = list, Height = 200, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        var find = Ui.Field("Search names", before, Fill, "Search names");
        var head = new Grid { ColumnDefinitions = new("*,Auto"), ColumnSpacing = 8, Children = { find, Ui.Text($"{shown.Count} shown", 11, 400, Ui.Secondary) } };
        Grid.SetColumn(head.Children[1], 1);
        Control[] parts = [banks, range, head, new Border { Child = scroller, BorderBrush = Ui.Hairline, BorderThickness = new(1), CornerRadius = new(6) }];
        return full ? [.. parts, Note($"Showing the most a module can: {ConsoleMetersSettings.MostShown}.")] : parts;
    }

    // KLANG Cue

    public Control[] Klang(ModuleModel module)
    {
        var s = KlangCueSettings.From(module);
        var edit = Inside(module, "KLANG Cue");
        var processors = Devices(DeviceProfile.Klang);
        var device = s.Device(processors);
        var running = device is null ? null : Gear.Klang.Running.FirstOrDefault(k => k.Address == device.Endpoint.Host);
        int count = running?.MixCount is > 0 and { } known ? Math.Min(known, KlangCueSettings.MostMixes) : KlangCueSettings.MostMixes;
        var source = new List<Control?>(Source("Processor", [.. processors.Select(p => (p.Id, p.Name))], device?.Id, "Add a KLANG processor.", DevicesPage, id => edit.Set("deviceID", id)));
        if (device is not null && Gear.KlangControl(device).Problem(device) is { } problem) source.Add(Ui.Wrapped(problem, 11, Brushes.Gold));
        source.Add(Note("Plays a mix on the processor’s cue output, as KLANG:app’s Engineer Cue does. The processor doesn’t report its cue, so a cue set in KLANG:app doesn’t light here."));

        void SetMixes(IEnumerable<int> mixes) => edit.Set("mixes", new JsonArray([.. mixes.Order().Select(m => (JsonNode)m)]));
        var mixes = new List<Control?> { Ui.Setting("Every mix", Ui.Switch("Every mix", s.Mixes is null, on => { if (on) edit.Set("mixes", null); else SetMixes(Enumerable.Range(1, count)); })) };
        if (s.Mixes is { } picked)
            for (int n = 1; n <= count; n++)
            {
                int mix = n;
                string label = running?.Mixes.GetValueOrDefault(n) is { Length: > 0 } name ? $"{n} · {name}" : $"Mix {n}";
                mixes.Add(Ui.Setting(label, Ui.Switch(label, picked.Contains(n), on => SetMixes(on ? picked.Append(mix) : picked.Where(m => m != mix)))));
            }
        return
        [
            Ui.Card("Processor", [.. source]), Ui.Card("Mixes", [.. mixes]),
            Ui.Card("Layout", Ui.Setting("Columns", Ui.Choice("Columns", [.. Enumerable.Range(0, KlangCueSettings.MostColumns + 1).Select(n => (n, n == 0 ? "Fit to width" : $"{n}"))], s.Columns, n => edit.Set("columns", n))),
                edit.Toggle("Cue Off button", "showsOffButton", s.ShowsOff), edit.Toggle("Press the cued mix again to turn cue off", "tapCuedMixToTurnOff", s.TapTurnsOff), edit.Toggle("Allow while editing", "worksWhileEditing", s.WorksWhileEditing)),
        ];
    }
}
