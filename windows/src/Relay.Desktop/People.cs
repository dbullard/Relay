using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>Photos in the Person Images Folder, matched to people by name.</summary>
public sealed class PeoplePhotos(AppSettings settings)
{
    private static readonly string[] Types = [".png", ".jpg", ".jpeg", ".heic", ".heif"];
    /// <summary>What another computer may ask for. It opens them itself.</summary>
    private static readonly string[] Shareable = [".png", ".jpg", ".jpeg", ".heic", ".gif", ".webp", ".bmp", ".tif", ".tiff"];
    private readonly Dictionary<(string Path, int Width), (DateTime Written, Bitmap? Photo)> loaded = [];
    private Dictionary<string, string> files = [];
    private (string? Folder, DateTime Written) listed;

    /// <summary>Called when a photo that takes a while to open is ready, so tiles are drawn again with it.</summary>
    public Action Loaded { get; set; } = () => { };

    private async void Open(string path, int width, DateTime written)
    {
        if (await Task.Run(() => Pictures.Open(path, Math.Max(width, 512))) is not { } photo || !loaded.TryGetValue((path, width), out var known) || known.Written != written) return;
        loaded[(path, width)] = (written, photo);
        Loaded();
    }

    public Bitmap? Find(string name, string? id = null, int width = 256)
    {
        string? folder = settings.PersonImagesFolder;
        if (string.IsNullOrEmpty(folder) || !Directory.Exists(folder)) return null;
        try
        {
            var written = Directory.GetLastWriteTimeUtc(folder);
            if (listed != (folder, written))
            {
                files = Directory.EnumerateFiles(folder).Where(f => Types.Contains(Path.GetExtension(f).ToLowerInvariant()))
                    .GroupBy(f => TeamGear.Normal(Path.GetFileNameWithoutExtension(f))).ToDictionary(g => g.Key, g => g.First());
                listed = (folder, written);
            }
            string? path = id?.Trim() is { Length: > 0 } key ? files.GetValueOrDefault(TeamGear.Normal(key)) : null;
            path ??= files.GetValueOrDefault(TeamGear.Normal(name));
            if (path is null) return null;
            return Load(path, width);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    /// <summary>A photo from a file, made no wider than it's shown.</summary>
    public Bitmap? Load(string? path, int width = 256)
    {
        try
        {
            if (string.IsNullOrEmpty(path) || !File.Exists(path)) return null;
            var changed = File.GetLastWriteTimeUtc(path);
            if (loaded.TryGetValue((path, width), out var known) && known.Written == changed) return known.Photo;
            if (Pictures.IsHeic(path))
            {
                loaded[(path, width)] = (changed, null);
                Open(path, width, changed);
                return null;
            }
            Bitmap? photo = null;
            try
            {
                using var stream = File.OpenRead(path);
                photo = Bitmap.DecodeToWidth(stream, width);
            }
            catch (Exception e) when (e is ArgumentException or InvalidOperationException) { }
            loaded[(path, width)] = (changed, photo);
            return photo;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    /// <summary>
    /// The file another computer asks for by name. Only a picture directly in the folder counts, so a name can't
    /// reach anything else on this computer.
    /// </summary>
    public string? Named(string name)
    {
        if (settings.PersonImagesFolder is not { Length: > 0 } folder || name.Contains("..") || name.IndexOfAny(['/', '\\', ':']) >= 0 || name.Any(char.IsControl)
            || !Shareable.Contains(Path.GetExtension(name).ToLowerInvariant())) return null;
        string path = Path.Combine(folder, name);
        return File.Exists(path) ? path : null;
    }

    /// <summary>A round photo, or the first letters of the name.</summary>
    public static Border Circle(string name, double diameter, Bitmap? photo, IBrush fill, double letters = 0.42, IBrush? ink = null)
    {
        var parts = name.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        string initials = parts.Length == 0 ? "?" : string.Concat(parts.Take(2).Select(p => char.ToUpperInvariant(p[0])));
        var text = OnBlack.Text(initials, diameter * letters, 700, ink ?? OnBlack.Secondary);
        text.HorizontalAlignment = HorizontalAlignment.Center;
        return new Border
        {
            Width = diameter, Height = diameter, CornerRadius = new(diameter / 2), VerticalAlignment = VerticalAlignment.Center,
            Background = photo is null ? fill : new ImageBrush(photo) { Stretch = Stretch.UniformToFill }, Child = photo is null ? text : null,
        };
    }
}

/// <summary>Views for the modules that read rosters.</summary>
internal static class RosterViews
{
    /// <summary>A capsule around a few words.</summary>
    public static Border Capsule(string text, double size, int weight, IBrush color, IBrush fill, Thickness padding)
    {
        var words = OnBlack.Text(text, size, weight, color);
        words.TextTrimming = TextTrimming.CharacterEllipsis;
        return new Border { Child = words, Padding = padding, CornerRadius = new(99), Background = fill, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center };
    }

    public static Control Picker(ModuleModel module, TileModel tile, TabModel tab, ModuleContext context)
    {
        var s = module.Settings;
        var shown = PickerValue.From(context.File(), tab, s);
        var text = new TileText(tile, 28, 700);
        var align = ModuleViews.Horizontal(tile.TextJustification);
        var stack = OnBlack.Column(8);
        if ((s.Str("header") ?? "Picker").Trim() is { Length: > 0 } header)
        {
            var title = OnBlack.Text(text.Caps(header), 12, 600, Brushes.White);
            title.TextTrimming = TextTrimming.CharacterEllipsis;
            stack.Children.Add(new Border
            {
                Child = title, Padding = new(8, 4), CornerRadius = new(6), HorizontalAlignment = align,
                Background = s.Bool("showsHeaderBackground") ?? true ? new SolidColorBrush(Colors.Black, 0.35) : null,
            });
        }
        var value = OnBlack.Text(text.Caps(shown.Text), shown.Hint is null ? text.Size : Math.Min(text.Size, 20), text.Weight, shown.Hint is null ? text.Primary : text.Secondary);
        (value.TextWrapping, value.MaxLines, value.TextTrimming, value.TextAlignment, value.HorizontalAlignment) =
            (TextWrapping.Wrap, 2, TextTrimming.CharacterEllipsis, ModuleViews.Alignment(tile.TextJustification), align);
        stack.Children.Add(value);
        var chips = OnBlack.Row(6);
        chips.HorizontalAlignment = align;
        if ((s.Bool("showsColumnName") ?? true) && shown.Column is { Length: > 0 } column) chips.Children.Add(Capsule(column, 11, 500, text.Secondary, OnBlack.White(0.1), new(8, 3)));
        if (s.Bool("showsRowNumber") == true && shown.Row is { } row) chips.Children.Add(Capsule($"Row {row}", 11, 500, text.Secondary, OnBlack.White(0.1), new(8, 3)));
        if (shown.Hint is null && chips.Children.Count > 0) stack.Children.Add(chips);
        if (shown.Hint is { } hint)
        {
            var help = OnBlack.Wrapped(hint, 11.5);
            help.TextAlignment = value.TextAlignment;
            stack.Children.Add(help);
        }
        double inner = Math.Max(60, tile.Width - 2 * tile.ContentPadding - 24);
        stack.Width = inner;
        return new Viewbox
        {
            Child = stack, Margin = new(12, 10), Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly,
            HorizontalAlignment = align, VerticalAlignment = ModuleViews.Vertical(tile),
        };
    }

    public static Control Team(ModuleModel module, TabModel tab, ModuleContext context)
    {
        var settings = new RosterTeam(module.Json.Obj("rosterTeamAssignmentsConfig"));
        if (context.File() is not { } file || settings.Roster(file, tab) is not { } roster)
        {
            if (settings.RosterId is not null) return ModuleViews.Unavailable("This tile’s roster isn’t here", "Choose another in the tile’s settings.");
            bool joined = !string.IsNullOrEmpty(tab.Json.Str("syncGroupID")) && tab.Json.Bool("syncIsOwner") != true;
            return ModuleViews.Unavailable("No People roster", joined ? "Create one in Rosters on the computer that shares this tab." : "Create one in Rosters.");
        }
        var people = settings.People(roster);
        if (people.Count == 0) return ModuleViews.Unavailable("This roster has no people", "Add rows to it in Rosters.");

        var list = OnBlack.Column(8);
        var groups = settings.Groups ? people.GroupBy(p => p.Team ?? "").OrderBy(g => g.Key, StringComparer.CurrentCultureIgnoreCase) : people.GroupBy(_ => "");
        foreach (var group in groups)
        {
            if (group.Key.Length > 0)
            {
                var heading = OnBlack.Text(group.Key.ToUpperInvariant(), 12, 700, OnBlack.Secondary);
                heading.Margin = new(0, 4, 0, 0);
                list.Children.Add(heading);
            }
            var cards = OnBlack.Column(5);
            foreach (var person in group) cards.Children.Add(Card(person, settings, context));
            list.Children.Add(cards);
        }
        return new ScrollViewer { Content = new Border { Child = list, Padding = new(8, 6) }, HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled };
    }

    private static Border Card(RosterPerson person, RosterTeam settings, ModuleContext context)
    {
        var words = OnBlack.Column(4);
        words.VerticalAlignment = VerticalAlignment.Center;
        if (person.Position.Length > 0) words.Children.Add(Capsule(person.Position.ToUpperInvariant(), 11, 700, OnBlack.White(0.9), OnBlack.White(0.12), new(7, 3)));
        var name = OnBlack.Text(person.Name.Length > 0 ? person.Name : "—", 15, 600, Brushes.White);
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        words.Children.Add(name);
        if (person.Notes is { } text)
        {
            var notes = OnBlack.Wrapped(text, 12);
            (notes.FontWeight, notes.MaxLines, notes.TextTrimming) = (FontWeight.Medium, 2, TextTrimming.CharacterEllipsis);
            words.Children.Add(notes);
        }
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), ColumnSpacing = 10 };
        if (settings.ShowsAvatars) row.Children.Add(PeoplePhotos.Circle(person.Name, 44, context.People.Find(person.Name), OnBlack.White(0.12)));
        else row.ColumnDefinitions[0].Width = new(0);
        Grid.SetColumn(words, 1);
        row.Children.Add(words);
        if (person.Team is { } team && !settings.Groups)
        {
            var chip = Capsule(team, 11, 500, OnBlack.Secondary, OnBlack.White(0.1), new(6, 2));
            Grid.SetColumn(chip, 2);
            row.Children.Add(chip);
        }
        return new Border { Child = row, Padding = new(8, 5), CornerRadius = new(8), Background = OnBlack.White(0.05) };
    }
}
