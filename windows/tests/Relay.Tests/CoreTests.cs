using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Core.Speech;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

public class DashboardFileTests
{
    private static DashboardFile Parse(string json) => DashboardFile.Parse(Encoding.UTF8.GetBytes(json));

    private const string FromAMac = """
    {
      "version": 5, "selectedTabIndex": 1, "fromTheFuture": { "a": [1, 2.50, null] },
      "graph": { "nodes": [{ "id": "6E1F0B1C-0000-4000-8000-000000000001", "x": 0.1 }] },
      "tabs": [
        { "id": "A", "name": "Café", "tiles": [] },
        { "id": "B", "name": "Main", "canvasSize": [1728, 1117], "unknownTabField": true, "tiles": [
          { "id": "T1", "name": "", "kind": { "type": "empty" }, "offset": [80, 120], "size": [420, 300], "backgroundStyle": "system",
            "newTileField": "keep me",
            "modules": [
              { "id": "M1", "order": 1, "kind": { "type": "rta", "rta": { "bands": 31, "secret": 9007199254740993 } } },
              { "id": "M2", "order": 0, "kind": { "type": "text", "text": { "id": "X", "content": ["Hi ", { "SwiftUI.Font": "abc" }, "there", {}] } } }
            ] }
        ] }
      ]
    }
    """;

    [Fact]
    public void Saving_without_changes_keeps_everything_this_app_does_not_know()
    {
        var before = JsonNode.Parse(FromAMac);
        var after = JsonNode.Parse(Parse(FromAMac).ToBytes());
        Assert.True(JsonNode.DeepEquals(before, after));
        Assert.Contains("9007199254740993", Encoding.UTF8.GetString(Parse(FromAMac).ToBytes()));
        Assert.Contains("Café", Encoding.UTF8.GetString(Parse(FromAMac).ToBytes()));
    }

    [Fact]
    public void Editing_a_tile_changes_only_that_value()
    {
        var session = new DashboardSession();
        session.Open(Parse(FromAMac), null);
        session.SelectTile("T1");
        session.EditTile("Rename", t => t.Name = "New");
        var expected = JsonNode.Parse(FromAMac)!;
        expected["tabs"]![1]!["tiles"]![0]!["name"] = "New";
        Assert.True(JsonNode.DeepEquals(expected, JsonNode.Parse(session.File!.ToBytes())));
    }

    [Fact]
    public void Reads_what_the_mac_wrote()
    {
        var file = Parse(FromAMac);
        var tab = file.Tabs[file.SelectedTabIndex];
        var tile = tab.Tiles.Single();
        Assert.Equal((1728, 1117), file.CanvasSize(tab));
        Assert.Equal((80, 120, 420, 300), (tile.X, tile.Y, tile.Width, tile.Height));
        Assert.Equal(["text", "rta"], tile.Modules.Select(m => m.Type));
        Assert.Equal("Hi there", RichText.Read(tile.Modules[0].Settings["content"]).Text);
        Assert.Equal(12, tile.ContentPadding);
    }

    [Theory]
    [InlineData("")]
    [InlineData("not json")]
    [InlineData("[]")]
    [InlineData("{}")]
    [InlineData("""{"tabs": []}""")]
    [InlineData("""{"tabs": [{"id":"A","id":"B"}]}""")]
    public void A_file_that_is_not_a_dashboard_is_refused(string text) =>
        Assert.Throws<DashboardFileException>(() => Parse(text));

    [Fact]
    public void Values_of_the_wrong_type_count_as_missing()
    {
        var file = Parse("""{"tabs":[{"id":"A","name":7,"tiles":[{"id":"T","size":"big","offset":[1],"modules":[{"order":"x","kind":{"type":"time"},"timeConfig":[]}]}, 5]}]}""");
        var tile = file.Tabs[0].Tiles.Single();
        Assert.Equal((0, TileModel.DefaultWidth), (tile.X, tile.Width));
        Assert.Equal("clock", TimeSettings.From(tile.Modules[0]).Mode);
    }

    [Fact]
    public void Old_tiles_gain_the_module_they_showed()
    {
        var file = Parse("""{"tabs":[{"id":"A","name":"","tiles":[{"id":"T","kind":"time","offset":[0,0]},{"id":"P","kind":{"type":"person","person":{"name":"Sam Lee"}},"offset":[0,0]}]}]}""");
        Assert.Equal(["time", "person"], file.Tabs[0].Tiles.Select(t => t.Modules.Single().Type));
    }

    [Fact]
    public void Saving_replaces_the_file_and_a_failed_save_leaves_it_alone()
    {
        string folder = Directory.CreateTempSubdirectory("relay-tests").FullName;
        try
        {
            string path = Path.Combine(folder, "a.relay");
            File.WriteAllText(path, "old");
            DashboardFile.CreateNew().Save(path);
            Assert.Single(DashboardFile.Load(path).Tabs);
            Assert.Equal([path], Directory.GetFiles(folder));
            Assert.Throws<DashboardFileException>(() => DashboardFile.CreateNew().Save(Path.Combine(folder, "missing", "b.relay")));
        }
        finally { Directory.Delete(folder, true); }
    }

    /// <summary>
    /// The same file is opened by WindowsDashboardContractTests in the Mac's test suite. To change it on
    /// purpose, run the tests with RELAY_UPDATE_FIXTURES=1.
    /// </summary>
    [Fact]
    public void The_file_the_mac_tests_open_is_what_this_app_writes()
    {
        var written = MadeOnWindows.Create();
        if (Environment.GetEnvironmentVariable("RELAY_UPDATE_FIXTURES") == "1")
        {
            string target = Path.Combine(MadeOnWindows.RepositoryRoot(), "RelayTests", "Fixtures", "made-on-windows.relay");
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            File.WriteAllBytes(target, written.ToBytes());
        }
        var saved = JsonNode.Parse(File.ReadAllBytes(Path.Combine(MadeOnWindows.RepositoryRoot(), "RelayTests", "Fixtures", "made-on-windows.relay")));
        Assert.True(JsonNode.DeepEquals(MadeOnWindows.WithoutIds(saved!), MadeOnWindows.WithoutIds(written.Root)));
    }
}

/// <summary>A dashboard made only with what this app can do, touching every setting it writes.</summary>
public static class MadeOnWindows
{
    public static DashboardFile Create()
    {
        var session = new DashboardSession();
        session.New();
        void Module(JsonObject module, Action<ModuleModel>? change = null)
        {
            session.AddModule(module);
            if (change is not null) session.Edit("x", () => change(session.SelectedTile!.Modules[^1]));
        }

        session.RenameTab("Service");
        session.AddTile();
        session.EditTile("x", t => t.Name = "Clock");
        Module(ModuleModel.CreateTime());
        session.EditTile("x", t =>
        {
            t.ShowsTitle = true;
            t.SetTitleStyle("style", "bar");
            t.Json["backgroundGradient"] = new JsonObject
            {
                ["startColor"] = RelayColor.Black.ToJson(), ["endColor"] = new RelayColor(0.04, 0.52, 1, 0.28).ToJson(), ["direction"] = "downRight",
            };
            t.Json["border"] = new JsonObject { ["color"] = RelayColor.White.Faded(0.35).ToJson(), ["width"] = 2.0 };
            t.Json["glow"] = new JsonObject { ["color"] = new RelayColor(0.04, 0.52, 1).ToJson(), ["strength"] = "medium" };
            t.Json["collapse"] = "down";
        });
        session.SetDefaultStyle();

        session.AddTile();
        session.EditTile("x", t => t.Name = "Notes");
        Module(ModuleModel.CreateText("Doors at 9:00"), m =>
        {
            m.Settings["header"] = "Notes";
            (m.Settings["alignment"], m.Settings["lineSpacing"]) = ("center", 6.5);
            var words = RichText.Read(m.Settings["content"]);
            words.Restyle(0, 5, format =>
            {
                MacFont.System(28, 700, true).Save(format);
                MacFormat.SetColor(format, new(1, 0.5, 0.25));
                MacFormat.SetParagraph(format, Justify.Center, 6.5);
                (format["NSKern"], format["NSUnderline"]) = (2.0, 1);
            });
            words.Restyle(9, 4, format => new MacFont("Arial-BoldMT", 20).Save(format));
            m.Settings["content"] = words.ToJson();
        });
        Module(ModuleModel.CreateSeparator(), m => m.Settings["color"] = RelayColor.White.ToJson());
        Module(ModuleModel.CreateImage(), m => m.Settings["backgroundColor"] = RelayColor.Black.ToJson());
        session.EditTile("x", t =>
        {
            foreach (var (key, value) in new (string, JsonNode)[]
            {
                ("textFontSize", 30.0), ("textFontWeight", "bold"), ("textColor", RelayColor.White.ToJson()), ("textCapitalization", "uppercase"),
                ("textJustification", "center"), ("textVerticalAlignment", "bottom"), ("contentPadding", 12.0), ("moduleSpacing", 8.0), ("moduleLayout", "horizontal"),
            }) t.Json[key] = value;
            t.SetBackground(new(0.1, 0.2, 0.3));
        });

        session.AddTile();
        session.EditTile("x", t => t.Name = "Host");
        Module(ModuleModel.CreatePerson("Sam", "Lee", "Host"), m =>
        {
            m.Settings["headerPosition"] = "bottom";
            m.Settings["nameStyle"] = "firstName";
            PersonLink.Link(m.Settings, new("77", "Sam Lee", "Sam", "Lee", "https://people.test/sam.jpg"));
        });
        Module(ModuleModel.CreateTime("countdown"), m =>
        {
            m.TimeConfig["autoStartCountdownInLiveMode"] = true;
            m.TimeConfig["countdownSeconds"] = 600;
        });
        Module(ModuleModel.CreateTime("timer"), m =>
        {
            m.TimeConfig["timerElapsedAlertThresholdSeconds"] = 300;
            m.TimeConfig["timerElapsedAlertColor"] = new RelayColor(1, 0.5, 0).ToJson();
        });
        Module(ModuleModel.CreatePerson("Jo", "Park", "Vocals"), m =>
        {
            (m.Settings["source"], m.Settings["pcoTeamName"], m.Settings["pcoPositionName"], m.Settings["pcoAssignmentSlot"]) = ("pcoTeam", "Band", "Vocals", 1);
        });
        PlanningCenterTiles(session, Module);
        GearTiles(session, Module);
        PeopleTiles(session, Module);
        session.SelectTiles(session.Tab!.Tiles.Take(2).Select(t => t.Id));
        session.GroupSelectedTiles("Front", new RelayColor(1, 0.5, 0));
        session.AddGuide(true, 960);
        session.AddGuide(false, 540);
        session.AddTab();
        session.SetCanvasSize(1280, 720);
        return session.File!;
    }

    /// <summary>A rundown and a LIVE tile, with a plan loaded from the pretend Planning Center.</summary>
    private static void PlanningCenterTiles(DashboardSession session, Action<JsonObject, Action<ModuleModel>?> add)
    {
        session.AddTile();
        session.EditTile("x", t => t.Name = "Service");
        add(ModuleModel.CreatePcoRundown(), m => m.EditRundown((json, config) =>
        {
            (json["rundownNowMarkerSource"], json["rundownRowDensity"], json["rundownOverflowBehavior"], json["rundownMinimumScale"]) = ("pcoLive", "compact", "startAtCurrent", 0.4);
            (json["rundownNowMarkerTimecodeMode"], json["rundownNowMarkerTimecodeOffsetSeconds"]) = ("fromServiceStart", 3600);
            json["rundownNowMarkerTimecode"] = ModuleModel.TimecodeDefaults();
            json.Obj("rundownNowMarkerTimecode")!["linkSourceDeviceID"] = "MAC-1";
            (json["rundownServiceTimeCellStyle"], json["rundownLeaderStyle"], json["rundownVisibleNoteCategories"]) = ("dots", "initials", "Audio");
            json["rundownLeaderPhotoSource"] = "localThenPlanningCenter";
            config.SetShown(RundownColumn.Leader, true);
            config.SetShown(RundownColumn.Author, true);
            config.SetWidth(RundownColumn.Author, 160);
            config.SetWidthMode(RundownColumn.Item, "fill");
            config.SetWraps(RundownColumn.Item, true);
            config.Move(RundownColumn.Item, 0);
            config.SetSummaryHidden("planDate", true);
            config.MoveSummary("serviceTime", 0);
        }));
        add(ModuleModel.CreatePcoLive(), m => m.Settings["countdownMode"] = "endServiceOnTime");

        const string times = "9:00\u202FAM||10:30\u202FAM";
        session.Edit("x", () =>
        {
            foreach (var (key, value) in new (string, JsonNode)[]
            {
                ("serviceTypeID", "10"), ("serviceTypeName", "Sunday Morning"), ("planID", "100"), ("planTitle", "Advent Week 2"), ("planDateLabel", "Dec 6, 2026"),
                ("serviceTimeName", times), ("teamName", "Band"), ("pcoAutoAdvanceEnabled", true), ("pcoAutoAdvanceCheckWeekday", 2), ("pcoAutoAdvanceCheckTimeMinutes", 900),
            }) session.Tab!.Json[key] = value;
        });
        if (!session.StorePlan(session.Tab!.Id, PcoSnapshot.Key(session.Tab.Json), Task.Run(() => FakePlanningCenter.LoadPlan(times)).Result))
            throw new InvalidOperationException("The plan wasn't stored.");
        session.StoreNote(session.Tab.Id, "100", "i1", "Cue the choir", new(2026, 12, 6, 14, 0, 0, TimeSpan.Zero));
    }

    /// <summary>Modules that show gear on the network, with every choice the sidebar offers.</summary>
    private static void PeopleTiles(DashboardSession session, Action<JsonObject, Action<ModuleModel>?> add)
    {
        var draft = session.File!.Copy();
        draft.Root.Arr("rosters")!.Add(PeopleTests.People());
        foreach (var tab in draft.Tabs) Rosters.SetDefault(tab, Rosters.Find(draft, PeopleTests.PeopleId)!, true);
        session.EditRosters(draft);
        static JsonObject Item(string type, JsonObject item) => new() { ["id"] = Json.NewId(), ["assignmentTypeID"] = type, ["itemRef"] = item };

        session.AddTile();
        session.EditTile("x", t => t.Name = "People");
        add(ModuleModel.CreatePicker(), m =>
        {
            var roster = new RosterModel(PeopleTests.People());
            (m.Settings["selectedRosterID"], m.Settings["selectedColumnID"], m.Settings["selectedRowID"]) = (PeopleTests.PeopleId, PeopleTests.NameId, roster.Rows[0].Id);
            (m.Settings["cachedRosterColumns"], m.Settings["cachedRosterRows"]) = (roster.ColumnArray.DeepClone(), roster.RowArray.DeepClone());
        });
        add(ModuleModel.CreateRosterTeam(), m =>
        {
            var c = m.Config("rosterTeamAssignmentsConfig");
            (c["selectedRosterID"], c["nameColumnID"], c["notesColumnID"], c["sortMode"], c["groupByTeam"]) = (PeopleTests.PeopleId, PeopleTests.NameId, PeopleTests.NotesId, "teamName", true);
            c.Obj("extras")!["showPersonAvatars"] = true;
        });
        add(ModuleModel.CreatePcoTeam(), m =>
        {
            var c = m.Config("pcoConfig");
            (c["showTeamMemberStatus"], c["useStatusStyledAssignmentCards"], c["hideDeclinedAssignments"], c["teamAssignmentSortMode"], c["assignmentTwoColumnThreshold"], c["teamName"]) =
                (false, true, true, "scheduleTime", 8, "Band||Tech");
            var extras = TeamGear.Extras(c);
            extras["personPhotoSource"] = "localThenPlanningCenter";
            extras["byKey"] = new JsonObject { ["pid:7"] = new JsonObject { ["assignments"] = new JsonArray(
                Item("mic", new() { ["kind"] = "wireless", ["wireless"] = new JsonObject { ["vendor"] = "shure", ["deviceID"] = "11111111-2222-3333-4444-555555555555", ["channelIndex"] = 1, ["deviceName"] = "Rack", ["channelName"] = "Lead" } }),
                Item("notes", new() { ["kind"] = "text", ["text"] = "Stand 2" })), ["suppressedTypeIDs"] = new JsonArray("iem") } };
            extras["roleRulesByPosition"] = new JsonObject { ["vocals"] = new JsonObject { ["assignments"] = new JsonArray(Item($"roster.{PeopleTests.NotesId}",
                new() { ["kind"] = "rosterColumn", ["columnID"] = PeopleTests.NotesId, ["columnTitle"] = "Pack", ["rowID"] = "CCCCCCCC-0000-0000-0000-000000000001", ["text"] = "4" })) } };
        });
        session.AddTile();
        session.EditTile("x", t => t.Name = "Pages");
        add(ModuleModel.CreateWebpage(), m => (m.Settings["urlString"], m.Settings["refreshIntervalSeconds"], m.Settings["sessionMode"], m.Settings["renderMode"], m.Settings["allowInteractionInLiveMode"]) =
            ("https://example.com", 60.0, "privateSession", "mobile", true));
        add(ModuleModel.CreateDocument(), m => (m.Settings["cachedFilePath"], m.Settings["displayName"], m.Settings["selectedPageIndex"], m.Settings["pdfPageCount"], m.Settings["snapshotImageData"], m.Settings["snapshotPixelSize"]) =
            ("C:\\Relay\\plot.pdf", "plot.pdf", 1, 2, "iVBORw0KGgo=", 1000));
    }

    private static void GearTiles(DashboardSession session, Action<JsonObject, Action<ModuleModel>?> add)
    {
        const string profile = "11111111-2222-3333-4444-555555555555";
        static void Set(JsonObject config, params (string Key, JsonNode Value)[] settings)
        {
            foreach (var (key, value) in settings) config[key] = value;
        }

        session.AddTile();
        session.EditTile("x", t => t.Name = "Screens");
        add(ModuleModel.CreateProPresenter(), m => Set(m.Config("proPresenterConfig"), ("connectionProfileID", profile), ("showSlideNumbers", true), ("showGroupName", true),
            ("showGroupColor", true), ("slideContentMode", "thumbnail"), ("maxPreviewLines", 4), ("showHostAndPort", true)));
        add(ModuleModel.CreateProPresenter(), m => Set(m.Config("proPresenterConfig"), ("dataMode", "timersCurrent"), ("selectedTimerUUID", "t1")));
        add(ModuleModel.CreateProPresenter(), m => Set(m.Config("proPresenterConfig"), ("dataMode", "stageMessage"), ("messageTarget", "audience"),
            ("audienceMessageFlashEnabled", true), ("audienceMessageFlashColor", new RelayColor(1, 0.5, 0).ToJson()), ("audienceMessageFlashRepeatCount", 3), ("audienceMessageFlashIndefinite", true),
            ("stageMessageFlashEnabled", false), ("stageMessageFlashColor", new RelayColor(1, 0, 0).ToJson()), ("stageMessageFlashRepeatCount", 8), ("stageMessageFlashIndefinite", false)));
        add(ModuleModel.CreateResolume(), m => Set(m.Config("resolumeConfig"), ("profileID", profile), ("view", "nowPlaying"),
            ("layerSelection", new JsonObject { ["layer"] = new JsonObject { ["index"] = 2, ["name"] = "Videos" } })));
        add(ModuleModel.CreateResolume(), m => Set(m.Config("resolumeConfig"), ("showTitle", false), ("showThumbnails", false), ("thumbnailSize", 60.0),
            ("showsEmptyLayers", false), ("endWarningSeconds", 10), ("pollIntervalSeconds", 2.5), ("layerSelection", new JsonObject { ["all"] = new JsonObject() })));

        session.AddTile();
        session.EditTile("x", t => t.Name = "Online");
        add(ModuleModel.CreateMusicPlayer(), m => Set(m.Settings, ("app", "spotifyAccount"), ("showsArtwork", false), ("fadeOutSeconds", 12.0), ("worksWhileEditing", true)));
        add(ModuleModel.CreateYouTube(), m => Set(m.Settings, ("selectedBroadcastID", "abc123"), ("selectedBroadcastTitle", "Morning Service"), ("selectedStreamID", "s1"), ("pollIntervalSeconds", 30.0),
            ("showHealthDetails", false)));
        add(ModuleModel.CreateNdi(), m => Set(m.Settings, ("sourceID", "STAGE (Output 1)"), ("sourceName", "STAGE (Output 1)"), ("qualityTier", "live"), ("fpsCap", 30), ("displayMode", "fill"),
            ("showOverlay", false)));

        session.AddTile();
        session.EditTile("x", t => t.Name = "Timecode");
        add(ModuleModel.CreateTimecode(), m => Set(m.Config("timecodeConfig"), ("timecodeMIDISourceID", 12345), ("showHeader", false)));
        add(ModuleModel.CreateTimecode(), m => Set(m.Config("timecodeConfig"), ("ltcDeviceUID", "{0.0.1.00000000}.{interface}"), ("ltcChannel", 3), ("ltcDeviceName", "Interface")));
        add(ModuleModel.CreateDawTransport(), m => Set(m.Config("dawTransportConfig"), ("dawType", "genericHUI"), ("connectionName", "Playback"), ("midiInputSourceID", 12345), ("midiOutputDestinationID", 2147483647),
            ("appendMTCToDAWDisplay", true), ("showDebugUI", true)));

        session.AddTile();
        session.EditTile("x", t => t.Name = "Audio");
        add(ModuleModel.CreateSplMeter(), m => Set(m.Settings, ("inputID", profile), ("weighting", "ca"), ("timeWeighting", "slow"), ("averagingEnabled", true), ("averagingWindowSeconds", 300.0), ("publishHz", 5.0),
            ("limitColorEnabled", true), ("limitColorNormal", new RelayColor(0, 1, 0).ToJson()), ("limitColorWarning", new RelayColor(1, 1, 0).ToJson()), ("limitColorAlert", new RelayColor(1, 0, 0).ToJson()), ("caUpperLimit", 14.5)));
        add(ModuleModel.CreateRta(), m => Set(m.Settings, ("inputID", profile), ("additionalInputIDs", new JsonArray("22222222-2222-3333-4444-555555555555")), ("bandResolution", "twelfthOct"), ("displayMode", "filledCurve"),
            ("timeSmoothing", "slow"), ("weighting", "c"), ("levelScale", "calibrated"), ("rangeCalibrationDb", 100.0), ("dBRangeLow", 10.0), ("dBRangeHigh", 100.0), ("opacity", 0.8)));
        add(ModuleModel.CreateSpectrograph(), m =>
        {
            Set(m.Settings, ("inputID", profile), ("linkToRTA", true), ("scrollRate", 12.0), ("showFrequencyAxis", false));
            m.Settings.Obj("colorMap")!["preset"] = "amber";
        });
        add(ModuleModel.CreateTranscription(), m =>
        {
            Set(m.Settings, ("label", "Captions"), ("listensOutsideLiveMode", false), ("usesRelativeTimestamps", true), ("showsDiagnostics", true), ("includeSourceNamesInExport", false),
                ("retention", new JsonObject { ["limitsEnabled"] = true, ["maxMinutes"] = 30, ["maxEntries"] = 500, ["maxCharacters"] = 0 }));
            var input = TranscriptionInput.Create("Pulpit");
            (input.Json["id"], input.DeviceId, input.Channel) = (profile, "usb", 4);
            var source = TranscriptionSource.Create(input);
            (source["channelName"], source["liveModeOnly"]) = ("Pastor", true);
            m.Settings["sources"] = new JsonArray(TranscriptionSource.Create(0), source);
        });

        session.AddTile();
        session.EditTile("x", t => t.Name = "Wireless");
        add(ModuleModel.CreateShure(), m => Set(m.Config("shureConfig"), ("selectedChannel", new ChannelRef(profile, 2).ToJson()), ("showIPPort", true), ("showBattery", false)));
        add(ModuleModel.CreateSennheiser(), m => Set(m.Config("sennheiserConfig"), ("externalDeviceID", profile), ("channelIndex", 3), ("channelRemoteID", "r-3"), ("showHost", true), ("showRF", false)));
        add(ModuleModel.CreateShureOverview(), m => Set(m.Config("shureOverviewConfig"), ("deviceScope", "selectedDevices"), ("selectedDeviceIDs", new JsonArray(profile)), ("defaultTab", "iems"),
            ("lowBatteryWarningPercent", 40), ("criticalBatteryPercent", 20), ("lowRFWarningThreshold", 3), ("criticalRFThreshold", 2), ("staleTelemetryTimeoutSeconds", 12), ("hideOfflineChannels", true),
            ("showFrequency", false), ("showDeviceName", false), ("audioActivityMode", 2), ("showSummaryStatusChips", false), ("showChannelStatusPill", false), ("showLastUpdatedTimestamp", true),
            ("sortOrder", "battery"), ("cardSize", "large"), ("displayStyle", "cards"), ("channelPersonAssignments", new JsonObject { ["device:rack a:channel:1"] = "__custom__", ["device:rack a:channel:2"] = "Alex" }),
            ("customChannelNames", new JsonObject { ["device:rack a:channel:1"] = "Lead" }), ("alertsEnabled", true), ("alertSoundEnabled", false), ("alertOnBattery", false), ("alertOnRF", false),
            ("alertOnConnectionLost", false), ("alertOnServiceShortfall", false), ("serviceCheckSource", "fixedTime"), ("serviceEndMinutesAfterMidnight", 690), ("batteryReserveMinutes", 30),
            ("includeSennheiser", true), ("chargers", new JsonArray(ChargerProfile.Create())), ("frequencyCheckEnabled", false), ("minimumChannelSpacingKHz", 400), ("intermodMarginKHz", 50)));
        add(ModuleModel.CreateConsoleMeters(), m => Set(m.Settings, ("deviceID", profile), ("firstChannel", 3), ("channelCount", 4), ("pickedChannels", new JsonArray(3, 5, 9, 12)), ("style", "bridge"),
            ("showChannelNames", false), ("showDBValues", false), ("showPeakHold", false), ("showDynamics", false)));
        add(ModuleModel.CreateKlangCue(), m => Set(m.Settings, ("deviceID", profile), ("mixes", new JsonArray(1, 3)), ("columns", 2), ("showsOffButton", false), ("tapCuedMixToTurnOff", false), ("worksWhileEditing", true)));
    }

    public static JsonNode WithoutIds(JsonNode node)
    {
        var copy = node.DeepClone();
        void Clear(JsonNode? n)
        {
            if (n is JsonObject o)
            {
                if (o.ContainsKey("id")) o["id"] = "";
                if (o.Arr("tileIds") is { } ids) o["tileIds"] = ids.Count;
                foreach (var (_, child) in o) Clear(child);
            }
            else if (n is JsonArray a) foreach (var child in a) Clear(child);
        }
        Clear(copy);
        return JsonNode.Parse(copy.ToJsonString())!;
    }

    public static string RepositoryRoot([System.Runtime.CompilerServices.CallerFilePath] string here = "")
    {
        var folder = new DirectoryInfo(Path.GetDirectoryName(here)!);
        while (folder is not null && !Directory.Exists(Path.Combine(folder.FullName, "RelayTests"))) folder = folder.Parent;
        return folder?.FullName ?? throw new DirectoryNotFoundException("The repository isn't above this test.");
    }
}

public class SessionTests
{
    private static DashboardSession Open()
    {
        var session = new DashboardSession();
        session.New();
        return session;
    }

    [Fact]
    public void Undo_returns_to_saved()
    {
        var session = Open();
        Assert.False(session.HasUnsavedChanges);
        session.AddTile();
        Assert.True(session.HasUnsavedChanges);
        session.Undo();
        Assert.False(session.HasUnsavedChanges);
        Assert.Empty(session.Tab!.Tiles);
        session.Redo();
        Assert.Single(session.Tab!.Tiles);
        Assert.True(session.HasUnsavedChanges);
    }

    [Fact]
    public void Typing_is_one_undo_step()
    {
        var session = Open();
        session.AddTile();
        foreach (string name in new[] { "N", "No", "Not" }) session.EditTile("Rename Tile", t => t.Name = name, key: "name");
        session.Undo();
        Assert.Equal("Tile 1", session.SelectedTile!.Name);
    }

    [Fact]
    public void New_tiles_take_free_space_near_the_middle_of_the_view()
    {
        var session = Open();
        for (int i = 0; i < 8; i++) session.AddTile((400, 400));
        var tiles = session.Tab!.Tiles.ToList();
        Assert.Equal(Enumerable.Range(1, 8).Select(i => $"Tile {i}"), tiles.Select(t => t.Name));
        foreach (var a in tiles)
        {
            Assert.True(a.X >= 0 && a.Y >= 0 && a.X + a.Width <= 1920 && a.Y + a.Height <= 1080);
            Assert.DoesNotContain(tiles, b => b.Id != a.Id && a.X < b.X + b.Width && b.X < a.X + a.Width && a.Y < b.Y + b.Height && b.Y < a.Y + a.Height);
        }
        Assert.True(Math.Abs(tiles[0].X + 130 - 400) <= 10 && Math.Abs(tiles[0].Y + 100 - 400) <= 10);
    }

    [Fact]
    public void Copies_get_ids_of_their_own()
    {
        var session = Open();
        session.AddTile(module: ModuleModel.CreateText());
        session.DuplicateSelectedTiles();
        session.CopySelectedTiles();
        session.PasteTiles();
        session.DuplicateModule(session.SelectedTile!.Modules[0].Id);
        var ids = session.Tab!.Tiles.SelectMany(t => t.Modules.SelectMany(m => new[] { m.Id, m.Settings.Str("id")! }).Append(t.Id)).ToList();
        Assert.Equal(11, ids.Count);
        Assert.Equal(ids.Count, ids.Distinct().Count());
    }

    [Fact]
    public void Modules_can_be_moved_and_deleted()
    {
        var session = Open();
        session.AddTile();
        session.AddModule(ModuleModel.CreateText());
        session.AddModule(ModuleModel.CreateTime());
        session.AddModule(ModuleModel.CreateSeparator());
        session.MoveModule(session.SelectedTile!.Modules[2].Id, 0);
        Assert.Equal(["separator", "text", "time"], session.SelectedTile!.Modules.Select(m => m.Type));
        session.DeleteModule(session.SelectedTile!.Modules[1].Id);
        Assert.Equal([0, 1], session.SelectedTile!.Modules.Select(m => m.Order));
        session.Undo();
        session.Undo();
        Assert.Equal(["text", "time", "separator"], session.SelectedTile!.Modules.Select(m => m.Type));
    }

    [Fact]
    public void Tabs_that_are_only_watched_and_live_mode_cannot_be_edited()
    {
        var session = Open();
        session.AddTile();
        session.SetLive(true);
        session.AddTile();
        session.Undo();
        Assert.Single(session.Tab!.Tiles);
        session.SetLive(false);
        foreach (string field in new[] { "lanMirrorShareId", "syncGroupID" })
        {
            session.Tab!.Json[field] = "G";
            session.IsViewOnly = tab => tab.SyncGroup == "G";
            session.AddTile();
            session.RenameTab("x");
            session.DeleteTab();
            Assert.Single(session.Tab!.Tiles);
            Assert.Equal("Tab 1", session.Tab!.Name);
            session.Tab.Json.Remove(field);
        }
    }

    [Fact]
    public void Tiles_this_app_cannot_fully_read_are_not_duplicated()
    {
        var session = Open();
        session.AddTile(module: new JsonObject { ["id"] = "B", ["kind"] = new JsonObject { ["type"] = "fromANewerRelay" } });
        session.DuplicateSelectedTiles();
        Assert.Single(session.Tab!.Tiles);
    }

    [Fact]
    public void Style_carries_the_look_but_not_the_modules()
    {
        var session = Open();
        session.AddTile(module: ModuleModel.CreateText());
        session.EditTile("x", t => { t.CornerRadius = 30; t.Json["textFontSize"] = 40; });
        session.CopyStyle();
        session.AddTile();
        session.PasteStyle();
        Assert.Equal((30, 40, 0), (session.SelectedTile!.CornerRadius, session.SelectedTile.TextFontSize, session.SelectedTile.Modules.Count));
        session.ResetStyle();
        Assert.Equal(12, session.SelectedTile.CornerRadius);
        Assert.Null(session.SelectedTile.TextFontSize);
    }
}

public class LayoutTests
{
    private static IReadOnlyList<ModuleModel> Modules(params JsonObject[] modules) => modules.Select(m => new ModuleModel(m)).ToList();

    [Fact]
    public void Modules_share_the_height_and_stay_inside_the_tile()
    {
        var frames = ModuleLayoutPlan.Frames(Modules(ModuleModel.CreateText(), ModuleModel.CreateTime()), false, 260, 200, 0, 8);
        Assert.Equal([(0, 96), (104, 96)], frames.Select(f => (f.Y, f.Height)));
        Assert.All(frames, f => Assert.Equal(260, f.Width));
    }

    [Theory]
    [InlineData(false, 60, 40)]
    [InlineData(true, 60, 40)]
    [InlineData(false, 260, 200)]
    [InlineData(true, 1000, 90)]
    public void Nothing_overlaps_or_goes_missing_however_small_the_tile(bool horizontal, double width, double height)
    {
        var frames = ModuleLayoutPlan.Frames(
            Modules(ModuleModel.CreateText(), ModuleModel.CreateSeparator(), ModuleModel.CreatePerson(), ModuleModel.CreateTime()), horizontal, width, height, 12, 8);
        double at = 0;
        foreach (var f in frames)
        {
            double start = horizontal ? f.X : f.Y, length = horizontal ? f.Width : f.Height;
            Assert.True(start >= at - 0.001 && length >= 0);
            at = start + length;
        }
        Assert.True(at <= (horizontal ? width : height) + 0.001);
    }

    [Fact]
    public void Dragging_an_edge_leaves_the_opposite_one()
    {
        var rect = new TileRect(100, 100, 200, 100);
        var left = Snapping.Resize(rect, -1, 0, -48, 30, [], 1920, 1080, 6);
        Assert.Equal(new TileRect(52, 100, 248, 100), left);
        var tiny = Snapping.Resize(rect, -1, -1, 900, 900, [], 1920, 1080, 0);
        Assert.Equal((300, 200, TileModel.MinimumSize), (tiny.Right, tiny.Bottom, tiny.Width));
        Assert.Equal(300, Snapping.Resize(rect, 1, 0, 97, 0, [new(400, 0, 50, 50)], 1920, 1080, 6).Width);
    }
}

public class TimeTests
{
    [Fact]
    public void Dates_use_the_patterns_saved_by_the_mac()
    {
        var date = new DateTime(2026, 12, 6, 15, 4, 9);
        var us = CultureInfo.GetCultureInfo("en-US");
        Assert.Equal("Sun, Dec 6", SwiftDateFormat.Format(date, "EEE, MMM d", us));
        Assert.Equal("Sunday, Dec 6", SwiftDateFormat.Format(date, "EEEE, MMM d", us));
        Assert.Equal("3:04:09 PM", SwiftDateFormat.Format(date, "h:mm:ss a", us));
        Assert.Equal("2026-12-06 o'clock", SwiftDateFormat.Format(date, "yyyy-MM-dd 'o''clock'", us));
    }

    [Fact]
    public void Countdowns_count_down_then_over()
    {
        var now = new DateTime(2026, 1, 1);
        var watch = new StopwatchState(() => now);
        watch.Start();
        now = now.AddSeconds(59.5);
        Assert.Equal((1, 0), (watch.Remaining(60), watch.Overrun(60)));
        watch.Pause();
        now = now.AddHours(1);
        Assert.Equal(1, watch.Remaining(60));
        watch.Start();
        now = now.AddSeconds(5.6);
        Assert.Equal((0, 5), (watch.Remaining(60), watch.Overrun(60)));
    }

    [Theory]
    [InlineData("5", 300)]
    [InlineData("5:30", 330)]
    [InlineData("1:00:00", 3600)]
    [InlineData("", null)]
    [InlineData("a:b", null)]
    [InlineData("-5", null)]
    [InlineData("999999999", null)]
    public void Reads_a_typed_length(string text, int? seconds) => Assert.Equal(seconds, TimeSettings.Parse(text));
}
