using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>Settings for tiles that read rosters, webpages and documents.</summary>
internal sealed partial class ModuleCards
{
    private static Button Link(string text, Action action)
    {
        var button = Ui.Button(Ui.Text(text, 12, 600, Ui.Accent), action);
        (button.Padding, button.HorizontalAlignment) = (new(2), HorizontalAlignment.Left);
        return button;
    }

    private Button OpenRosters() => Link("Open Rosters…", () => context.OpenRosters());

    /// <summary>Where photos from a folder come from, for the tiles that use them.</summary>
    public Control PhotosNote() => Ui.Column(4,
        Note(string.IsNullOrEmpty(context.Settings.PersonImagesFolder) ? "Photo folder matches image files to names. Choose the folder in Settings › General."
            : $"Photo folder matches image files to names in {context.Settings.PersonImagesFolder}."), Link("General settings…", () => context.OpenSettings("General")));

    // Picker

    public Control[] Picker(ModuleModel module)
    {
        var s = module.Settings;
        var edit = Inside(module, "Picker");
        var tab = session.Tab!;
        var file = session.File!;
        var (columns, rows) = PickerValue.Source(file, tab, s);
        string? column = columns.FirstOrDefault(c => Json.SameId(c.Id, s.Str("selectedColumnID")))?.Id, row = rows.FirstOrDefault(r => Json.SameId(r.Id, s.Str("selectedRowID")))?.Id;

        void ChooseRoster(string id) => session.Edit("Change Picker Settings", () =>
        {
            foreach (string key in new[] { "selectedRosterID", "selectedColumnID", "selectedRowID" }) s.Remove(key);
            (s["cachedRosterColumns"], s["cachedRosterRows"]) = (new JsonArray(), new JsonArray());
            if (Rosters.Find(file, id) is not { } roster)
            {
                PickColumn(RosterColumn.From(tab.Json.Arr("rosterColumns")).FirstOrDefault()?.Id, RosterRow.From(tab.Json.Arr("rosterRows")));
                return;
            }
            s["selectedRosterID"] = roster.Id;
            // Kept so the tile still reads on a computer without this roster.
            (s["cachedRosterColumns"], s["cachedRosterRows"]) = (roster.ColumnArray.DeepClone(), roster.RowArray.DeepClone());
            PickColumn(roster.Columns.FirstOrDefault()?.Id, roster.Rows);
        });
        void PickColumn(string? id, IReadOnlyList<RosterRow> from)
        {
            if (id is null) return;
            s["selectedColumnID"] = id;
            var filled = from.Where(r => r.Value(id).Length > 0).ToList();
            if (filled.Any(r => Json.SameId(r.Id, s.Str("selectedRowID")))) return;
            if (filled.FirstOrDefault() is { } first) s["selectedRowID"] = first.Id;
            else s.Remove("selectedRowID");
        }

        var rosters = new List<(string, string)> { ("", "Tab default") };
        rosters.AddRange(Rosters.In(file).Select(r => (r.Id, r.Kind == RosterModel.General ? r.Name : $"{r.Name} ({RosterModel.Kinds.First(k => k.Kind == r.Kind).Title})")));
        string chosen = Rosters.Find(file, s.Str("selectedRosterID"))?.Id ?? s.Str("selectedRosterID") ?? "";
        if (rosters.All(r => r.Item1 != chosen)) rosters.Add((chosen, "Missing roster"));
        var value = new List<Control?>
        {
            Ui.Setting("Roster", Ui.Choice("Roster", rosters, chosen, ChooseRoster)),
            columns.Count == 0 ? Note("No roster columns yet. Add columns and rows in Rosters.")
                : Ui.Setting("Column", Ui.Choice("Column", [.. (column is null ? [("", "Select…")] : Array.Empty<(string, string)>()), .. columns.Select(c => (c.Id, c.Title.Length > 0 ? c.Title : "Untitled"))],
                    column ?? "", id => { if (id.Length > 0) session.Edit("Change Picker Settings", () => PickColumn(id, rows)); })),
        };
        if (column is not null)
        {
            var filled = rows.Where(r => r.Value(column).Length > 0).Select(r => (r.Id, r.Value(column))).ToList();
            bool listed = filled.Any(r => r.Id == row);
            value.Add(filled.Count == 0 ? Note("Nothing is filled in for that column yet.")
                : Ui.Setting("Row", Ui.Choice("Row", [.. (listed ? Array.Empty<(string, string)>() : [("", "Select…")]), .. filled], listed ? row! : "", id => { if (id.Length > 0) edit.Set("selectedRowID", id); })));
        }
        value.Add(OpenRosters());
        return
        [
            Ui.Card("Title", Ui.Field("Title", s.Str("header") ?? "", v => edit.Set("header", v, SessionChange.Content), "Optional title"),
                edit.Toggle("Title background", "showsHeaderBackground", s.Bool("showsHeaderBackground") ?? true)),
            Ui.Card("Value", [.. value]),
            Ui.Card("Display", edit.Toggle("Show column name", "showsColumnName", s.Bool("showsColumnName") ?? true), edit.Toggle("Show row number", "showsRowNumber", s.Bool("showsRowNumber") ?? false)),
        ];
    }

    // Roster Team Assignments

    public Control[] RosterTeam(ModuleModel module)
    {
        const string key = "rosterTeamAssignmentsConfig";
        var settings = new RosterTeam(module.Json.Obj(key));
        var edit = Beside(module, "Roster Team Assignments", key);
        var file = session.File!;
        var people = Rosters.In(file).Where(r => r.Kind == RosterModel.People).ToList();
        var roster = settings.Roster(file, session.Tab!);
        var cards = new List<Control>();
        if (people.Count == 0 && settings.RosterId is null) cards.Add(Ui.Card("People roster", Note("No People rosters yet. Create one in Rosters."), OpenRosters()));
        else
        {
            var choices = new List<(string, string)> { ("", "Default People roster") };
            choices.AddRange(people.Select(r => (r.Id, r.Name)));
            string chosen = people.FirstOrDefault(r => Json.SameId(r.Id, settings.RosterId))?.Id ?? settings.RosterId ?? "";
            if (choices.All(c => c.Item1 != chosen)) choices.Add((chosen, roster?.Name ?? "Missing roster"));
            cards.Add(Ui.Card("People roster", Ui.Setting("Roster", Ui.Choice("Roster", choices, chosen, id => session.Edit("Change Roster Team Assignments Settings", () =>
            {
                var config = module.Config(key);
                // Columns belong to a roster, so they're found by name again in the new one.
                foreach (var (column, _, _) in Relay.Core.RosterTeam.Columns) config.Remove(column);
                if (id.Length > 0) config["selectedRosterID"] = id;
                else config.Remove("selectedRosterID");
            }))), OpenRosters()));
        }
        if (roster is not null)
            cards.Add(Ui.Card("Column mapping", [.. Relay.Core.RosterTeam.Columns.Select(c =>
            {
                string now = settings.ColumnId(c.Key, c.Title, roster) ?? "";
                var choices = roster.Columns.Select(x => (x.Id, x.Title)).ToList();
                if (c.Optional || now.Length == 0) choices.Insert(0, ("", "None"));
                return Ui.Setting(c.Title, Ui.Choice(c.Title, choices, now, id => edit.Set(c.Key, id.Length > 0 ? id : null)));
            })]));
        cards.Add(Ui.Card("Display", edit.Choice("Sort by", "sortMode", Relay.Core.RosterTeam.Sorts, settings.Sort), edit.Toggle("Group by team", "groupByTeam", settings.Groups),
            Ui.Setting("Show person avatars", Ui.Switch("Show person avatars", settings.ShowsAvatars, on => session.Edit("Change Roster Team Assignments Settings", () =>
            {
                var config = module.Config(key);
                if (config.Obj("extras") is not { } extras) config["extras"] = extras = new JsonObject { ["byRowID"] = new JsonObject() };
                extras["showPersonAvatars"] = on;
            }))), settings.ShowsAvatars ? PhotosNote() : null));
        return [.. cards];
    }

    // Webpage

    public Control[] Webpage(ModuleModel module)
    {
        var s = module.Settings;
        var edit = Inside(module, "Webpage");
        string saved = s.Str("urlString") ?? "";
        var url = WebPages.Address(saved);
        var favorites = context.Settings.FavoritePages;
        // Each change loads the page, so it waits for Enter or for leaving the field.
        var field = Ui.Field("Web address", saved, _ => { }, "https://example.com");
        void Commit() { if ((field.Text ?? "") != saved) edit.Set("urlString", saved = field.Text ?? ""); }
        field.LostFocus += (_, _) => Commit();
        field.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; Commit(); } };
        bool favorite = url is not null && favorites.Contains(url.AbsoluteUri);
        var star = Ui.Button(Ui.Icon(Icons.Star, 14, favorite ? Ui.Gold : Ui.Secondary, favorite), () =>
        {
            if (!favorites.Remove(url!.AbsoluteUri)) favorites.Add(url.AbsoluteUri);
            context.Settings.Save();
            refresh();
        }, favorite ? "Remove URL from favorites" : "Save URL as favorite", 6);
        (star.Padding, star.IsEnabled) = (new(6), url is not null);

        var list = Ui.Column(4);
        foreach (string page in favorites)
        {
            string at = page;
            var words = Ui.Column(2, Ui.Text(WebPages.Address(page)?.Host ?? page), Ui.Text(page, 11, 400, Ui.Secondary));
            foreach (var line in words.Children.OfType<TextBlock>()) line.TextTrimming = TextTrimming.CharacterEllipsis;
            var open = Ui.Button(words, () => edit.Set("urlString", at), null, 6);
            (open.HorizontalAlignment, open.HorizontalContentAlignment, open.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(6, 4));
            Avalonia.Automation.AutomationProperties.SetName(open, page);
            list.Children.Add(Ui.Split(open, Ui.Glyph(Icons.Trash, "Remove favorite", () => { favorites.Remove(at); context.Settings.Save(); refresh(); })));
        }

        double every = s.Num("refreshIntervalSeconds") ?? 0;
        bool remembers = s.Str("sessionMode") != "privateSession";
        var cleared = Ui.Wrapped("", 11);
        cleared.IsVisible = false;
        async void ClearSession()
        {
            bool gone = await context.Web.ClearSession(module.Id);
            (cleared.Text, cleared.IsVisible) = (gone ? "Signed out of the page's websites." : "The saved session is still in use. Restart Relay, then try again.", true);
            context.Redraw();
        }
        return
        [
            Ui.Card("Page", Ui.Split(field, star), saved.Trim().Length > 0 && url is null ? Ui.Wrapped("Enter a valid http or https URL.", 11, Ui.Orange) : null,
                Ui.Text("Favorites", 12, 600, Ui.Secondary), favorites.Count == 0 ? Note("No saved favorites") : list),
            Ui.Card("Refresh", Ui.Setting("Auto-refresh", Ui.Switch("Auto-refresh", every > 0, on => edit.Set("refreshIntervalSeconds", on ? 60.0 : 0.0))),
                every > 0 ? Ui.Setting("Refresh every", Ui.Row(6, Ui.Number("Refresh every", Math.Clamp(every, 15, 3600), 15, 3600, v => edit.Set("refreshIntervalSeconds", Math.Round(v / 15) * 15)),
                    Ui.Text("seconds", 11, 400, Ui.Secondary))) : null),
            Ui.Card("Behavior", edit.Choice("Session", "sessionMode", [("rememberLogin", "Remember login"), ("privateSession", "Private session")], remembers ? "rememberLogin" : "privateSession"),
                edit.Choice("Render mode", "renderMode", [("automatic", "Automatic"), ("desktop", "Desktop"), ("mobile", "Mobile")], s.Str("renderMode") ?? "automatic"),
                edit.Toggle("Allow interaction in Live Mode", "allowInteractionInLiveMode", s.Bool("allowInteractionInLiveMode") ?? false),
                remembers ? Link("Clear saved website session", ClearSession) : null, cleared,
                Note("Back, forward, reload, and open externally are available only while editing the module.")),
        ];
    }

    // Document

    public Control[] Document(ModuleModel module)
    {
        var s = module.Settings;
        string? name = s.Str("displayName") ?? Path.GetFileName(s.Str("cachedFilePath"));
        var label = Ui.Text(string.IsNullOrEmpty(name) ? "No document selected" : name, 13, 400, string.IsNullOrEmpty(name) ? Ui.Secondary : Ui.Primary);
        label.TextTrimming = TextTrimming.CharacterEllipsis;
        void SavePicture(byte[]? picture)
        {
            foreach (string key in new[] { "snapshotImageData", "snapshotPixelSize", "snapshotUpdatedAt" }) s.Remove(key);
            if (picture is not null) (s["snapshotImageData"], s["snapshotPixelSize"]) = (Convert.ToBase64String(picture), 1000);
        }
        async void Choose()
        {
            if (await context.ChooseFile("Choose Document", "Documents", ["*.pdf", "*.docx", "*.docm", "*.doc"]) is not { } source) return;
            Documents.Imported got;
            try { got = await Task.Run(() => Documents.Import(source)); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                (label.Text, label.Foreground, label.TextWrapping) = (e.Message, Ui.Red, TextWrapping.Wrap);
                return;
            }
            session.Edit("Choose Document", () =>
            {
                foreach (string key in new[] { "fileBookmarkData", "filePath", "relayFileHash" }) s.Remove(key);
                (s["cachedFilePath"], s["displayName"], s["selectedPageIndex"], s["pdfPageCount"]) = (got.Path, got.Name, 0, got.Pages);
                SavePicture(got.Picture);
            });
        }
        async void ShowPage(int page)
        {
            string? path = Documents.Find(s);
            var picture = path is null ? null : await Task.Run(() => Documents.Snapshot(path, page));
            session.Edit("Change Page", () =>
            {
                s["selectedPageIndex"] = page;
                if (picture is not null) SavePicture(picture);
            });
        }
        var buttons = Ui.Row(8, Ui.Plain("Choose document…", Choose));
        if (!string.IsNullOrEmpty(name))
            buttons.Children.Add(Ui.Plain("Clear", () => session.Edit("Clear Document", () =>
            {
                foreach (string key in new[] { "displayName", "fileBookmarkData", "cachedFilePath", "filePath", "pdfPageCount", "relayFileHash" }) s.Remove(key);
                s["selectedPageIndex"] = 0;
                SavePicture(null);
            })));
        int count = s.Int("pdfPageCount") ?? 0;
        return
        [
            Ui.Card("Document", Ui.Row(8, Ui.Icon(Icons.Document, 14, Ui.Secondary), label), buttons,
                count > 1 && Documents.Find(s) is not null ? Ui.Setting("Page", Ui.Choice("Page", [.. Enumerable.Range(0, count).Select(i => (i, $"Page {i + 1}"))],
                    Math.Clamp(s.Int("selectedPageIndex") ?? 0, 0, count - 1), ShowPage)) : null,
                Note("Shows one page of a PDF or Word document. A Word document’s lines and pages can end in other places than in Word; save it as a PDF to keep them exact.")),
        ];
    }
}
