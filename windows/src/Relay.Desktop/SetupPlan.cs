using System.Text.Json.Nodes;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Audio;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>A tile the Setup Wizard offers.</summary>
/// <param name="Key">What it's made from, such as "device:" and the device's id. The same each time the list is made.</param>
public sealed record SetupTile(string Key, string Title, string Subtitle, string Icon, Color Tint, Func<JsonObject> Module);

/// <summary>What the Setup Wizard would make: the tiles that are picked, and where they go. A port of the Mac's OnboardingBuildPlan.</summary>
public sealed class SetupPlan
{
    /// <summary>Tiles that work without more equipment. The rest is in the module picker once there's a dashboard.</summary>
    public static readonly IReadOnlySet<string> StarterTypes = new HashSet<string>
    {
        "pcoRundown", "pcoTeamAssignments", "rosterTeamAssignments", "person", "text", "image", "rosterPicker", "document", "webpage", "time", "separator", "timecode",
    };

    /// <summary>Tiles for what's set up on this computer. They start picked.</summary>
    public IReadOnlyList<SetupTile> FromSetup { get; }
    public IReadOnlyList<SetupTile> Starters { get; }
    public IReadOnlyList<SetupTile> Picked { get; }

    /// <summary>How many devices are for Automation only, such as consoles.</summary>
    public int WithoutTile { get; }
    public double Width { get; }
    public double Height { get; }

    /// <summary>Where each picked tile goes. Empty when nothing is picked, or when they don't fit.</summary>
    public IReadOnlyList<TileRect> Places { get; }
    public bool Fits => Places.Count == Picked.Count;

    /// <param name="left">Keys of tiles from the setup that were unpicked.</param>
    /// <param name="starters">Types of the starter tiles that were picked.</param>
    public SetupPlan(Connections connections, IReadOnlySet<string> left, IReadOnlySet<string> starters, (double Width, double Height) canvas)
    {
        (Width, Height) = canvas;
        var devices = connections.Devices.Where(d => d.IsEnabled).ToList();
        FromSetup = [.. devices.Select(For).OfType<SetupTile>(), .. connections.AudioInputs.Select(For)];
        WithoutTile = devices.Count(d => For(d) is null);
        Starters = [.. ModuleCatalog.Items.Where(i => StarterTypes.Contains(i.Type) && i.Create is not null).Select(i => new SetupTile($"starter:{i.Type}", i.Title, i.Subtitle, i.Icon, TintOf(i.Type), i.Create!))];
        Picked = [.. FromSetup.Where(t => !left.Contains(t.Key)), .. Starters.Where(t => starters.Contains(t.Key["starter:".Length..]))];
        Places = Layout(Picked.Count, Width, Height);
    }

    /// <summary>One tile gets the whole canvas. More are laid out the way Arrange › Fill does.</summary>
    public static IReadOnlyList<TileRect> Layout(int count, double width, double height)
    {
        var whole = new TileRect(0, 0, width, height);
        return count == 1 ? [whole] : [.. Arrangement.Fill([.. Enumerable.Range(0, count).Select(i => new PlacedTile($"{i}", whole))], true).Select(p => p.Rect)];
    }

    /// <summary>A new dashboard with the picked tiles on its only tab.</summary>
    public DashboardFile Create(string name)
    {
        var file = DashboardFile.CreateNew(Width, Height);
        var tab = file.Tabs[0];
        tab.Json["name"] = name.Trim() is { Length: > 0 } given ? given : "Tab 1";
        foreach (var (tile, place) in Picked.Zip(Places))
        {
            var json = TileModel.Create(tile.Title, place.X, place.Y, place.Width, place.Height, tile.Module());
            json["showsTitle"] = true;
            tab.TileArray.Add(json);
        }
        return file;
    }

    private static SetupTile? For(DeviceProfile device)
    {
        Func<JsonObject>? module = device.Kind switch
        {
            DeviceProfile.Shure => () =>
            {
                var made = ModuleModel.CreateShure();
                made.Obj("shureConfig")!["selectedChannel"] = new ChannelRef(device.Id, 1).ToJson();
                return made;
            },
            DeviceProfile.Sennheiser => () =>
            {
                var made = ModuleModel.CreateSennheiser();
                made.Obj("sennheiserConfig")!["externalDeviceID"] = device.Id;
                return made;
            },
            _ => null,
        };
        return module is null ? null : new($"device:{device.Id}", device.Name.Length > 0 ? device.Name : device.KindName, "Wireless mic and IEM status", Icons.Wireless, SetupColors.Wireless, module);
    }

    private static SetupTile For(AudioInput input) => new($"input:{input.Id}", input.Name, "Real-time frequency analyzer", Icons.Wave, SetupColors.Sound, () =>
    {
        var made = ModuleModel.CreateRta();
        made.Obj("kind")!.Obj("rta")!["inputID"] = input.Id;
        return made;
    });

    private static Color TintOf(string type) => type switch
    {
        "pcoRundown" or "pcoTeamAssignments" => SetupColors.PlanningCenter,
        "rosterTeamAssignments" or "person" or "rosterPicker" => SetupColors.People,
        "time" or "timecode" => SetupColors.Time,
        _ => SetupColors.Content,
    };
}

/// <summary>Each kind of thing in the Setup Wizard has one color, wherever it shows.</summary>
public static class SetupColors
{
    public static readonly Color PlanningCenter = Color.FromRgb(0x40, 0xC8, 0xE0), ProPresenter = Color.FromRgb(0xFF, 0x9F, 0x0A), LiveStream = Color.FromRgb(0xFF, 0x45, 0x3A),
        Sound = Color.FromRgb(0xBF, 0x5A, 0xF2), Wireless = Color.FromRgb(0x0A, 0x84, 0xFF), People = Color.FromRgb(0xFF, 0x37, 0x5F), Content = Color.FromRgb(0x5E, 0x5C, 0xE6), Time = Color.FromRgb(0xAC, 0x8E, 0x68);

    public static bool IsWireless(string deviceKind) => deviceKind is DeviceProfile.Shure or DeviceProfile.Sennheiser;
    public static Color Device(string kind) => IsWireless(kind) ? Wireless : Sound;
}
