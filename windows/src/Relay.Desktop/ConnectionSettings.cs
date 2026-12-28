using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>A Settings page listing saved connections, each tested as the page opens.</summary>
public abstract class ConnectionsPage<T> : UserControl where T : JsonModel
{
    private readonly Dictionary<string, (bool? Works, int Milliseconds, string? Error)> tests = [];
    private T? editing;
    private bool isNew;
    private string? listed;

    protected Gear Gear { get; }

    protected ConnectionsPage(Gear gear) => Gear = gear;

    /// <summary>Where <see cref="Connections"/> keeps these.</summary>
    protected abstract string Kind { get; }
    protected abstract string Title { get; }
    protected virtual bool IsPreview => false;
    protected bool IsEditing => editing is not null && VisualRoot is not null;
    protected abstract string Intro { get; }
    protected abstract string Empty { get; }
    protected abstract string Footnote { get; }
    protected abstract Button Help { get; }
    protected abstract IReadOnlyList<T> Items { get; }
    protected abstract T New();
    protected abstract (string Name, Endpoint Endpoint) Describe(T item);
    protected virtual bool IsOn(T item) => true;

    /// <summary>What one of these is called, such as "Resolume Connection".</summary>
    protected virtual string Noun => $"{Title} Connection";
    protected virtual string AddLabel => "Add Profile";
    protected virtual string Heading => "Saved Connections";

    /// <summary>The second line of a row.</summary>
    protected virtual string Detail(T item) => Describe(item).Endpoint.ToString();
    protected virtual bool CanSave(T item) => Describe(item).Endpoint.Url("/") is not null;

    /// <summary>The button at the end of a row, such as the one that turns a connection on.</summary>
    protected abstract Control Action(T item);
    protected abstract Control[] Fields(T item);
    protected virtual void Saved(T item) { }
    protected abstract Task Test(T item);
    /// <summary>Whether it answers at all. Some gear only listens, so there's nothing to say but that it's set up.</summary>
    protected virtual bool Answers(T item) => true;
    /// <summary>How a row looks when it isn't tested as the page opens.</summary>
    protected virtual (IBrush Color, string Word)? Look(T item) => null;
    /// <summary>One was opened to be changed.</summary>
    protected virtual void Began(T item) { }
    protected virtual Control? More => null;

    /// <summary>What goes under the fields of one that's already saved, and takes effect at once.</summary>
    protected virtual Control? Beside(T item) => null;

    /// <summary>Another button beside the one that adds.</summary>
    protected virtual Button? Finder => null;

    /// <summary>Something that takes the page's place until it's closed, such as a scan.</summary>
    protected Control? Instead { get; set; }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        Gear.Connections.Changed += Changed;
        Changed();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        Gear.Connections.Changed -= Changed;
        base.OnDetachedFromVisualTree(e);
    }

    /// <summary>Other settings are saved in the same place. Drawing again for those would take the slider out from under the pointer.</summary>
    private void Changed()
    {
        string now = string.Join('\n', Items.Select(i => i.Json.ToJsonString())) + Gear.Connections.Value(Kind + "Active");
        if (now == listed) return;
        listed = now;
        if (Done is null)
            foreach (var item in Items.Where(i => !tests.ContainsKey(i.Id))) Check(item);
        if (editing is null && Instead is null) Refresh();
    }

    protected async void Check(T item)
    {
        if (!IsOn(item) || !Answers(item) || Look(item) is not null)
        {
            // Turning it on tests it.
            tests.Remove(item.Id);
            return;
        }
        tests[item.Id] = default;
        var started = Gear.Network.Now();
        try
        {
            await Test(item);
            tests[item.Id] = (true, Math.Max(0, (int)(Gear.Network.Now() - started).TotalMilliseconds), null);
        }
        catch (GearException e) { tests[item.Id] = (false, 0, e.Message); }
        if (VisualRoot is not null && editing is null && Instead is null) Refresh();
    }

    protected void Refresh() => Content = SettingsPanel.Frame(Title, IsPreview ? Ui.Row(8, NodeCard.Preview(Ui), Help) : Help, Instead ?? (editing is { } item ? Editor(item) : List()));

    private StackPanel List()
    {
        var add = Ui.Button(Ui.Row(6, Ui.Icon(Icons.Plus, 12), Ui.Text(AddLabel, 13, 500)), () => Edit(New(), true), null, 7, Ui.Fill);
        AutomationProperties.SetName(add, AddLabel);
        var rows = Ui.Column(4);
        foreach (var item in Items) rows.Children.Add(Row(item));
        var card = Ui.Card(Heading, Ui.Split(Ui.Wrapped(Intro, 11), Finder is { } finder ? Ui.Row(8, finder, add) : add), rows.Children.Count > 0 ? rows : Ui.Wrapped(Empty), Ui.Wrapped(Footnote, 11));
        var page = Ui.Column(16, card);
        if (More is { } more) page.Children.Add(more);
        return page;
    }

    private Grid Row(T item)
    {
        var (name, detail) = (Describe(item).Name, Detail(item));
        var (color, word) = Look(item) is { } look ? look : !IsOn(item) ? (Ui.White(0.2), "Disabled") : !Answers(item) ? (Ui.White(0.5), "Ready to send") : tests.GetValueOrDefault(item.Id) switch
        {
            { Works: true } t => ((IBrush)Ui.Lime, $"Connected · {t.Milliseconds} ms"),
            { Works: false } => (Ui.Red, "Connection failed"),
            _ => (Ui.Gold, "Testing…"),
        };
        var words = Ui.Column(2, Ui.Text(name, 13, 500), Ui.Text(detail, 11, 400, Ui.Secondary), Ui.Text(word, 11, 600, Ui.Secondary));
        if (IsOn(item) && tests.GetValueOrDefault(item.Id).Error is { } error) words.Children.Add(Ui.Wrapped(error, 11, Ui.Red));
        var dot = new Ellipse { Width = 10, Height = 10, Fill = color, VerticalAlignment = VerticalAlignment.Center };
        var row = Ui.Button(Ui.Row(12, dot, words), () => Edit(item, false), null, 8, Ui.Fill);
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(12, 8));
        AutomationProperties.SetName(row, $"{name}, {detail}, {word}");
        return Ui.Split(row, Action(item));
    }

    /// <summary>What to do once the one being added is saved or cancelled, when that's all the page was opened for.</summary>
    protected Action? Done { get; init; }

    protected void Edit(T item, bool added)
    {
        // Changes go to a copy, so Cancel has nothing to put back.
        (editing, isNew) = (added ? item : Copy(item), added);
        Began(editing);
        Refresh();
    }

    protected abstract T Copy(T item);

    private StackPanel Editor(T item)
    {
        var save = Ui.Prominent("Save", () =>
        {
            editing = null;
            Saved(item);
            Gear.Connections.Put(Kind, item);
            if (Done is { } done)
            {
                done();
                return;
            }
            Check(item);
            Refresh();
        });
        void Allow() => save.IsEnabled = CanSave(item);
        var fields = Ui.Card(isNew ? $"Add {Noun}" : $"Edit {Noun}", Fields(item));
        fields.AddHandler(TextBox.TextChangedEvent, (_, _) => Allow());
        Allow();
        var left = Ui.Row(8, Ui.Plain("Cancel", () =>
        {
            editing = null;
            if (Done is { } done) done();
            else Refresh();
        }));
        if (!isNew) left.Children.Add(Ui.Plain("Delete", () => { editing = null; Gear.Connections.Remove(Kind, item.Id); }, Ui.Red));
        var page = Ui.Column(16, fields, Ui.Split(left, save));
        if (!isNew && Beside(item) is { } beside) page.Children.Insert(1, beside);
        return page;
    }

    protected static Grid Wide(string label, Control field)
    {
        var grid = Ui.Setting(label, field);
        grid.ColumnDefinitions = new ColumnDefinitions("130,*");
        return grid;
    }

    protected static Control[] Address(Func<Endpoint> get, Action<Endpoint> set, string hint) =>
    [
        Wide("Host / IP", Ui.Field("Host / IP", get().Host, v => set(get() with { Host = v.Trim() }), hint)),
        Wide("Port", Left(Ui.Field("Port", get().Port.ToString(), v => set(get() with { Port = int.TryParse(v.Trim(), out int port) ? port : 0 })), 90)),
    ];

    protected static TextBox Left(TextBox box, double width)
    {
        (box.Width, box.HorizontalAlignment) = (width, HorizontalAlignment.Left);
        return box;
    }
}

public sealed class ResolumeSettingsPage(Gear gear) : ConnectionsPage<ResolumeProfile>(gear)
{
    protected override string Kind => "resolume";
    protected override string Title => "Resolume";
    protected override string Intro => "Configure the Resolume connection used by Resolume modules. Enable the ones you want active.";
    protected override string Empty => "No saved connections yet. Add a profile to start polling via REST.";
    protected override string Footnote => "Tip: Relay can read several Resolume computers at the same time. Click a connection to edit it.";

    protected override Button Help => SettingsPanel.Help("How to connect Resolume", "Connect Resolume",
        "Enable Resolume’s HTTP/REST API and use the host/port shown in Resolume.",
        "1. Enable the REST API / Web Server in Resolume.\n2. Use the host IP and port (typically 8080).\n3. Add a profile and Relay will verify it automatically.");

    protected override IReadOnlyList<ResolumeProfile> Items => Gear.Connections.Resolume;
    protected override ResolumeProfile New() => ResolumeProfile.Create();
    protected override ResolumeProfile Copy(ResolumeProfile item) => new((System.Text.Json.Nodes.JsonObject)item.Json.DeepClone());
    protected override (string, Endpoint) Describe(ResolumeProfile item) => (item.Name.Length > 0 ? item.Name : "Resolume", item.Endpoint);
    protected override bool IsOn(ResolumeProfile item) => item.IsEnabled;
    protected override Task Test(ResolumeProfile item) => ResolumeMonitor.Read(item.Endpoint, Gear.Network, default);

    protected override Control Action(ResolumeProfile item) => Ui.Switch($"{Describe(item).Item1} enabled", item.IsEnabled, on =>
    {
        item.IsEnabled = on;
        Gear.Connections.Put(Kind, item);
    });

    protected override Control[] Fields(ResolumeProfile item) =>
    [
        Wide("Name", Ui.Field("Name", item.Name, v => item.Name = v.Trim(), "Front Wall")),
        .. Address(() => item.Endpoint, v => item.Endpoint = v, "10.0.0.10"),
        Ui.Setting("Enabled", Ui.Switch("Enabled", item.IsEnabled, on => item.IsEnabled = on)),
    ];
}

public sealed class ProPresenterSettingsPage(Gear gear) : ConnectionsPage<ProPresenterProfile>(gear)
{
    private string? password;

    protected override string Kind => "proPresenter";
    protected override string Title => "ProPresenter";
    protected override string Intro => "ProPresenter modules read these. Relay finds out by itself which way each one answers.";
    protected override string Empty => "No saved connections yet. Click Add Profile.";
    protected override string Footnote => "Click a connection to edit it. Use ✓ to set as the active connection.";

    protected override Button Help => SettingsPanel.Help("How to connect ProPresenter", "Connect ProPresenter",
        "Make sure ProPresenter’s network/remote control is enabled, then enter the host and port.",
        "1. Enable ProPresenter’s network/remote control settings.\n2. Use the same host (IP) and port configured in ProPresenter.\n3. If a password is set, add it here.");

    protected override IReadOnlyList<ProPresenterProfile> Items => Gear.Connections.ProPresenter;
    protected override ProPresenterProfile New() => ProPresenterProfile.Create();
    protected override ProPresenterProfile Copy(ProPresenterProfile item) => new((System.Text.Json.Nodes.JsonObject)item.Json.DeepClone());
    protected override (string, Endpoint) Describe(ProPresenterProfile item) => (item.Name.Length > 0 ? item.Name : "ProPresenter", item.Endpoint);

    protected override Task Test(ProPresenterProfile item) =>
        new ProPresenterClient(item.Endpoint, Gear.Connections.Secret(item.Id), item.Transport, Gear.Network).Get("/v1/status/slide", default);

    protected override Control Action(ProPresenterProfile item)
    {
        bool active = Json.SameId(Gear.Connections.ProPresenterFor(null)?.Id, item.Id);
        return Ui.Glyph(Icons.CheckCircle, active ? "Active connection" : "Use this connection", () => Gear.Connections.SetValue("proPresenterActive", item.Id), active ? Ui.Accent : null, 18);
    }

    protected override Control[] Fields(ProPresenterProfile item)
    {
        password = null;
        var secret = Ui.Field("Password / Token (optional)", Gear.Connections.Secret(item.Id), v => password = v, "Leave blank if ProPresenter has no password set");
        secret.PasswordChar = '•';
        return
        [
            Wide("Name", Ui.Field("Name", item.Name, v => item.Name = v.Trim(), "e.g. Main Room, Youth, Overflow")),
            .. Address(() => item.Endpoint, v => item.Endpoint = v, "e.g. 192.168.1.50"),
            Wide("Password / Token", secret),
            Ui.Wrapped("The password is optional. It's stored encrypted on this PC and never saved in a dashboard. How ProPresenter answers is detected automatically.", 11),
        ];
    }

    protected override void Saved(ProPresenterProfile item)
    {
        if (password is not null) Gear.Connections.SetSecret(item.Id, password);
    }

    /// <summary>Kept while the page is open, so drawing the page again doesn't start another search.</summary>
    private FoundProPresenterCard? found;

    protected override Control More
    {
        get
        {
            found ??= new(Gear, profile => Edit(profile, true));
            (found.Parent as Panel)?.Children.Remove(found);
            return Ui.Column(16, found, Polling);
        }
    }

    private Border Polling => Ui.Card("Polling",
        Inspector.SliderRow("Every", Gear.ProPresenterInterval, 0.2, 5, 0.5, "s",
            v => Gear.Connections.EditSettings("proPresenterSettings", o => o["pollInterval"] = Math.Round(v, 1))),
        Ui.Wrapped("Relay can poll ProPresenter for status updates at this interval.", 11));
}
