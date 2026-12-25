using System.IO.Compression;
using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

/// <summary>Rosters, team gear, imports and documents, without a window.</summary>
public class PeopleTests
{
    public const string NameId = "AAAAAAAA-0000-0000-0000-000000000001", PositionId = "AAAAAAAA-0000-0000-0000-000000000002", TeamId = "AAAAAAAA-0000-0000-0000-000000000003",
        NotesId = "AAAAAAAA-0000-0000-0000-000000000004", PeopleId = "BBBBBBBB-0000-0000-0000-000000000001";

    /// <summary>A People roster with ids that never change.</summary>
    public static JsonObject People() => new()
    {
        ["id"] = PeopleId, ["name"] = "Sunday Team", ["kind"] = "people",
        ["columns"] = new JsonArray(Column(NameId, "Name"), Column(PositionId, "Position"), Column(TeamId, "Team"), Column(NotesId, "Notes")),
        ["rows"] = new JsonArray(Row(1, "Sam Lee", "Worship Leader", "Band", "Capo 2"), Row(2, "Jo Park", "Drums", "Band", ""), Row(3, "Alex Kim", "Audio", "Production", "Doors at 7:30")),
    };

    private static JsonObject Column(string id, string title) => new() { ["id"] = id, ["title"] = title };
    private static JsonObject Row(int n, params string[] v) => new()
    {
        ["id"] = $"CCCCCCCC-0000-0000-0000-00000000000{n}",
        ["values"] = new JsonObject { [NameId] = v[0], [PositionId] = v[1], [TeamId] = v[2], [NotesId] = v[3] },
    };

    public static JsonObject Member(string position, string person, string team, string status, string? id = null, params string[] times) => new()
    {
        ["id"] = Json.NewId(), ["positionName"] = position, ["personName"] = person, ["teamName"] = team, ["status"] = status,
        ["serviceTimeLabels"] = new JsonArray([.. times.Select(t => (JsonNode)t!)]), ["personID"] = id,
    };

    internal static void Schedule(TabModel tab, params JsonObject[] members)
    {
        tab.Json["pcoSnapshotKey"] = PcoSnapshot.Key(tab.Json);
        tab.Json["pcoCachedTeamAssignments"] = new JsonArray([.. members]);
    }

    private static DashboardFile WithPeople()
    {
        var file = DashboardFile.CreateNew();
        file.Root.Arr("rosters")!.Add(People());
        Rosters.Attach(file.Tabs[0], PeopleId, true);
        return file;
    }

    [Fact]
    public void A_new_roster_gets_its_own_name_and_every_tab()
    {
        var session = new DashboardSession();
        session.New();
        session.AddTab();
        var draft = session.File!.Copy();
        Assert.Equal("People Roster", Rosters.Add(draft, "people").Name);
        var second = Rosters.Add(draft, "people");
        Assert.Equal("People Roster 2", second.Name);
        Assert.Equal(["Name", "Position", "Team", "Notes"], second.Columns.Select(c => c.Title));
        Assert.All(draft.Tabs, t => Assert.True(Rosters.IsAttached(t, second.Id)));
        Assert.Empty(Rosters.In(session.File));

        session.EditRosters(draft);
        Assert.Equal(2, Rosters.In(session.File).Count);
        session.AddTab();
        Assert.True(Rosters.IsAttached(session.Tab!, second.Id));
        session.Undo();
        session.Undo();
        Assert.Empty(Rosters.In(session.File));
        Assert.Equal("New Tab", session.UndoName);
        session.EditRosters(session.File.Copy());
        Assert.Equal("New Tab", session.UndoName);
    }

    [Fact]
    public void Tabs_choose_a_default_and_lose_it_with_the_roster()
    {
        var file = WithPeople();
        var tab = file.Tabs[0];
        var other = Rosters.Add(file, "people");
        Assert.Equal(PeopleId, Rosters.For(file, tab, "people")!.Id);
        Rosters.SetDefault(tab, other, true);
        Assert.Equal(other.Id, Rosters.For(file, tab, "people")!.Id);
        Rosters.Delete(file, other);
        Assert.Null(tab.Json["defaultPeopleRosterID"]);
        Assert.Equal(PeopleId, Rosters.For(file, tab, "people")!.Id);

        var general = Rosters.Add(file, "general");
        Rosters.SetDefault(tab, general, true);
        var target = file.Copy();
        Rosters.Take(target, file);
        // Picker tiles without a roster read the tab's own copy.
        Assert.Equal("Column 1", target.Tabs[0].Json.Arr("rosterColumns")![0]!["title"]!.GetValue<string>());
        Rosters.SetKind(file, general, "equipment");
        Assert.Null(tab.Json["defaultGeneralRosterID"]);
    }

    [Fact]
    public void Rosters_stop_at_the_limits()
    {
        var roster = new RosterModel(RosterModel.Create("general", "Big"));
        for (int i = 0; i < 20; i++) roster.AddColumn();
        for (int i = 0; i < 300; i++) roster.AddRow();
        Assert.Equal((12, 250), (roster.Columns.Count, roster.Rows.Count));
        var people = new RosterModel(People());
        Assert.Equal([true, true, true, false], people.Columns.Select(people.Keeps));
        people.DeleteColumn(NotesId);
        Assert.DoesNotContain(NotesId, people.RowArray.ToJsonString());

        people.Import(["Name", "Pack"], [["Kim", "4"], ["Lou", "5"]], replace: false);
        Assert.Equal(5, people.Columns.Count);
        Assert.Equal(5, people.Rows.Count);
        Assert.Equal(("", "4"), (people.Rows[3].Value(NameId), people.Rows[3].Value(people.Columns[4].Id)));
        people.Import(["Only"], [["x"]], replace: true);
        Assert.Equal((1, 1), (people.Columns.Count, people.Rows.Count));
    }

    [Fact]
    public void Pickers_say_what_is_missing()
    {
        var file = WithPeople();
        var tab = file.Tabs[0];
        var s = new ModuleModel(ModelJson("rosterPicker", ModuleModel.CreatePicker())).Settings;
        Assert.Equal("No roster columns", PickerValue.From(file, tab, s).Text);
        s["selectedRosterID"] = PeopleId.ToLowerInvariant();
        Assert.Equal("Choose a column", PickerValue.From(file, tab, s).Text);
        s["selectedColumnID"] = NotesId;
        Assert.Equal("Choose a row", PickerValue.From(file, tab, s).Text);
        s["selectedRowID"] = "CCCCCCCC-0000-0000-0000-000000000002";
        Assert.Equal("No value", PickerValue.From(file, tab, s).Text);
        s["selectedColumnID"] = PositionId;
        Assert.Equal(new PickerValue("Drums", "Position", 2, null), PickerValue.From(file, tab, s));

        // Without the roster, the copy the tile keeps still reads.
        var roster = Rosters.Find(file, PeopleId)!;
        (s["cachedRosterColumns"], s["cachedRosterRows"]) = (roster.ColumnArray.DeepClone(), roster.RowArray.DeepClone());
        Rosters.Delete(file, roster);
        Assert.Equal("Drums", PickerValue.From(file, tab, s).Text);
    }

    private static JsonObject ModelJson(string type, JsonObject module)
    {
        Assert.Equal(type, module.Obj("kind")!.Str("type"));
        return module;
    }

    [Fact]
    public void Roster_teams_sort_and_never_swap_rosters()
    {
        var file = WithPeople();
        var tab = file.Tabs[0];
        var roster = new RosterTeam(null).Roster(file, tab)!;
        Assert.Equal(["Sam Lee", "Jo Park", "Alex Kim"], new RosterTeam(null).People(roster).Select(p => p.Name));
        Assert.Equal(["Alex Kim", "Jo Park", "Sam Lee"], new RosterTeam(new() { ["sortMode"] = "personName" }).People(roster).Select(p => p.Name));
        Assert.Null(new RosterTeam(new() { ["selectedRosterID"] = Json.NewId() }).Roster(file, tab));

        // A tab another computer shares shows the copy that came with it.
        var copy = new JsonObject { ["roster"] = People(), ["madeBy"] = "Mac" };
        copy.Obj("roster")!["name"] = "Theirs";
        tab.Json["syncGroupID"] = "G";
        Assert.Null(new RosterTeam(null).Roster(file, tab));
        Assert.Equal("Theirs", new RosterTeam(new() { ["rosterCopy"] = copy }).Roster(file, tab)!.Name);
    }

    private static JsonObject Mic(int channel, string type = "mic") => new()
    {
        ["id"] = Json.NewId(), ["assignmentTypeID"] = type,
        ["itemRef"] = new JsonObject { ["kind"] = "wireless", ["wireless"] = new JsonObject { ["vendor"] = "shure", ["deviceID"] = "D1", ["channelIndex"] = channel, ["channelName"] = $"Vox {channel}" } },
    };

    private static JsonObject Entry(params JsonObject[] items) => new() { ["assignments"] = new JsonArray([.. items]) };

    [Fact]
    public void Own_gear_wins_over_the_position_and_doubles_are_found()
    {
        var tab = new TabModel(TabModel.Create("x"));
        Schedule(tab, Member("Vocals", "Sam Lee", "Band", "confirmed", "7", "9:00 AM"), Member("Vocals", "Jo Park", "Band", "pending", null, "10:30 AM"),
            Member("Vocals", "Kit Ray", "Band", "declined", null, "9:00 AM"));
        var members = new TeamAssignmentSettings(null).Members(tab);
        Assert.Equal(["Sam Lee", "Kit Ray", "Jo Park"], new TeamAssignmentSettings(new() { ["teamAssignmentSortMode"] = "scheduleTime" }).Members(tab).Select(m => m.Person).OrderBy(n => n == "Jo Park" ? 2 : n == "Kit Ray" ? 1 : 0));
        Assert.Equal(2, new TeamAssignmentSettings(new() { ["hideDeclinedAssignments"] = true }).Members(tab).Count);
        Assert.Empty(new TeamAssignmentSettings(new() { ["teamName"] = "Tech" }).Members(tab));
        var sam = members.First(m => m.Person == "Sam Lee");
        var kit = members.First(m => m.Person == "Kit Ray");
        Assert.Equal(("pid:7", "name:kit ray"), (sam.Key, kit.Key));

        var extras = new JsonObject
        {
            ["roleRulesByPosition"] = new JsonObject { ["vocals"] = Entry(Mic(1), Mic(9, "iem")) },
            ["byKey"] = new JsonObject { ["pid:7"] = Entry(Mic(2)), ["name:jo park"] = new JsonObject { ["assignments"] = new JsonArray(), ["suppressedTypeIDs"] = new JsonArray("mic") } },
        };
        Assert.Equal(["Vox 2 (offline)", "Vox 9 (offline)"], TeamGear.For(extras, sam).Select(g => g.Shown(_ => null).Text));
        Assert.Equal("Vocals", TeamGear.For(extras, kit)[0].FromPosition);
        Assert.Equal(["iem"], TeamGear.For(extras, members.First(m => m.Person == "Jo Park")).Select(g => g.Type));
        // Everyone shares an in-ear mix, which isn't a clash.
        Assert.Empty(TeamGear.Clashes(members, extras));
        extras.Obj("byKey")!["pid:7"] = Entry(Mic(1));
        Assert.Equal(["name:kit ray", "pid:7"], TeamGear.Clashes(members, extras).Single().Value.Keys.Order());
        Assert.Equal((3, 3, 1), TeamGear.Coverage(members, extras));

        tab.Json["planID"] = "another";
        Assert.Empty(TeamMember.From(tab));
    }

    [Fact]
    public void Gear_is_edited_by_position_and_person()
    {
        var tab = new TabModel(TabModel.Create("x"));
        Schedule(tab, Member("Vocals", "Sam Lee", "Band", "confirmed", "7", "9:00 AM"), Member("Vocals", "Kit Ray", "Band", "confirmed", null, "9:00 AM"));
        var sam = TeamMember.From(tab)[0];
        var saved = new JsonObject { ["showPersonAvatars"] = false, ["byKey"] = new JsonObject
        {
            ["pid:7"] = new JsonObject { ["mic"] = new JsonObject { ["vendor"] = "shure", ["deviceID"] = "D1", ["channelIndex"] = 3 }, ["imagePlacement"] = new JsonObject { ["scale"] = 1.5, ["offsetX"] = 0, ["offsetY"] = 0 } },
        } };
        string before = saved.ToJsonString();
        var draft = new GearDraft(saved);
        var channel = new GearChannel("shure", "D1", "Rack", 1, "Vox 1", false);
        var types = GearType.All(new RosterModel(new JsonObject
        {
            ["columns"] = new JsonArray(Column(NameId, "Pack")), ["rows"] = new JsonArray(Row(1, "A1", "", "", ""), Row(2, "a1", "", "", ""), Row(3, "B2", "", "", "")),
        }));
        Assert.Equal(["Microphone", "IEM", "Pack", "Notes"], types.Select(t => t.Title));
        Assert.Equal(["A1", "B2"], types[2].Choices.Select(c => c.Name));

        string Boxes() => string.Join(" ", draft.For(sam, types, ["mic", "iem"]).Select(b => $"{b.Type.Short}:{b.Kind}{(b.Own ? "*" : "")}"));
        Assert.Equal("Mic:Gear* IEM:Empty", Boxes());
        draft.SetPosition("Vocals", "mic", null, channel.Item());
        draft.UsePosition(sam, "mic");
        Assert.Equal("Mic:Gear IEM:Empty", Boxes());
        draft.TurnOff(sam, "mic");
        Assert.Equal("Mic:TurnedOff IEM:Empty", Boxes());
        draft.SetPerson(sam, "notes", null, null);
        draft.SetPerson(sam, types[2].Id, null, types[2].Choices[1].Item);
        Assert.Equal("Mic:TurnedOff IEM:Empty Pack:Gear* Notes:Text*", Boxes());
        draft.SetPersonText(sam, "notes", "Capo 2");
        draft.SetPersonText(sam, "notes", "");
        var done = draft.Finished();
        Assert.Equal(before, saved.ToJsonString());
        Assert.Equal((false, "localFolder"), (done.Bool("showPersonAvatars"), done.Str("personPhotoSource")));
        Assert.Single(done.Obj("byKey")!.Obj("pid:7")!.Arr("assignments")!);
        Assert.Equal("mic", done.Obj("byKey")!.Obj("pid:7")!.Arr("suppressedTypeIDs")![0]!.GetValue<string>());
        Assert.Equal(["Kit Ray"], TeamGear.Holders(TeamMember.From(tab), done)["w|shure|D1|1"].Select(h => h.Name));

        draft.Clear();
        Assert.False(draft.HasGear);
        Assert.Equal(1.5, draft.Extras.Obj("byKey")!.Obj("pid:7")!.Obj("imagePlacement")!.Num("scale"));
        Assert.Empty(draft.Extras.Obj("roleRulesByPosition")!);
    }

    [Fact]
    public void Old_gear_choices_still_count()
    {
        var old = new JsonObject { ["mic"] = new JsonObject { ["vendor"] = "shure", ["deviceID"] = "D1", ["channelIndex"] = 3, ["deviceName"] = "Rack" } };
        var item = Assert.Single(TeamGear.Saved(old));
        Assert.Equal(("mic", "Rack CH 3 (offline)", "Lead"), (item.Type, item.Shown(_ => null).Text, item.Shown(_ => "Lead").Text));
    }

    [Fact]
    public void Reads_text_with_quotes_and_any_separator()
    {
        Assert.Equal(["Name", "Role, etc", "say \"hi\""], RosterImport.Text("Name,\"Role, etc\",\"say \"\"hi\"\"\"\r\n")[0]);
        Assert.Equal([["a", "b"], ["1", "2\n3"]], RosterImport.Text("a;b\n1;\"2\n3\""));
        Assert.Equal(["a", "b,c"], RosterImport.Text("a\tb,c\t")[0].Take(2));
    }

    [Fact]
    public void Reads_an_Excel_file()
    {
        string folder = Directory.CreateTempSubdirectory("relay-import").FullName;
        try
        {
            string path = Path.Combine(folder, "team.xlsx");
            using (var zip = ZipFile.Open(path, ZipArchiveMode.Create))
            {
                void Add(string name, string text)
                {
                    using var writer = new StreamWriter(zip.CreateEntry(name).Open());
                    writer.Write(text);
                }
                const string main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main";
                Add("xl/workbook.xml", $"""<workbook xmlns="{main}" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Team" sheetId="1" r:id="rId3"/></sheets></workbook>""");
                Add("xl/_rels/workbook.xml.rels", """<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId3" Target="worksheets/sheet1.xml"/></Relationships>""");
                Add("xl/sharedStrings.xml", $"""<sst xmlns="{main}"><si><t>Name</t></si><si><r><t>Sam </t></r><r><t>Lee</t></r></si></sst>""");
                Add("xl/worksheets/sheet1.xml", $"""<worksheet xmlns="{main}"><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="inlineStr"><is><t>Pack</t></is></c></row><row r="2"><c r="A2" t="s"><v>1</v></c><c r="C2"><v>4</v></c></row></sheetData></worksheet>""");
            }
            var sheet = Assert.Single(RosterImport.Read(path));
            Assert.Equal("Team", sheet.Name);
            Assert.Equal([["Name", "", "Pack"], ["Sam Lee", "", "4"]], sheet.Rows);
            File.WriteAllText(path, "not a zip");
            Assert.Throws<DashboardFileException>(() => RosterImport.Read(path));
        }
        finally { Directory.Delete(folder, true); }
    }

    /// <summary>Two pages: a wide one and a tall one, each with a black square.</summary>
    public static byte[] TwoPages()
    {
        var text = new System.Text.StringBuilder("%PDF-1.4\n");
        var offsets = new List<int>();
        const string square = "0 0 0 rg 50 50 100 100 re f";
        foreach (string body in new[]
        {
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2>>",
            "<</Type/Page/Parent 2 0 R/MediaBox[0 0 400 200]/Contents 5 0 R>>", "<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 400]/Contents 5 0 R>>",
            $"<</Length {square.Length}>>stream\n{square}\nendstream",
        })
        {
            offsets.Add(text.Length);
            text.Append($"{offsets.Count} 0 obj{body}endobj\n");
        }
        int table = text.Length;
        text.Append($"xref\n0 {offsets.Count + 1}\n0000000000 65535 f \n");
        foreach (int at in offsets) text.Append($"{at:0000000000} 00000 n \n");
        text.Append($"trailer<</Size {offsets.Count + 1}/Root 1 0 R>>\nstartxref\n{table}\n%%EOF");
        return System.Text.Encoding.ASCII.GetBytes(text.ToString());
    }

    [Theory]
    [InlineData("example.com", "https://example.com/")]
    [InlineData(" http://10.0.0.4:8000/view ", "http://10.0.0.4:8000/view")]
    [InlineData("file:///C:/secret.txt", null)]
    [InlineData("javascript://x", null)]
    [InlineData("", null)]
    public void Only_web_addresses_open(string typed, string? url) => Assert.Equal(url, WebPages.Address(typed)?.AbsoluteUri);
}
