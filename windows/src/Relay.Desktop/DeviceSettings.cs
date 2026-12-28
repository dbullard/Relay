using System.Text.Json.Nodes;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>Settings › External Devices: the mixers and wireless receivers on this computer's list.</summary>
public sealed class DeviceSettingsPage(Gear gear, IMidiPorts midi, Batteries? batteries) : ConnectionsPage<DeviceProfile>(gear)
{
    private readonly Dictionary<string, string> untrusted = [];

    /// <summary>Only adds one device, and then says it's done.</summary>
    public DeviceSettingsPage(Gear gear, IMidiPorts midi, Action done) : this(gear, midi, (Batteries?)null)
    {
        Done = done;
        Edit(New(), true);
    }

    protected override Button Finder
    {
        get
        {
            var find = Ui.Button(Ui.Row(6, Ui.Icon(Icons.Wireless, 12), Ui.Text("Scan Network…", 13, 500)), () =>
            {
                Instead = new NetworkScanView(Gear, Close, () => { Close(); Edit(New(), true); });
                Refresh();
            }, "Find consoles and wireless receivers on this network", 7, Ui.Fill);
            AutomationProperties.SetName(find, "Scan Network…");
            return find;

            void Close()
            {
                Instead = null;
                Refresh();
                foreach (var item in Items) Check(item);
            }
        }
    }
    private string? password;
    private bool? sendsSnippets;
    private string? drawn;
    private BatteryNamesCard? card;

    protected override string Kind => "devices";
    protected override string Title => "External Devices";
    protected override string Noun => "Device";
    protected override string AddLabel => "Add Device";
    protected override string Heading => "Devices";
    protected override string Intro => "Add the mixers, wireless receivers and lighting consoles Relay should talk to. Modules show their status, and automations send to them.";
    protected override string Empty => "No Devices Yet. Scan your network to find mixers and wireless receivers, or add a device by IP address.";
    protected override string Footnote => "Click a device to edit it. This list stays on this PC: a dashboard only remembers which device each tile shows.";

    protected override Button Help => SettingsPanel.Help("How to add devices", "Add Devices",
        "Relay reads Shure and Sennheiser wireless, KLANG processors, and meters from X32, M32, WING and DiGiCo consoles. Automations can send to those, to Allen & Heath, Yamaha and Avid consoles, and to Vista lighting.",
        "1. Give this PC a wired connection to the same network as the device.\n2. Scan Network finds most of them. Add the rest by IP address, and pick their model.\n3. On newer Shure receivers, allow third-party controls in the network menu.\n"
        + "4. On a Sennheiser receiver, turn on third-party access where it has that setting.\n5. The first time, Windows may ask to let Relay through its firewall. Allow it, or answers can't come back.");

    protected override IReadOnlyList<DeviceProfile> Items =>
        [.. Gear.Connections.Devices.OrderBy(d => DeviceProfile.Kinds.ToList().FindIndex(k => k.Kind == d.Kind)).ThenBy(d => d.Name, StringComparer.CurrentCultureIgnoreCase)];

    protected override DeviceProfile New() => DeviceProfile.Create(DeviceProfile.Shure, model: "AD4Q");
    protected override DeviceProfile Copy(DeviceProfile item) => new((JsonObject)item.Json.DeepClone());
    protected override (string, Endpoint) Describe(DeviceProfile item) => (item.Name.Length > 0 ? item.Name : item.KindName, item.Endpoint);
    protected override bool IsOn(DeviceProfile item) => item.IsEnabled;
    protected override bool CanSave(DeviceProfile item) => item.Model?.OnNetwork == false || base.CanSave(item);

    protected override string Detail(DeviceProfile item) =>
        string.Join(" · ", new[] { item.Model?.Name ?? item.KindName, item.Model?.OnNetwork == false ? "Not on the network" : item.Endpoint.Host }.Where(p => p.Length > 0));

    /// <summary>Connects the way a tile would, and waits for an answer.</summary>
    protected override async Task Test(DeviceProfile item)
    {
        if (item.Model?.OnNetwork == false) return;
        switch (item.Kind)
        {
            case DeviceProfile.Shure when Gear.HoldShure(item) is { } lease:
                using (lease) await Answer(() => lease.Value.IsConnected, () => lease.Value.Error);
                Gear.Hear(item, lease.Value);
                return;
            case DeviceProfile.Sennheiser when Gear.HoldSennheiser(item) is { } lease:
                using (lease)
                    await Answer(() => lease.Value.IsConnected, () =>
                    {
                        if (lease.Value.UntrustedCertificate is not { } certificate) return lease.Value.Error;
                        untrusted[item.Id] = certificate;
                        return $"Spectera uses its own certificate. Compare this fingerprint with the one shown for the Base Station before trusting it:\n{certificate}";
                    });
                return;
            case DeviceProfile.Klang when Gear.HoldKlang(item) is { } lease:
                using (lease) await Answer(() => lease.Value.Phase == KlangPhase.Online, () => lease.Value.Failure);
                return;
            case DeviceProfile.Console when !ConsoleMetersSettings.Models.Contains(item.ModelId ?? "") && item.Model is not null:
                // Only that it lets Relay in. Nothing is sent.
                try { await using var _ = await Gear.Network.OpenTcp(item.Endpoint, default); }
                catch (Exception e) when (e is not GearException) { throw new GearException(GearNetwork.Reason(e)); }
                return;
            case DeviceProfile.Console when Gear.HoldMeters(item) is { } held:
                using (held.Lease) await Answer(() => held.Source.Frame is not null, () => held.Source.Failure);
                return;
            case DeviceProfile.Console when ConsoleNames.CanRead(item):
                bool heard = false;
                using (var stop = new CancellationTokenSource())
                {
                    _ = ConsoleNames.Read(item, Gear.Network, (_, _) =>
                    {
                        heard = true;
                        stop.Cancel();
                    }, stop.Token);
                    try { await Answer(() => heard, () => null); }
                    finally { stop.Cancel(); }
                }
                return;
            case DeviceProfile.Console when item.NameLimit() is not null:
                throw new GearException("Relay only sends to this one, so it can't tell whether it's there.");
            default:
                throw new GearException("Pick its model so Relay knows how to talk to it.");
        }
    }

    protected override bool Answers(DeviceProfile item) => item.Kind != DeviceProfile.Vista
        && (item.Kind != DeviceProfile.Console || item.ModelId is not ("Yamaha_DM7" or "Yamaha_Rivage" or "Yamaha_CL_QL") && (item.ModelId != "Avid_VenueS6L" || item.Json.Str("venueTransportMode") != "udp"));

    private async Task Answer(Func<bool> answered, Func<string?> problem)
    {
        for (int i = 0; i < 50; i++)
        {
            if (answered()) return;
            if (problem() is { } said) throw new GearException(said);
            await Gear.Network.Wait(TimeSpan.FromSeconds(0.1), default);
        }
        throw new GearException("It isn't answering. Check that it's on and on the same network as this PC, and that the IP is right.");
    }

    protected override Control Action(DeviceProfile item)
    {
        var row = Ui.Row(8);
        if (untrusted.TryGetValue(item.Id, out string? certificate))
            row.Children.Add(Ui.Plain("Trust Certificate", () =>
            {
                untrusted.Remove(item.Id);
                Gear.Trust(item, certificate);
                Check(item);
                Refresh();
            }));
        row.Children.Add(Ui.Switch($"{Describe(item).Item1} enabled", item.IsEnabled, on =>
        {
            item.IsEnabled = on;
            Gear.Connections.Put(Kind, item);
            Check(item);
            Refresh();
        }));
        return row;
    }

    protected override Control[] Fields(DeviceProfile item)
    {
        // Lines that matter to one kind only are drawn again when the kind or model changes.
        (password, sendsSnippets) = item.Id == drawn ? (password, sendsSnippets) : (null, null);
        drawn = item.Id;
        void Change(Action change)
        {
            change();
            Refresh();
        }
        var kinds = DeviceProfile.Kinds.Select(k => (k.Kind, k.Kind == DeviceProfile.Vista ? $"{k.Name} · Preview" : k.Name)).ToList();
        var fields = new List<Control?>
        {
            Wide("Name", Ui.Field("Name", item.Name, v => item.Name = v.Trim(), "Rack A")),
            Ui.Setting("Device Type", Ui.Choice("Device Type", kinds, item.Kind, kind => Change(() =>
            {
                item.Kind = kind;
                item.ModelId = item.Models.FirstOrDefault()?.Id;
                item.Endpoint = item.Endpoint with { Port = DeviceProfile.UsualPort(kind, item.ModelId) };
                if (kind == DeviceProfile.Vista && item.Json.Str("vistaConsoleTarget") is null) item.Json["vistaConsoleTarget"] = "EX1";
                Chosen(item);
            }))),
        };
        if (item.Models.Count > 0)
        {
            var models = item.Models.Select(m => (m.Id, m.IsPreview ? $"{m.Name} · Preview" : m.Name)).ToList();
            fields.Add(Ui.Setting("Model", Ui.Choice("Model", models, item.ModelId ?? "", id => Change(() =>
            {
                item.ModelId = id;
                item.Endpoint = item.Endpoint with { Port = DeviceProfile.UsualPort(item.Kind, id) };
                Chosen(item);
            }))));
        }
        bool digico = item.Kind == DeviceProfile.Console && item.ModelId == "DiGiCo";
        if (item.Model?.OnNetwork == false) fields.Add(Note(item.Kind == DeviceProfile.Shure ? "A PSM 900 isn't on the network. Relay uses it only so a tile can show its channel name." : "Relay can't read this model over the network."));
        else fields.Add(Wide("Host / IP Address", Ui.Field("Host / IP Address", item.Endpoint.Host, v => item.Endpoint = item.Endpoint with { Host = v.Trim() }, "192.168.1.100")));
        if (digico)
        {
            fields.Add(Port("Relay sends to port", item.Endpoint.Port, port => item.Endpoint = item.Endpoint with { Port = port }));
            fields.Add(Port("Relay listens on port", item.DigicoReplyPort, port => item.DigicoReplyPort = port));
            fields.Add(Note($"On the console, under Setup > External Control, add a DiGiCo Pad device with this PC's IP address. Set its Rcv to {item.Endpoint.Port} and Send to {item.DigicoReplyPort}, load the command set for your console and save. The console enables one DiGiCo Pad device at a time."));
            fields.Add(new DigicoShareCard(Gear, item));
        }
        else if (item.Kind == DeviceProfile.Klang) fields.Add(Note("Relay sends to port 9110 and listens on a free port of its own, so KLANG:app can run on this PC too."));

        switch (item.Kind)
        {
            case DeviceProfile.Shure: fields.AddRange(Shure(item)); break;
            case DeviceProfile.Sennheiser: fields.AddRange(Sennheiser(item)); break;
            case DeviceProfile.Klang: fields.Add(new KlangPanel(Gear, item)); break;
            case DeviceProfile.Console: fields.AddRange(Console(item, Change)); break;
            case DeviceProfile.Vista: fields.AddRange(Vista(item)); break;
        }
        fields.Add(Wide("Notes", Ui.Field("Notes", item.Notes, v => item.Notes = v, "Where it is, or who looks after it")));
        return [.. fields.OfType<Control>()];
    }

    private static TextBlock Note(string text) => Ui.Wrapped(text, 11);

    private static Grid Port(string label, int value, Action<int> set) => Ui.Setting(label, Left(Ui.Field(label, value.ToString(), v => set(int.TryParse(v.Trim(), out int port) ? port : 0)), 90));

    private static IEnumerable<Control> Shure(DeviceProfile item)
    {
        if (item.HasLicensedChannels)
        {
            int most = item.Model!.Id == "ANX4" ? 32 : item.Model.Channels * 2;
            var counts = new List<(int, string)> { (0, $"Default ({item.Model.Channels})") };
            counts.AddRange(Enumerable.Range(1, most).Select(n => (n, $"{n} Channels")));
            yield return Ui.Setting("Channel Count", Ui.Choice("Channel Count", counts, item.ChannelCountOverride ?? 0, n => item.ChannelCountOverride = n == 0 ? null : n));
            yield return Note($"Use the licensed channel count for {item.Model.Id}. This controls how many channels Relay shows.");
        }
        if (item.Model?.Id is not ("P10T" or "PSM900")) yield break;
        for (int channel = 1; channel <= item.Channels; channel++)
        {
            int number = channel;
            yield return Wide($"Channel {number} name", Ui.Field($"Channel {number} name", item.IemName(number) ?? "", v => item.SetIemName(number, v), "Drums IEM"));
        }
    }

    private IEnumerable<Control> Sennheiser(DeviceProfile item)
    {
        if (item.ModelId == SennheiserModels.Spectera)
        {
            var secret = Ui.Field("Password", password ?? Gear.Connections.Secret(item.Id), v => password = v, "From LinkDesk or the Spectera WebUI");
            secret.PasswordChar = '•';
            yield return Wide("Password", secret);
            yield return Note("Relay reads a Spectera over HTTPS on port 443. The password is stored encrypted on this PC. The first time, Relay shows the Base Station's certificate and sends nothing until you trust it.");
        }
        yield return Ui.Setting("Check every", Ui.Choice("Check every", [.. new[] { 0.5, 1, 2, 3, 5, 10 }.Append(item.PollSeconds).Distinct().Order()
            .Select(s => (s, s == 1 ? "1 second" : $"{Ui.Format(s)} seconds{(s == 2 ? " (default)" : "")}"))], item.PollSeconds, s => item.PollSeconds = s));
        yield return Note("How often Relay asks this receiver for battery, RF and audio levels in Live mode. Every tile showing it uses this rate.");
    }

    /// <summary>What a console needs from the moment its model is picked.</summary>
    private static void Chosen(DeviceProfile item)
    {
        var json = item.Json;
        if (item.Kind != DeviceProfile.Console) return;
        string? part = item.ModelId switch { "AH_dLive" => "dlive_mixrack", "AH_Avantis" => "avantis", "AH_SQ" => "sq", "AH_Qu" => "qu", _ => null };
        if (part is null) json.Remove("consoleSubmodelIdentifier");
        else json["consoleSubmodelIdentifier"] = part;
        if (item.ModelId is not "AH_dLive") json["consoleUseTLS"] = false;
        if (item.ModelId is "Behringer_X32" or "Midas_M32" && json.Int("consoleListenPort") is null) json["consoleListenPort"] = 8000;
        if (item.ModelId == "Avid_VenueS6L" && json.Str("venueTransportMode") is null) json["venueTransportMode"] = "tcp";
    }

    private IEnumerable<Control> Console(DeviceProfile item, Action<Action> change)
    {
        var json = item.Json;
        Control Channel(int usual) => Ui.Setting("MIDI Channel", Ui.Choice("MIDI Channel", [.. Enumerable.Range(1, 16).Select(n => (n, $"{n}"))], (json.Int("consoleBaseMidiChannel") ?? usual) + 1, n => json["consoleBaseMidiChannel"] = n - 1));
        switch (item.ModelId)
        {
            case null:
                yield return Note("Choose the closest model. It decides which commands Relay can send.");
                yield break;
            case "Behringer_X32" or "Midas_M32":
                bool snippets = sendsSnippets ?? Gear.Connections.Settings(GearAutomation.SnippetMode)?.Str(item.Id) == "snippets";
                yield return Ui.Setting("Send the rundown as", Ui.Choice("Send the rundown as", [(false, "Cues"), (true, "Snippets")], snippets, on => sendsSnippets = on));
                yield return Note("Relay creates or renames these on the console when you send the rundown.");
                break;
            case "AH_dLive":
                bool isSurface = json.Str("consoleSubmodelIdentifier") == "dlive_surface", isSecure = json.Bool("consoleUseTLS") == true;
                void Reach(bool surface, bool secure)
                {
                    (json["consoleSubmodelIdentifier"], json["consoleUseTLS"]) = (surface ? "dlive_surface" : "dlive_mixrack", secure);
                    item.Endpoint = item.Endpoint with { Port = surface ? secure ? 51329 : 51328 : secure ? 51327 : 51325 };
                }
                yield return Ui.Setting("Connection Target", Ui.Choice("Connection Target", [(false, "MixRack"), (true, "Surface")], isSurface, on => change(() => Reach(on, isSecure))));
                yield return Note("Use MixRack for channel names and scene recall. Surface uses ports 51328/51329, which aren't in Allen & Heath's document, so check it on your system before relying on it.");
                yield return Ui.Setting("Use TLS", Ui.Switch("Use TLS", isSecure, on => change(() => Reach(isSurface, on))));
                if (isSecure)
                {
                    yield return Ui.Setting("TLS User Profile", Ui.Choice("TLS User Profile", [.. Enumerable.Range(1, 16).Select(n => (n, $"{n}"))], json.Int("consoleTLSUserProfile") ?? 1, n => json["consoleTLSUserProfile"] = n));
                    var secret = Ui.Field("TLS Password", password ?? Gear.Connections.Secret(item.Id), v => password = v);
                    secret.PasswordChar = '•';
                    yield return Wide("TLS Password", secret);
                    yield return Note("Relay uses dLive TLS profile 1 unless you choose another profile. Leave the password blank if that dLive user profile has no password.");
                    if (json.Str("consoleTLSCertificateSHA256") is { Length: > 0 } trusted)
                    {
                        yield return Note("Trusted certificate (SHA-256)\n" + string.Join(':', trusted.Chunk(2).Select(pair => new string(pair))));
                        yield return Ui.Row(8, Ui.Plain("Forget Certificate", () => change(() => json.Remove("consoleTLSCertificateSHA256"))));
                        yield return Note("Relay only accepts this certificate. If the console was replaced or reset, forget it and Relay will trust the next one it sees.");
                    }
                    else yield return Note("Relay will trust the console's certificate the first time it connects over TLS, then refuse any other certificate.");
                }
                yield return Channel(0x0B);
                break;
            case "AH_Avantis" or "AH_SQ":
                yield return Note($"{(item.ModelId == "AH_SQ" ? "SQ" : "Avantis")} uses Allen & Heath TCP external control.");
                yield return Channel(0x0B);
                break;
            case "AH_Qu":
                yield return Channel(0);
                yield return Note("Works with Qu-5, Qu-6 and Qu-7. Qu-16, Qu-24 and Qu-32 aren't supported yet. Match the MIDI channel set on the console.");
                break;
            case "Yamaha_DM7":
                yield return Ui.Setting("Scene Bank", Ui.Choice("Scene Bank", [("scene_a", "Scene A"), ("scene_b", "Scene B")], json.Str("yamahaDm7SceneBank") ?? "scene_a", v => json["yamahaDm7SceneBank"] = v));
                break;
            case "Yamaha_CL_QL":
                foreach (var field in Yamaha(json, change)) yield return field;
                break;
            case "Behringer_Wing":
                yield return Note("OSC-based console (UDP port 2223). Channel mute, level, pan, and scene recall are available via Standard Console Actions once linked to a trigger.");
                break;
            case "Avid_VenueS6L":
                foreach (var field in Venue(item, change)) yield return field;
                break;
        }
        if (ConsoleAbilities.Of(item).Stores == true)
        {
            int kept = json.Bool("consoleExistingSnapshots") == true ? json.Int("consoleExistingSnapshotCount") ?? 0 : 0;
            yield return Ui.Setting("Keep snapshots already on the console", Ui.Number("Keep snapshots already on the console", kept, 0, 999, v => (json["consoleExistingSnapshotCount"], json["consoleExistingSnapshots"]) = ((int)v, v > 0)));
            yield return Note("Relay writes rundown snapshots after this many. Raise it to keep snapshots you've already made.");
        }
        yield return Note("To control it, add this console to an Automation tab, link a Trigger node to it, then add actions.");
    }

    private IEnumerable<Control> Yamaha(JsonObject json, Action<Action> change)
    {
        yield return Note("MIDI-only Yamaha console. Scene recall uses Program Change mapping.");
        yield return Wide("MIDI Output", NodeForm.MidiDevice(Ui, midi, json.Int("yamahaMidiOutputDestinationID"), v =>
        {
            if (v is null) json.Remove("yamahaMidiOutputDestinationID");
            else json["yamahaMidiOutputDestinationID"] = v;
        }, Refresh));
        yield return Ui.Text("Scene Recall Mapping", 12, 600);
        yield return Note("Map MIDI Program Change values to Yamaha scene numbers (format: 4.00).");
        if (json.Arr("yamahaProgramChangeMappings") is not { } mappings) json["yamahaProgramChangeMappings"] = mappings = [];
        if (mappings.Count == 0) yield return Note("No mappings yet.");
        foreach (var mapping in mappings.OfType<JsonObject>().ToList())
        {
            int number = mappings.IndexOf(mapping) + 1;
            yield return Ui.Split(Ui.Row(8, Ui.Text("PC", 12, 400, Ui.Secondary), Ui.Number($"Program {number}", mapping.Int("program") ?? 0, 0, 127, v => mapping["program"] = (int)v),
                Left(Ui.Field($"Scene {number}", mapping.Str("sceneNumber") ?? "", v => mapping["sceneNumber"] = v.Trim(), "Scene (e.g. 4.00)"), 140)),
                Ui.Plain("Remove", () => change(() => mappings.Remove(mapping)), Ui.Red));
        }
        yield return Ui.Row(8, Ui.Plain("Add Mapping", () => change(() => mappings.Add(new JsonObject { ["id"] = Json.NewId(), ["program"] = 0, ["sceneNumber"] = "1.00" }))));
    }

    private static IEnumerable<Control> Venue(DeviceProfile item, Action<Action> change)
    {
        var json = item.Json;
        bool isTcp = json.Str("venueTransportMode") != "udp";
        yield return Port("Port", item.Endpoint.Port, port => item.Endpoint = item.Endpoint with { Port = port });
        yield return Note("VENUE's OSC (software 8.2+) is routed through its own Events system — there's no fixed address scheme. Enter the address template each action should send; it must match an Event you've configured on the console (Control → OSC). Use {channel} for mute/level/pan and {scene} for scene recall.");
        yield return Ui.Setting("Transport", Ui.Choice("Transport", [("tcp", "TCP (S6L set to TCP Server)"), ("udp", "UDP (ECx network only)")], isTcp ? "tcp" : "udp", v => change(() => json["venueTransportMode"] = v)));
        yield return Note(isTcp ? "Relay connects to the S6L. On the console, set this OSC slot to TCP Server, with the same port." : "The S6L accepts OSC over UDP only on its ECx network, so this PC must be on that network.");
        if (isTcp)
        {
            yield return Ui.Setting("OSC version", Ui.Choice("OSC version", [("slip", "OSC 1.1 (SLIP)"), ("lengthPrefix", "OSC 1.0 (length prefix)")], json.Str("venueOSCFraming") ?? "slip", v => json["venueOSCFraming"] = v));
            yield return Note("Match the OSC version set for this slot on the S6L (1.1, or 1.0/Auto).");
        }
        yield return Note("Mute sends true or false, for a Boolean trigger. Level sends whole dB (for example -10) and pan sends -100 (left) to 100 (right), for an Integer trigger. Scene recall sends true, for a Message Received trigger.");
        foreach (var (label, kind, hint) in new[] { ("Mute address", "mute", "/relay/ch/{channel}/mute"), ("Level address", "level", "/relay/ch/{channel}/level"), ("Pan address", "pan", "/relay/ch/{channel}/pan"), ("Scene recall address", "sceneRecall", "/relay/scene/{scene}/recall") })
            yield return Wide(label, Ui.Field(label, json.Str(ConsoleNode.VenueAddress(kind)) ?? "", v => json[ConsoleNode.VenueAddress(kind)] = v.Trim(), hint));
    }

    private static IEnumerable<Control> Vista(DeviceProfile item)
    {
        yield return Port("Port", item.Endpoint.Port, port => item.Endpoint = item.Endpoint with { Port = port });
        yield return Wide("Console Target", Left(Ui.Field("Console Target", item.Json.Str("vistaConsoleTarget") ?? "", v => item.Json["vistaConsoleTarget"] = v.Trim(), "EX1"), 120));
        yield return Note("Which console on the Vista network takes the commands, such as EX1.");
    }

    /// <summary>One card for as long as the console is open here, so drawing the fields again doesn't lose its Undo.</summary>
    protected override Control? Beside(DeviceProfile item)
    {
        if (Gear.Connections.Device(item.Id)?.NameLimit() is null) return null;
        if (batteries is null) return null;
        if (card?.ConsoleId != item.Id) card = new(item.Id, Gear, batteries);
        (card.Parent as Panel)?.Children.Remove(card);
        return card;
    }

    protected override void Saved(DeviceProfile item)
    {
        // The card saves by itself, so the copy being edited has these as they were.
        if (Gear.Connections.Device(item.Id)?.Json.Obj("batteryNames") is { } names) item.Json["batteryNames"] = names.DeepClone();
        if (Gear.Connections.Device(item.Id)?.Json.Str("consoleTLSCertificateSHA256") is { } certificate) item.Json["consoleTLSCertificateSHA256"] = certificate;
        untrusted.Remove(item.Id);
        if (sendsSnippets is { } snippets) Gear.Connections.EditSettings(GearAutomation.SnippetMode, all => all[item.Id] = snippets ? "snippets" : "cues");
        if (password is not null && item.Kind is DeviceProfile.Sennheiser or DeviceProfile.Console) Gear.Connections.SetSecret(item.Id, password);
    }
}
