using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Headless.XUnit;
using Avalonia.Media.Imaging;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

public sealed partial class WindowTests
{
    private LinkService Sharing => window.Modules.Link!;

    private Control Named(string name)
    {
        Settle();
        return window.GetVisualDescendants().OfType<Control>().First(c => c.IsEffectivelyVisible && AutomationProperties.GetName(c) == name);
    }

    private static MenuItem InMenu(MenuFlyout menu, string header) => menu.Items.OfType<MenuItem>().First(i => i.Header as string == header);

    private MenuFlyout OthersMenu() => OpenMenu("Other Computers");

    private MenuFlyout OpenMenu(string name)
    {
        var button = Find<Button>(name);
        Click(button);
        var menu = (MenuFlyout)FlyoutBase.GetAttachedFlyout(button)!;
        Assert.True(menu.IsOpen);
        Assert.All(menu.Items.OfType<MenuItem>(), i => Assert.True(i.IsEffectivelyVisible && i.Bounds.Height > 0));
        return menu;
    }

    private static void Choose(MenuFlyout menu, string header)
    {
        InMenu(menu, header).RaiseEvent(new Avalonia.Interactivity.RoutedEventArgs(MenuItem.ClickEvent));
        menu.Hide();
        Settle();
    }

    [AvaloniaFact]
    public void The_more_menu_shows_its_commands()
    {
        window.New(1920, 1080);
        Assert.Contains(OpenMenu("More").Items.OfType<MenuItem>(), i => i.Header as string == "Home");
    }

    [AvaloniaFact]
    public async Task A_person_tile_shows_the_photo_from_the_macs_folder()
    {
        using var mac = new TestComputer(network, "Stage Mac");
        mac.Session.AddTile(null, ModuleModel.CreatePerson("Ann", "Lee", "Vocals"));
        mac.Session.EditTile("Size", t => t.Json["size"] = Relay.Core.Json.Pair(420, 420));
        mac.Session.SelectTile(null);
        mac.Session.RenameTab("Stage");
        mac.Sharing.Share(0);
        string photo = Path.Combine(mac.Folder, "Ann Lee.png");
        SaveStripes(photo);
        List<string> asked = [];
        mac.Link.PersonPhoto = name =>
        {
            asked.Add(name);
            return name == "Ann Lee.png" ? photo : null;
        };
        Sharing.Start();
        window.New(1920, 1080);
        await Until(() => Sharing.Nearby.Count == 1);
        _ = Sharing.Link(mac.Id, "connect");
        await Until(() => mac.Link.Requests.Count == 1);
        mac.Link.Approve(mac.Link.Requests[0].RequestId);
        await Until(() => Sharing.IsLinked(mac.Id) && Sharing.SharedBy(mac.Id).Count == 1 && Shows("Other Computers"));
        Settle();
        Choose(OthersMenu(), "Edit “Stage” Together");
        Image? Photo() => window.GetVisualDescendants().OfType<PersonPhotoView>().SelectMany(v => v.GetVisualDescendants()).OfType<Image>().FirstOrDefault(i => i.IsEffectivelyVisible && i.Source is not null);
        await Until(() => Photo() is not null);
        Session.SelectTile(Session.Tab!.Tiles.First().Id);
        OpenSidebar();
        Snapshot("person-photo-shared");
        int before = asked.Count;
        Session.EditTile("Rename", t => t.Name = "Singer");
        await Until(() => Photo() is not null);
        Assert.Equal(before, asked.Count);
        Click(Find<ToggleButton>("Show photo background"));
        await Until(() => Photo() is null);
    }

    private static void SaveStripes(string path)
    {
        var picture = new RenderTargetBitmap(new(300, 400));
        using (var draw = picture.CreateDrawingContext())
            for (int i = 0; i < 8; i++) draw.FillRectangle(i % 2 == 0 ? Avalonia.Media.Brushes.SteelBlue : Avalonia.Media.Brushes.Tomato, new(0, i * 50, 300, 50));
        using var file = File.Create(path);
        picture.Save(file, new PngBitmapEncoderOptions());
    }

    [AvaloniaFact]
    public async Task Links_a_mac_and_edits_its_tab_together()
    {
        using var mac = new TestComputer(network, "Stage Mac");
        mac.Session.AddTile(null, ModuleModel.CreateText("Welcome"));
        mac.Session.EditTile("Rename", t => t.Name = "Lyrics");
        mac.Session.SelectTile(null);
        mac.Session.RenameTab("Stage");
        mac.Sharing.Share(0);
        Sharing.Start();
        window.New(1920, 1080);
        window.OpenSettings("Linked Computers");
        await Until(() => Shows("Stage Mac") && Shows("Not linked"));
        Snapshot("linked-computers-found");
        Click(WithText("Link…"));
        await Until(() => mac.Link.Requests.Count == 1 && Shows(mac.Link.Requests[0].Code));
        Snapshot("linked-computers-waiting");
        mac.Link.Approve(mac.Link.Requests[0].RequestId);
        await Until(() => ShowsPart("Connected · sharing everything · 1 tab to edit together"));
        Snapshot("linked-computers-linked");
        Click(WithText("Done"));

        await Until(() => Shows("Other Computers"));
        Choose(OthersMenu(), "Edit “Stage” Together");
        await Until(() => Session.File!.Tabs.Count == 2 && Session.Tab!.Name == "Stage");
        await Until(() => Shows("From Stage Mac"));
        mac.Session.SelectTile(mac.Session.Tab!.Tiles.First().Id);
        await Until(() => Shows("Stage Mac"));
        Snapshot("shared-tab");
        mac.Session.SelectTile(null);

        Session.SelectTile(Session.Tab!.Tiles.First().Id);
        Session.EditTile("Rename", t => t.Name = "From the PC");
        Session.SelectTile(null);
        await Until(() => mac.Session.Tab!.Tiles.First().Name == "From the PC");

        window.OpenTabSettings(false);
        await Until(() => Shows("Stage Mac’s Tab"));
        Snapshot("shared-tab-settings");
        Click(WithText("Cancel"));

        mac.Link.SetOn(false);
        await Until(() => Shows("“Stage” lost its connection to Stage Mac"));
        Snapshot("shared-tab-lost");
        Click(WithText("Wait for Stage Mac"));
        await Until(() => Shows("Not connected"));
        Session.SelectTile(Session.Tab!.Tiles.First().Id);
        Session.EditTile("Rename", t => t.Name = "Mine");
        Session.SelectTile(null);
        mac.Session.SelectTile(mac.Session.Tab!.Tiles.First().Id);
        mac.Session.EditTile("Rename", t => t.Name = "Theirs");
        mac.Session.SelectTile(null);
        mac.Link.SetOn(true);
        await Until(() => Shows("“Stage” was edited on both computers"));
        Snapshot("shared-tab-conflict");
        Click(WithText("Use Stage Mac’s Version"));
        await Until(() => Session.Tab!.Tiles.First().Name == "Theirs");
        await Until(() => Shows("From Stage Mac"));
    }

    [AvaloniaFact]
    public async Task Shows_which_computer_sends_and_moves_it_here()
    {
        var bench = new AutomationBench();
        bench.Link(bench.Add("moduleGroup.oscReceive"), bench.Osc("/sent"));
        using var mac = new TestComputer(network, "Stage Mac");
        mac.Automate(bench.Session.File!);
        Sharing.Start();
        await Until(() => mac.Link.Nearby.Count == 1);
        var asking = mac.Link.Link(Sharing.DeviceId, "connect");
        await Until(() => Sharing.Requests.Count == 1);
        Sharing.Approve(Sharing.Requests[0].RequestId);
        Assert.Null(await asking);
        (window.Width, window.Height) = (1600, 900);
        window.New(1920, 1080);
        Session.Open(DashboardFile.Parse(bench.Session.File!.ToBytes()), null);
        await Until(() => Shows("Stage Mac Sends"));
        Click(Named("Stage Mac Sends"));
        Settle();
        Snapshot("runner-other");

        mac.Session.EditBoard("x", g => g.Add("utility.toggle", 0, 0));
        await Until(() => Shows("Differs on Stage Mac"));
        Click(Named("Differs on Stage Mac"));
        Snapshot("runner-different");
        mac.Session.Undo();
        await Until(() => Shows("Stage Mac Sends"));

        mac.Link.HoldAsked = (_, _) => false;
        window.Modules.Automations.Runtime.SetHeld(true);
        await Until(() => Shows("Stage Mac Isn’t Held"));
        Snapshot("runner-hold-problem");
        Click(WithText("Dismiss"));

        window.Modules.Runner.RunHere();
        await Until(() => mac.Runner.State == RunnerState.HeldBy && !Shows("Stage Mac Sends"));
        // The toolbar hides itself in Live Mode.
        Assert.Null(RunnerBadge.For(window.Modules.Runner, isLive: false));
        Assert.Equal("Sends from Here", AutomationProperties.GetName(RunnerBadge.For(window.Modules.Runner, isLive: true)!));
        Session.EditBoard("Add Node", g =>
        {
            var gear = g.Add("action.oscSend", 0, 0);
            var node = g.Json.Arr("moduleGroupNodeInstances")!.OfType<System.Text.Json.Nodes.JsonObject>().First(n => n.Str("id") == gear.Id);
            node["groupKey"] = Relay.Core.Automation.NodeCatalog.All.First(k => !k.OnWindows && k.Category == Relay.Core.Automation.NodeCategory.Actions).Key;
        });
        string trigger = Session.Board!.Nodes.Values.First(n => n.Kind.Key == "moduleGroup.oscReceive").Id, missing = Session.Board.Nodes.Values.First(n => !n.Kind.OnWindows).Id;
        Session.EditBoard("Link Nodes", g => g.Link(g.Nodes[trigger], Relay.Core.Automation.Ports.Node(trigger), g.Nodes[missing]));
        await Until(() => Shows("Some Sends Are Missing"));
        Click(Named("Some Sends Are Missing"));
        Settle();
        Snapshot("runner-missing");
    }

    [AvaloniaFact]
    public async Task Asks_before_letting_another_computer_in_and_waits_for_live_mode_to_end()
    {
        using var mac = new TestComputer(network, "Stage Mac");
        Sharing.Start();
        window.New(1920, 1080);
        Session.SetLive(true);
        await Until(() => mac.Link.Nearby.Count == 1);
        var asking = mac.Link.Link(Sharing.DeviceId, "connect");
        await Until(() => Shows("A computer wants to link"));
        Assert.False(Shows("Approve"));
        Snapshot("link-request-live");
        Session.SetLive(false);
        await Until(() => Shows("“Stage Mac” wants to link") && Shows(mac.Link.Outgoing!.Code!));
        Snapshot("link-request");
        Click(WithText("Approve"));
        Assert.Null(await asking);
        await Until(() => Shows("Computers Linked"));
        Assert.True(Sharing.IsLinked(mac.Id));
    }

    [AvaloniaFact]
    public async Task Shares_from_the_tab_menu_and_shows_a_picture_of_a_tab_to_others()
    {
        using var mac = new TestComputer(network, "Stage Mac");
        Sharing.Start();
        window.New(1920, 1080);
        Session.AddTile(null, ModuleModel.CreateText("Hello from the PC"));
        Session.EditTile("Look", t => t.SetBackground(new(0.8, 0.1, 0.1, 1)));
        Session.SelectTile(null);
        await Until(() => mac.Link.Nearby.Count == 1);
        var asking = mac.Link.Link(Sharing.DeviceId, "connect");
        await Until(() => Sharing.Requests.Count == 1);
        Sharing.Approve(Sharing.Requests[0].RequestId);
        Assert.Null(await asking);

        await Until(() => mac.Link.OfferedBy(Sharing.DeviceId).Count == 1);
        var offered = mac.Link.OfferedBy(Sharing.DeviceId)[0];
        byte[]? picture = null;
        await Until(() => mac.Link.FetchPicture(Sharing.DeviceId, offered.ShareId) is { } fetch && Wait(fetch, ref picture));
        using (var image = new Bitmap(new MemoryStream(picture!)))
        {
            Assert.Equal((1920, 1080), (image.PixelSize.Width, image.PixelSize.Height));
            if (Environment.GetEnvironmentVariable("RELAY_SCREENSHOTS") is { Length: > 0 } target) await File.WriteAllBytesAsync(Path.Combine(target, "picture-for-others.png"), picture!, TestContext.Current.CancellationToken);
        }
        Assert.Equal(FetchProblem.None, await mac.Sharing.Copy(offered));
        Assert.Equal(2, mac.Session.File!.Tabs.Count);

        var pill = Find<Button>("Tab 1");
        var share = pill.ContextMenu!.Items.OfType<MenuItem>().First(i => i.Header as string == "Share This Tab for Editing");
        share.RaiseEvent(new Avalonia.Interactivity.RoutedEventArgs(MenuItem.ClickEvent));
        await Until(() => mac.Link.SharedBy(Sharing.DeviceId).Count == 1);
        Assert.Equal(FetchProblem.None, await mac.Sharing.Open(mac.Link.SharedBy(Sharing.DeviceId)[0]));
        Session.SelectTile(Session.Tab!.Tiles.First().Id);
        Session.EditTile("Rename", t => t.Name = "Moved");
        await Until(() => mac.Session.Tab!.Tiles.First().Name == "Moved");

        static bool Wait(Task<byte[]?> fetch, ref byte[]? into)
        {
            for (int i = 0; i < 200 && !fetch.IsCompleted; i++)
            {
                Settle();
                Thread.Sleep(5);
            }
            into = fetch.IsCompleted ? fetch.Result : null;
            return into is not null;
        }
    }

    [AvaloniaFact]
    public async Task Views_another_computers_tab()
    {
        using var mac = new TestComputer(network, "Stage Mac");
        byte[] picture;
        using (var bitmap = new RenderTargetBitmap(new(192, 108)))
        {
            var red = new Border { Background = Avalonia.Media.Brushes.Firebrick, Width = 192, Height = 108 };
            red.Measure(new(192, 108));
            red.Arrange(new(0, 0, 192, 108));
            bitmap.Render(red);
            using var stream = new MemoryStream();
            bitmap.Save(stream, new PngBitmapEncoderOptions());
            picture = stream.ToArray();
        }
        mac.Sharing.Draw = _ => Task.FromResult<byte[]?>(picture);
        Sharing.Start();
        window.New(1920, 1080);
        await Until(() => mac.Link.Nearby.Count == 1);
        var asking = mac.Link.Link(Sharing.DeviceId, "connect");
        await Until(() => Sharing.Requests.Count == 1);
        Sharing.Approve(Sharing.Requests[0].RequestId);
        await asking;
        await Until(() => Shows("Other Computers"));
        Choose(OthersMenu(), "View “Tab 1”");
        await Until(() => Shows("Viewing “Tab 1” on Stage Mac") && window.GetVisualDescendants().OfType<Image>().Any(i => i.IsEffectivelyVisible && i.Source is not null));
        Snapshot("viewing");
        Click(WithText("Stop Viewing"));
        Assert.False(Shows("Viewing “Tab 1” on Stage Mac"));
    }
}
