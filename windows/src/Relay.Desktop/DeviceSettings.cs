using System.Text.Json.Nodes;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>Settings › External Devices: the mixers and wireless receivers on this computer's list.</summary>
public sealed class DeviceSettingsPage(Gear gear, Batteries? batteries) : ConnectionsPage<DeviceProfile>(gear)
{
    private readonly Dictionary<string, string> untrusted = [];

    /// <summary>Only adds one device, and then says it's done.</summary>
    public DeviceSettingsPage(Gear gear, Action done) : this(gear, (Batteries?)null)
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
    private BatteryNamesCard? card;

    protected override string Kind => "devices";
    protected override string Title => "External Devices";
    protected override string Noun => "Device";
    protected override string AddLabel => "Add Device";
    protected override string Heading => "Devices";
    protected override string Intro => "Consoles and wireless receivers Relay can show and control. Click one to change its settings.";
    protected override string Empty => "No Devices Yet. Scan your network to find mixers and wireless receivers, or add a device by IP address.";
    protected override string Footnote => "Click a device to edit it. This list stays on this PC: a dashboard only remembers which device each tile shows.";

    protected override Button Help => SettingsPanel.Help("How to add devices", "Add Devices",
        "Relay reads Shure and Sennheiser wireless, KLANG processors, and meters from X32, M32, WING and DiGiCo consoles.",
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
                throw new GearException(item.Model is null ? "Pick its model so Relay knows how to read it." : "Relay for Windows can't read this one yet. It's kept for Relay for Mac.");
        }
    }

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
        void Change(Action change)
        {
            change();
            Refresh();
        }
        var kinds = DeviceProfile.Kinds.Where(k => k.Kind != DeviceProfile.Vista || item.Kind == DeviceProfile.Vista).ToList();
        var fields = new List<Control?>
        {
            Wide("Name", Ui.Field("Name", item.Name, v => item.Name = v.Trim(), "Rack A")),
            Ui.Setting("Device Type", Ui.Choice("Device Type", kinds, item.Kind, kind => Change(() =>
            {
                item.Kind = kind;
                item.ModelId = item.Models.FirstOrDefault()?.Id;
                item.Endpoint = item.Endpoint with { Port = DeviceProfile.UsualPort(kind, item.ModelId) };
            }))),
        };
        if (item.Models.Count > 0)
        {
            // Consoles Relay can't read or name here are only offered when a Mac saved one.
            var models = item.Models.Where(m => m.Id == item.ModelId || item.Kind != DeviceProfile.Console || ConsoleMetersSettings.Models.Contains(m.Id) || BatteryNameDevices.CanRename(m.Id))
                .Select(m => (m.Id, m.IsPreview ? $"{m.Name} · Preview" : m.Name)).ToList();
            fields.Add(Ui.Setting("Model", Ui.Choice("Model", models, item.ModelId ?? "", id => Change(() =>
            {
                item.ModelId = id;
                item.Endpoint = item.Endpoint with { Port = DeviceProfile.UsualPort(item.Kind, id) };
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
            case DeviceProfile.Klang: fields.AddRange(Klang(item)); break;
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
            password = null;
            var secret = Ui.Field("Password", Gear.Connections.Secret(item.Id), v => password = v, "From LinkDesk or the Spectera WebUI");
            secret.PasswordChar = '•';
            yield return Wide("Password", secret);
            yield return Note("Relay reads a Spectera over HTTPS on port 443. The password is stored encrypted on this PC. The first time, Relay shows the Base Station's certificate and sends nothing until you trust it.");
        }
        yield return Ui.Setting("Check every", Ui.Choice("Check every", [.. new[] { 0.5, 1, 2, 3, 5, 10 }.Append(item.PollSeconds).Distinct().Order()
            .Select(s => (s, s == 1 ? "1 second" : $"{Ui.Format(s)} seconds{(s == 2 ? " (default)" : "")}"))], item.PollSeconds, s => item.PollSeconds = s));
        yield return Note("How often Relay asks this receiver for battery, RF and audio levels in Live mode. Every tile showing it uses this rate.");
    }

    /// <summary>These take effect at once: they're about this PC, not the processor, and tiles read them on every press.</summary>
    private IEnumerable<Control> Klang(DeviceProfile item)
    {
        var control = Gear.KlangControl(item);
        Control Allow(string label, string key, bool on) => Ui.Setting(label, Ui.Switch(label, on, value => Gear.Connections.EditSettings("klangControl", all =>
        {
            if (all.Obj(item.Id) is not { } mine) all[item.Id] = mine = [];
            mine[key] = value;
        })));
        yield return Allow("Let Relay Control This Processor", "isEnabled", control.IsEnabled);
        yield return Note("The KLANG Cue tile can then choose what the cue output plays. This only applies to this PC. Until it's on, Relay only reads from the processor and never changes a mix.");
        yield return Allow("Engineer Cue", "allowsCue", control.AllowsCue);
        yield return Note("Play any mix on the processor’s cue output. Musicians’ mixes don’t change.");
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
        if (password is not null && item.Kind == DeviceProfile.Sennheiser) Gear.Connections.SetSecret(item.Id, password);
    }
}
