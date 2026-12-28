using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>Settings › Smart Lights: the Hue bridges and Govee accounts that Smart Light Control nodes use.</summary>
public sealed class SmartLightSettingsPage(Gear gear, Action<Uri> openBrowser) : ConnectionsPage<LightProfile>(gear)
{
    private readonly Dictionary<string, string> typedKeys = [];
    private (string Text, bool IsError)? message;
    private bool isBusy, showsFound;
    /// <summary>Which edit an answer belongs to, as one can come after its page was left.</summary>
    private int edit;

    protected override string Kind => LightProfile.Kind;
    protected override string Title => "Smart Lights";
    protected override bool IsPreview => true;
    protected override string Noun => "Connection";
    protected override string AddLabel => "Add Connection";
    protected override string Heading => "Connections";
    protected override string Intro => "Manage shared Philips Hue and Govee connections used by Automation View nodes.";
    protected override string Empty => "No Smart Light connections yet. Add a Philips Hue or Govee connection to get started.";
    protected override string Footnote => "Click a connection to edit it.";

    protected override Button Help => SettingsPanel.Help("How to connect smart lights", "Connect Smart Lights",
        "Relay talks to a Philips Hue bridge over your own network, and to Govee lights through Govee’s cloud.",
        "1. For Hue, add the bridge’s IP address. Press the round button on the bridge, then click Pair Hue Bridge within 30 seconds.\n2. For Govee, paste the API key from your own Govee developer account.\n3. Click Validate. The lights Relay finds can then be picked in a Smart Light Control node.");

    protected override IReadOnlyList<LightProfile> Items => Gear.Connections.Lights;
    protected override LightProfile New() => LightProfile.Create();
    protected override LightProfile Copy(LightProfile item) => new((JsonObject)item.Json.DeepClone());
    protected override (string, Endpoint) Describe(LightProfile item) => (item.ShownName, new(item.Host, 443));
    protected override bool IsOn(LightProfile item) => item.IsEnabled;
    protected override string Detail(LightProfile item) => item.ProviderName;
    protected override bool CanSave(LightProfile item) => true;

    // A bridge or an account is only asked when someone says so.
    protected override (IBrush, string)? Look(LightProfile item) => (item.IsEnabled ? Ui.Green : Ui.White(0.2), item.Message ?? (item.IsEnabled ? "Not tested yet" : "Disabled"));
    protected override Task Test(LightProfile item) => Task.CompletedTask;

    protected override Control Action(LightProfile item) => Ui.Switch($"Use {item.ShownName}", item.IsEnabled, on =>
    {
        item.IsEnabled = on;
        Gear.Connections.Put(Kind, item);
    });

    protected override void Began(LightProfile item)
    {
        edit++;
        typedKeys.Clear();
        (message, isBusy, showsFound) = (null, false, false);
    }

    private string KeyOf(LightProfile item) => typedKeys.GetValueOrDefault(item.SecretId) ?? Gear.Connections.Secret(item.SecretId);

    protected override Control[] Fields(LightProfile item)
    {
        bool isHue = item.Provider == LightProfile.Hue;
        var fields = new List<Control>
        {
            Wide("Connection Name", Ui.Field("Connection Name", item.Name, v => item.Name = v, item.ProviderName)),
            Ui.Setting("Provider", Ui.Choice("Provider", LightProfile.Providers, item.Provider, v =>
            {
                if (v == item.Provider) return;
                item.Provider = v;
                // The lights of the other one can't be used with this.
                item.Lights = [];
                message = null;
                Refresh();
            })),
            Ui.Setting("Enabled", Ui.Switch("Enabled", item.IsEnabled, on => item.IsEnabled = on)),
        };
        var pair = Ui.Plain(isBusy ? "Working..." : "Pair Hue Bridge", () => Pair(item));
        void Allow() => pair.IsEnabled = !isBusy && item.Host.Length > 0;
        Allow();
        string label = isHue ? "Hue Application Key" : "Govee Developer API Key";
        var key = Ui.Field(label, KeyOf(item), v => typedKeys[item.SecretId] = v.Trim());
        key.PasswordChar = '•';
        if (isHue)
        {
            fields.Add(Wide("Bridge IP or Host", Ui.Field("Bridge IP or Host", item.Host, v =>
            {
                // Another address may be another bridge.
                if (v.Trim() != item.Host) item.Bridge = null;
                item.Host = v.Trim();
                Allow();
            }, "192.168.1.20")));
            fields.Add(Wide(label, key));
            fields.Add(Ui.Wrapped("Relay uses the local Hue bridge API over your LAN. Press the bridge link button before pairing.", 11));
        }
        else
        {
            fields.Add(Wide(label, key));
            fields.Add(Ui.Wrapped("Requires your own Govee Developer API key obtained directly from Govee. Relay sends commands using your key on your behalf. Some models expose fewer capabilities than others.", 11));
            fields.Add(Ui.Row(8, Ui.Plain("Get an API key at developer.govee.com", () => openBrowser(new("https://developer.govee.com"))),
                Ui.Plain("Govee's Terms of Service", () => openBrowser(new("https://www.govee.com/terms-of-service")))));
        }
        fields.Add(Ui.Wrapped("The key is stored encrypted on this PC and never saved in a dashboard.", 11));
        var buttons = Ui.Row(8);
        if (isHue) buttons.Children.Add(pair);
        buttons.Children.Add(Ui.Plain(isBusy ? "Working..." : "Validate", () => Find(item, true), enabled: !isBusy));
        if (item.WasTested) buttons.Children.Add(Ui.Plain(isBusy ? "Working..." : "Refresh Devices", () => Find(item, false), enabled: !isBusy));
        fields.Add(buttons);
        if ((message?.Text ?? item.Message) is { Length: > 0 } said)
            fields.Add(NodeCard.Note(message?.IsError == true ? Icons.Warning : Icons.CheckCircle, said, message?.IsError == true ? Ui.Red : Ui.Secondary));
        if (item.Lights is { Count: > 0 } lights) fields.AddRange(Found(item, lights));
        return [.. fields];
    }

    private IEnumerable<Control> Found(LightProfile item, IReadOnlyList<LightDevice> lights)
    {
        static string Count(int n, string one) => $"{n} {one}{(n == 1 ? "" : "s")}";
        int groups = lights.Count(l => l.IsGroup);
        var scenes = item.Scenes;
        string text = string.Join(" · ", new[] { (lights.Count - groups, "device"), (groups, "group"), (scenes.Count, "scene") }.Where(c => c.Item1 > 0).Select(c => Count(c.Item1, c.Item2)));
        var pill = Ui.Button(Ui.Row(6, Ui.Icon(Icons.CheckCircle, 12, Ui.Green), Ui.Text(text, 11.5), Ui.Icon(showsFound ? Icons.ChevronDown : Icons.ChevronRight, 11, Ui.Secondary)), () =>
        {
            showsFound = !showsFound;
            Refresh();
        }, "What Relay found", 12, Ui.Fill);
        pill.HorizontalAlignment = HorizontalAlignment.Left;
        yield return pill;
        if (!showsFound) yield break;
        Control List(string title, IEnumerable<Control> rows)
        {
            var column = Ui.Column(4, Ui.Text(title, 11, 600, Ui.Secondary));
            foreach (var row in rows) column.Children.Add(row);
            return column;
        }
        Control Light(LightDevice l) => Ui.Split(Ui.Text(l.Name, 12), Ui.Text(string.Join(" · ", new[] { l.Model, l.Scenes.Count > 0 ? Count(l.Scenes.Count, "scene") : null }.OfType<string>()), 11, 400, Ui.Secondary));
        if (groups < lights.Count) yield return List("Devices", lights.Where(l => !l.IsGroup).Select(Light));
        if (groups > 0) yield return List("Groups", lights.Where(l => l.IsGroup).Select(Light));
        if (scenes.Count > 0) yield return List("Scenes", scenes.Select(s => Ui.Text(s.Scene.Name, 12)));
    }

    private async void Work(LightProfile item, Func<Task<string>> ask, bool keepsError)
    {
        int mine = edit;
        (message, isBusy) = (null, true);
        Refresh();
        (string, bool) said;
        try { said = (await ask(), false); }
        catch (GearException e) { said = (e.Message, true); }
        if (mine != edit || !IsEditing) return;
        if (!said.Item2 || keepsError) item.Tested(said.Item1, Gear.Network.Now());
        (message, isBusy) = (said, false);
        Refresh();
    }

    private void Pair(LightProfile item) => Work(item, async () =>
    {
        var (key, bridge) = await Gear.Lights.Pair(item);
        typedKeys[item.SecretId] = key;
        if (bridge is not null) item.Bridge = bridge;
        return "Hue bridge paired successfully.";
    }, false);

    /// <summary>Asks for the lights, which changes none of them.</summary>
    private void Find(LightProfile item, bool tests) => Work(item, async () =>
    {
        var lights = await Gear.Lights.List(item, KeyOf(item));
        item.Lights = lights;
        bool isGovee = item.Provider == LightProfile.Govee;
        string s = lights.Count == 1 ? "" : "s";
        return isGovee && lights.Count == 0 ? "Connected to Govee, but no supported lights or plugs were returned for this account."
            : !tests ? $"Discovered {lights.Count} device{s}." : isGovee ? $"Connection validated. Found {lights.Count} compatible Govee device{s}." : "Connection validated successfully.";
    }, true);

    protected override void Saved(LightProfile item)
    {
        edit++;
        foreach (var (id, key) in typedKeys) Gear.Connections.SetSecret(id, key);
        // Learned while this was open.
        if (Gear.Connections.Lights.FirstOrDefault(p => Json.SameId(p.Id, item.Id)) is { } saved && saved.Host == item.Host && item.Bridge is null) item.Bridge = saved.Bridge;
    }
}
