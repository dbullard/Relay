using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>The cards that decide who a Person tile shows: a typed name, or whoever has a position in Planning Center.</summary>
internal sealed class PersonPicker(DashboardSession session, PlanningCenter planning, ModuleModel module)
{
    private static readonly TimeSpan TypingPause = TimeSpan.FromMilliseconds(600);
    private readonly JsonObject person = module.Settings, tab = session.Tab!.Json;
    private readonly StackPanel link = Ui.Column(6);
    private CancellationTokenSource? search;

    private void Edit(Action change, SessionChange kind = SessionChange.Structure, string? key = null) =>
        session.Edit("Change Person Settings", change, kind, key is null ? null : $"{key}-{module.Id}");

    private static Grid Wide(string label, Control field)
    {
        var grid = Ui.Setting(label, field);
        grid.ColumnDefinitions = new ColumnDefinitions("110,*");
        return grid;
    }

    private static TextBlock Note(string text) => Ui.Wrapped(text, 11);

    public IEnumerable<Control> Cards()
    {
        bool scheduled = person.Str("source") == "pcoTeam", configured = PlanningCenter.IsConfigured(session.Tab!);
        var source = Ui.Setting("Source", Ui.Segments([(false, "Custom", ""), (true, "PCO team", "")], scheduled, v => Edit(() => PersonPosition.SetSource(tab, person, v))));
        if (scheduled)
        {
            yield return Ui.Card("Person", [source, .. configured ? Positions() : TypedPosition()]);
            yield break;
        }
        yield return Ui.Card("Person", [source, .. Name(), Note("Photos in your photo folder are matched by first and last name. Leave Initials empty to use the first letters of the name.")]);
        if (!configured || !planning.IsSignedIn) yield break;
        ShowLink();
        link.DetachedFromVisualTree += (_, _) => search?.Cancel();
        yield return Ui.Card("Planning Center person", link);
    }

    // A position

    private IEnumerable<Control> Positions()
    {
        var teams = PersonPosition.Teams(tab).Keys.Order(StringComparer.CurrentCultureIgnoreCase).ToList();
        string team = person.Str("pcoTeamName") ?? "", position = person.Str("pcoPositionName")?.Trim() ?? "";
        if (teams.Count > 0)
        {
            if (team.Length > 0 && !teams.Contains(team)) teams.Add(team);
            yield return Wide("Team", Menu("Team", [.. teams.Select(t => (t, t))], team, v => Edit(() => PersonPosition.SetTeam(tab, person, v))));
        }
        yield return Wide("Position", Menu("Position", [.. PersonPosition.Choices(tab, person).Select(p => (p, p))], position, v => Edit(() => PersonPosition.SetPosition(person, v))));
        var people = PersonPosition.People(tab, person);
        if (people.Count < 2) yield break;
        // Without a pick the tile goes by the saved name, and then takes the first.
        int slot = person.Int("pcoAssignmentSlot") ?? people.ToList().FindIndex(p => string.Equals(p, person.Str("name")?.Trim(), StringComparison.OrdinalIgnoreCase));
        yield return Wide("Assignment", Menu("Assignment", [.. people.Select((p, i) => (i, p))], slot >= 0 && slot < people.Count ? slot : 0, v => Edit(() => PersonPosition.SetPerson(tab, person, v))));
    }

    private static ComboBox Menu<T>(string name, IReadOnlyList<(T, string)> choices, T selected, Action<T> pick)
    {
        var menu = Ui.Choice(name, choices, selected, pick);
        (menu.HorizontalAlignment, menu.PlaceholderText) = (HorizontalAlignment.Stretch, choices.Count == 0 ? "None found" : "Choose…");
        return menu;
    }

    private IEnumerable<Control> TypedPosition()
    {
        yield return Wide("Team", Ui.Field("Team", person.Str("pcoTeamName") ?? "", v => Edit(() => PersonPosition.SetTeam(tab, person, v), SessionChange.Content, "team"), "Optional"));
        yield return Wide("Position", Ui.Field("Position", person.Str("pcoPositionName") ?? "", v => Edit(() => PersonPosition.SetPosition(person, v), SessionChange.Content, "position")));
        yield return Note("Planning Center isn't set up for this tab yet. You can still set the team and position now; they resolve once it is.");
    }

    // A typed name

    private IEnumerable<Control> Name()
    {
        var (first, last) = PersonCard.Names(person);
        var initials = Ui.Field("Initials", person.Str("initials") ?? "", v => Edit(() => person["initials"] = v, SessionChange.Content, "initials"), Letters(first, last));
        void Rename(string newFirst, string newLast)
        {
            // Initials that were only the old name's letters follow the new name.
            bool automatic = person.Str("initials")?.Trim() is { Length: > 0 } typed && typed.ToUpperInvariant() == Letters(first, last);
            (first, last) = (newFirst, newLast);
            Edit(() =>
            {
                (person["firstName"], person["lastName"], person["name"]) = (first, last, $"{first} {last}".Trim());
                if (automatic) person["initials"] = "";
                if (PersonLink.IsLinked(person) && !PersonLink.StillFits(person.Str("pcoPersonName") ?? "", first, last)) PersonLink.Unlink(person);
            }, SessionChange.Content, "name");
            if (automatic) initials.Text = "";
            initials.PlaceholderText = Letters(first, last);
            _ = Find(TypingPause);
        }
        yield return Wide("First name", Ui.Field("First name", first, v => Rename(v, last)));
        yield return Wide("Last name", Ui.Field("Last name", last, v => Rename(first, v)));
        yield return Wide("Role", Ui.Field("Role", person.Str("role") ?? "", v => Edit(() => person["role"] = v, SessionChange.Content, "role"), "Role or position"));
        yield return Wide("Initials", initials);
    }

    private static string Letters(string first, string last) => $"{first} {last}".Trim() is { Length: > 0 } name ? PcoName.Initials(name) : "From the name";

    // Someone in Planning Center with that name

    private void Show(params Control[] rows)
    {
        link.Children.Clear();
        link.Children.AddRange(rows);
    }

    private void ShowLink()
    {
        var (first, last) = PersonCard.Names(person);
        if (PersonLink.IsLinked(person))
        {
            string name = person.Str("pcoPersonName") ?? "", photos = person.Str("photoSource") ?? "localFolder";
            string? photo = person.Str("pcoPersonPhotoURL");
            Show(Row(name, name, photo, "Unlink", () =>
            {
                Edit(() => PersonLink.Unlink(person), SessionChange.Content);
                _ = Find(TimeSpan.Zero);
            }), Note(photo is null ? "No photo in Planning Center" : photos == "localFolder" ? "Set Photos from to Planning Center to show their photo." : ""));
            link.Children[^1].IsVisible = photo is null || photos == "localFolder";
        }
        else if ($"{first} {last}".Trim().Length < 2) Show(Note("Type a name to look them up."));
        else Show(Left(Ui.Plain("Find in Planning Center", () => _ = Find(TimeSpan.Zero))));
    }

    private static T Left<T>(T control) where T : Control
    {
        control.HorizontalAlignment = HorizontalAlignment.Left;
        return control;
    }

    private Grid Row(string text, string name, string? photo, string button, Action action)
    {
        var circle = new ContentControl { Content = Face(null) };
        Border Face(Avalonia.Media.Imaging.Bitmap? picture) => PeoplePhotos.Circle(name, 24, picture, Ui.White(0.12), ink: Ui.Secondary);
        async void Load()
        {
            if (await planning.Photo(photo) is { } picture) circle.Content = Face(picture);
        }
        if (photo is not null) Load();
        var label = Ui.Text(text);
        (label.TextTrimming, label.MaxWidth) = (TextTrimming.CharacterEllipsis, 200);
        return Ui.Split(Ui.Row(8, circle, label), Ui.Plain(button, action));
    }

    /// <summary>Looks the name up after a pause in typing.</summary>
    private async Task Find(TimeSpan pause)
    {
        search?.Cancel();
        ShowLink();
        var (first, last) = PersonCard.Names(person);
        string name = $"{first} {last}".Trim();
        if (PersonLink.IsLinked(person) || name.Length < 2 || !planning.IsSignedIn || !PlanningCenter.IsConfigured(session.Tab!)) return;
        var stop = (search = new()).Token;
        try
        {
            if (pause > TimeSpan.Zero) await Task.Delay(pause, stop);
            Show(Note("Searching Planning Center…"));
            var (people, suggestion) = PersonLink.Match(first, last, await planning.Client.FindPeople(name, stop));
            if (stop.IsCancellationRequested) return;
            var rows = people.Select(p => (Control)Row(suggestion ? $"Link to {p.Name}?" : p.Name, p.Name, p.Photo, "Link", () =>
            {
                Edit(() => PersonLink.Link(person, p), SessionChange.Content);
                ShowLink();
            }));
            Show(people.Count == 0 ? [Note($"No one named “{name}” in Planning Center.")]
                : suggestion ? [.. rows] : [Note(people.Count == 1 ? "Is this them?" : $"{people.Count} people match. Pick one:"), .. rows]);
        }
        catch (OperationCanceledException) { }
        catch (PcoException) when (stop.IsCancellationRequested) { }
        catch (PcoException)
        {
            Show(Ui.Split(Note("Couldn’t search Planning Center."), Ui.Plain("Try again", () => _ = Find(TimeSpan.Zero))));
        }
    }
}
