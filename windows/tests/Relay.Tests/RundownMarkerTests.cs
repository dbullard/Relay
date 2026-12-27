using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Relay.Core;
using Relay.Core.Timecode;
using Xunit;

namespace Relay.Tests;

/// <summary>The numbers of the Mac's PCORundownNowMarkerTests.</summary>
public class RundownMarkerTests
{
    private static RundownRow Row(string id, int length, params (string Label, string At)[] starts) => new(new()
    {
        ["id"] = id, ["isHeader"] = id == "H", ["lengthSeconds"] = length,
        ["startDatesByLabel"] = new JsonObject(starts.Select(s => KeyValuePair.Create(s.Label, (JsonNode?)PcoText.ToSaved(DateTimeOffset.Parse($"2026-12-13T{s.At}:00Z", null))))),
    });

    private static readonly RundownRow[] Rows =
    [
        Row("H", 0), Row("welcome", 300, ("9:00 AM", "09:00"), ("10:30 AM", "10:30")), Row("song", 240, ("9:00 AM", "09:05"), ("10:30 AM", "10:35")),
        Row("message", 1800, ("9:00 AM", "09:09"), ("10:30 AM", "10:39")),
    ];

    [Theory]
    [InlineData(8, 59, null)]
    [InlineData(9, 0, "welcome")]
    [InlineData(9, 7, "song")]
    [InlineData(9, 38, "message")]
    [InlineData(10, 0, null)]
    [InlineData(10, 36, "song")]
    [InlineData(11, 8, "message")]
    [InlineData(11, 9, null)]
    public void Time_of_day_picks_the_service_that_is_on(int hour, int minute, string? item) =>
        Assert.Equal(item, RundownMarker.At(hour * 3600 + minute * 60, false, 0, Rows, TimeZoneInfo.Utc));

    [Theory]
    [InlineData(3599, null)]
    [InlineData(3600, "welcome")]
    [InlineData(3930, "song")]
    [InlineData(4800, "message")]
    [InlineData(3600 + 39 * 60, null)]
    public void From_the_service_start_uses_the_planned_order(int seconds, string? item) => Assert.Equal(item, RundownMarker.At(seconds, true, 3600, Rows, TimeZoneInfo.Utc));

    [Fact]
    public void Reads_timecode_and_untimed_rows()
    {
        Assert.Equal([9 * 3600 + 4 * 60 + 30, 3600, null, null, null, null],
            new[] { "09:04:30:12", "01:00:00;29", "--:--:--:--", "25:00:00:00", "10:61:00:00", "10:00:00" }.Select(RundownMarker.Seconds));
        Assert.Equal(("01:02:05:00", "00:00:00:00"), (RundownMarker.Text(3725), RundownMarker.Text(-5)));
        Assert.Null(RundownMarker.At(0, false, 0, [Row("a", 60)], TimeZoneInfo.Utc));
        Assert.Null(RundownMarker.At(0, true, 0, [Row("a", 60)], TimeZoneInfo.Utc));
        // A last item without a length still counts for a minute.
        RundownMarker.Slot[] slots = [new("a", 100, 50), new("b", 150, 0)];
        Assert.Equal([null, "a", "a", "b", "b", null], new[] { 99, 100, 149, 150, 209, 210 }.Select(s => RundownMarker.ItemAt(s, slots)));
        Assert.Equal(60, RundownMarker.Seconds(new TimecodeReading(TimecodeStatus.Stopped, TimecodeRate.Fps25, 1510)));
        Assert.Null(RundownMarker.Seconds(new TimecodeReading(TimecodeStatus.Lost, TimecodeRate.Fps25, 1510)));
    }
}

public sealed partial class WindowTests
{
    [AvaloniaFact]
    public async Task The_rundown_follows_timecode()
    {
        SignInForTest();
        window.New(1600, 900);
        PlanTab();
        AddTile("Rundown", 40, 90, 700, 560, ModuleModel.CreatePcoRundown());
        Session.SetLive(true);
        await Until(() => RundownRow.From(Session.Tab!).Count == 10);
        Session.SetLive(false);
        Session.SelectTile(Session.Tab!.Tiles.First().Id);
        OpenSidebar();
        ScrolledTo(Find<ComboBox>("Highlight"));
        Choose("Highlight", "Timecode");
        Choose("Source", "Test Keys");
        Choose("Timecode is", "From service start");
        Type("Service starts at", "01:00:00:00");
        var config = Session.Tab.Tiles.First().Modules[0].Rundown;
        Assert.Equal((true, 3600, midi.Inputs[0].Id), (config.TimecodeFromStart, config.TimecodeOffset, config.Timecode!.Int("timecodeMIDISourceID")));
        ScrolledTo(Find<ComboBox>("Timecode is"));
        Assert.False(ShowsNow());

        Roll("Test Keys", TimecodeValueAt(1, 0, 10, 0), 1, 1);
        await Until(ShowsNow);
        Snapshot("rundown-timecode");
        // Past the end of the service.
        Roll("Test Keys", TimecodeValueAt(9, 0, 0, 0), 1, 1);
        await Until(() => !ShowsNow());
    }

    private bool ShowsNow() => Avalonia.VisualTree.VisualExtensions.GetVisualDescendants(window).OfType<Relay.Desktop.RundownTable>().Single().Current is not null;
}
