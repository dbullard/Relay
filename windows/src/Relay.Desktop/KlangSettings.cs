using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>
/// The KLANG part of a processor's settings: what Relay reads from it, live, and what Relay may change on it. The
/// switches take effect at once: they're about this PC, not the processor.
/// </summary>
internal sealed class KlangPanel : UserControl
{
    private readonly Gear gear;
    private readonly DeviceProfile item;
    private readonly StackPanel reading = Ui.Column(8), control = Ui.Column(8), log = Ui.Column(6);
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(0.5) };
    private Shared<Endpoint, KlangProcessor>.Lease? lease;
    private string? shownReading, shownControl, shownLog;
    private bool showsChannels, showsLog;
    private int? mix;

    public KlangPanel(Gear gear, DeviceProfile item)
    {
        (this.gear, this.item) = (gear, item);
        Content = Ui.Column(12, Ui.Text("KLANG Processor", 13, 600), reading, Ui.Divider(), control, log);
        timer.Tick += (_, _) => Match();
        Match();
    }

    private KlangProcessor? Processor => lease?.Value;

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        // As it was saved: an address that's still being typed isn't asked.
        if (gear.Connections.Device(item.Id) is { Kind: DeviceProfile.Klang } saved) lease = gear.HoldKlang(saved);
        timer.Start();
        Match();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        timer.Stop();
        lease?.Dispose();
        lease = null;
        base.OnDetachedFromVisualTree(e);
    }

    /// <summary>Draws what changed. Each part is left alone while it's the same, so a switch isn't taken from under the pointer.</summary>
    private void Match()
    {
        var p = Processor;
        string states = p is null ? "" : string.Join('\n', p.States.Select(s => $"{s.Key} {p.MixName(s.Key)} {s.Value.ReadAt is not null} {s.Value.OutputDb} {s.Value.Muted}"));
        string channels = showsChannels ? $"{mix} {string.Join('\n', p?.States.Where(s => s.Value.Channels.Count > 0).Select(s => $"{s.Key} {(s.Key == Shown ? string.Join('\n', s.Value.Channels.Values) : "")}") ?? [])}" : $"{p?.States.Values.Any(s => s.Channels.Count > 0)}";
        Redraw(ref shownReading, $"{item.IsEnabled} {p?.Phase} {p?.Failure} {p?.Unit?.Text} {(states.Contains("False", StringComparison.Ordinal) ? p?.Followed : null)}\n{states}\n{channels}", reading, Reading);
        Redraw(ref shownControl, $"{gear.Connections.Settings("klangControl")?.Obj(item.Id)?.ToJsonString()} {p?.MixCount} {string.Join('\n', p?.Mixes ?? new Dictionary<int, string>())}", control, Control);
        var entries = gear.KlangLog(item);
        Redraw(ref shownLog, $"{showsLog} {string.Join('\n', entries.Take(20))} {entries.Count}", log, () => Log(entries));
    }

    private static void Redraw(ref string? shown, string now, StackPanel panel, Func<IEnumerable<Control>> draw)
    {
        if (shown == now) return;
        shown = now;
        panel.Children.Clear();
        panel.Children.AddRange(draw());
    }

    private static TextBlock Note(string text) => Ui.Wrapped(text, 11);

    // Reading

    private IEnumerable<Control> Reading()
    {
        var (color, title, detail) = !item.IsEnabled ? (Ui.White(0.35), "Turned Off", "Relay won’t read this processor until you turn it back on.") : Processor?.Phase switch
        {
            null => (Ui.White(0.35), "Not Reading", "Enter the processor’s IP address and save it."),
            KlangPhase.Online => (Ui.Green, "Connected", Processor.Unit?.Text ?? ""),
            KlangPhase.Connecting => (Ui.Secondary, "Connecting…", "Waiting for the processor to answer."),
            KlangPhase.NotAnswering => (NodeCard.Orange, "Not Answering", "Check that it’s on and on the same network as this PC, and that the IP is right."),
            KlangPhase.VersionRefused => (NodeCard.Orange, "Version Refused", Processor.Failure ?? ""),
            _ => (Ui.Red, "Can’t Connect", Processor.Failure ?? ""),
        };
        yield return Ui.Row(0, ConsoleMetersView.Dot(color), Ui.Text(title, 13, 600));
        if (detail.Length > 0) yield return Note(detail);
        if (Processor is not { States.Count: > 0 } p) yield break;

        yield return Ui.Text("Mixes", 11, 400, Ui.Secondary);
        foreach (var (number, one) in p.States)
        {
            string said = one.ReadAt is null ? p.Followed == number ? "Reading…" : "Not read yet"
                : string.Join(" · ", new[] { one.OutputDb is { } level ? $"Out {KlangWrite.Db(level)}" : null, one.Muted > 0 ? $"{one.Muted} muted" : null }.OfType<string>());
            yield return Ui.Split(Numbered(number, p.MixName(number)), Ui.Text(said, 11, 400, Ui.Secondary));
        }
        if (Shown is not { } shown) yield break;
        yield return Fold("Channels", showsChannels, () => showsChannels = !showsChannels);
        if (!showsChannels) yield break;
        yield return Ui.Setting("Mix", Ui.Choice("Mix", [.. p.States.Where(s => s.Value.Channels.Count > 0).Select(s => (s.Key, $"{s.Key} · {p.MixName(s.Key)}"))], shown, n =>
        {
            mix = n;
            Match();
        }));
        foreach (var channel in p.States[shown].Channels.Values.Where(c => c.IsVisible)) yield return Row(channel);
    }

    /// <summary>The mix whose inputs are listed: the picked one, or the first that was read.</summary>
    private int? Shown => Processor?.States.Where(s => s.Value.Channels.Count > 0).Select(s => (int?)s.Key).OrderBy(n => n != mix).FirstOrDefault();

    private static StackPanel Numbered(int number, string name, Control? mark = null)
    {
        var digits = Ui.Text($"{number}", 11, 400, Ui.Secondary);
        (digits.Width, digits.TextAlignment, digits.VerticalAlignment) = (22, TextAlignment.Right, VerticalAlignment.Center);
        var row = Ui.Row(8, digits);
        if (mark is not null) row.Children.Add(mark);
        row.Children.Add(Ui.Text(name));
        return row;
    }

    private static Grid Row(KlangChannel channel)
    {
        var mark = channel.Color is { } argb ? new Border { Width = 4, Height = 14, CornerRadius = new(2), Background = new SolidColorBrush(Color.FromUInt32(argb | 0xFF00_0000)), VerticalAlignment = VerticalAlignment.Center } : null;
        var gain = Ui.Text(channel.GainDb > -100 ? KlangWrite.Db(channel.GainDb) : "Off", 11, 400, channel.IsMuted ? Ui.Tertiary : Ui.Secondary);
        (gain.Width, gain.TextAlignment) = (64, TextAlignment.Right);
        var end = Ui.Row(6);
        if (channel.IsSoloed) end.Children.Add(Badge("S", "Soloed", Brushes.Gold));
        if (channel.IsMuted) end.Children.Add(Badge("M", "Muted", Ui.Red));
        end.Children.Add(gain);
        return Ui.Split(Numbered(channel.Input, channel.Name.Length > 0 ? channel.Name : $"Input {channel.Input}", mark), end);
    }

    private static Border Badge(string letter, string meaning, IBrush color)
    {
        var text = Ui.Text(letter, 10, 700, color);
        (text.HorizontalAlignment, text.VerticalAlignment) = (HorizontalAlignment.Center, VerticalAlignment.Center);
        var badge = new Border { Width = 16, Height = 16, CornerRadius = new(3), Background = Ui.Fill, Child = text };
        AutomationProperties.SetName(badge, meaning);
        return badge;
    }

    private Button Fold(string label, bool isOpen, Action toggle)
    {
        var fold = Ui.Button(Ui.Row(8, Ui.Icon(isOpen ? Icons.ChevronDown : Icons.ChevronRight, 12, Ui.Secondary), Ui.Text(label)), () =>
        {
            toggle();
            Match();
        });
        (fold.Padding, fold.HorizontalAlignment) = (new(2), HorizontalAlignment.Left);
        AutomationProperties.SetName(fold, label);
        return fold;
    }

    // Control

    private void Change(Action<JsonObject> change)
    {
        gear.Connections.EditSettings("klangControl", all =>
        {
            if (all.Obj(item.Id) is not { } mine) all[item.Id] = mine = [];
            change(mine);
        });
        // After the press that did it is over.
        Dispatcher.UIThread.Post(Match);
    }

    private IEnumerable<Control> Control()
    {
        var now = gear.KlangControl(item);
        yield return Ui.Setting("Let Relay Control This Processor", Ui.Switch("Let Relay Control This Processor", now.IsEnabled, on => Change(o => o["isEnabled"] = on)));
        yield return Note("Automations, buttons and the KLANG Cue tile can then send the commands you allow. This only applies to this PC.");
        if (now.IsEnabled)
        {
            yield return Ui.Text("Commands Relay May Send", 11, 400, Ui.Secondary);
            foreach (var (key, title, detail) in KlangControl.Permissions)
            {
                yield return Ui.Setting(title, Ui.Switch(title, now.Allows(key), on => Change(o => o[key] = on)));
                yield return Note(detail);
            }
            if (now.AllowsMutes || now.AllowsLevels)
            {
                yield return Ui.Text("Mixes Relay May Change (Mutes and Levels)", 11, 400, Ui.Secondary);
                int count = Math.Max(Processor?.MixCount ?? 0, now.Mixes.LastOrDefault());
                if (count == 0) yield return Note("The mixes show here once Relay has connected to the processor.");
                for (int n = 1; n <= count; n++)
                {
                    int number = n;
                    string name = Processor?.MixName(n) ?? $"Mix {n}";
                    yield return Ui.Split(Numbered(n, name), Ui.Switch($"Allow changes to mix {n}, {name}", now.Mixes.Contains(n), on => Change(o =>
                        o["allowedMixes"] = new JsonArray([.. (on ? KlangControl.From(o).Mixes.Append(number) : KlangControl.From(o).Mixes.Where(m => m != number)).Order().Select(m => (JsonNode)m)]))));
                }
            }
        }
        yield return Note((now.IsEnabled ? "Relay changes only what’s allowed above, and only when an automation, button or Cue tile asks." : "Relay only reads from the processor and never changes a mix.")
            + " Relay shows in KLANG’s device list as “Relay”. It reads the mixes one at a time, so a change made on another device can take up to a minute to show here.");
    }

    // What was sent

    private IEnumerable<Control> Log(IReadOnlyList<KlangLogEntry> entries)
    {
        if (entries.Count == 0) yield break;
        yield return Fold($"Changes Relay Sent ({entries.Count})", showsLog, () => showsLog = !showsLog);
        if (!showsLog) yield break;
        foreach (var entry in entries.Take(20))
        {
            var (icon, color) = entry.Status switch
            {
                KlangChangeStatus.Confirmed => (Icons.CheckCircle, Ui.Green), KlangChangeStatus.NotApplied or KlangChangeStatus.NotSent => (Icons.Warning, NodeCard.Orange),
                KlangChangeStatus.Unconfirmed => (Icons.Help, Ui.Secondary), KlangChangeStatus.Delivered => (Icons.ArrowRight, Ui.Secondary), _ => (Icons.Clock, Ui.Secondary),
            };
            var mark = Ui.Icon(icon, 13, color);
            mark.VerticalAlignment = VerticalAlignment.Top;
            var words = Ui.Column(2, Ui.Wrapped(entry.Summary, 13, Ui.Primary), Note(string.Join(" · ", new[] { entry.At.LocalDateTime.ToString("MMM d, h:mm:ss tt", System.Globalization.CultureInfo.CurrentCulture), entry.Source, entry.Outcome }.Where(t => t.Length > 0))));
            Grid.SetColumn(words, 1);
            yield return new Grid { ColumnDefinitions = new("21,*"), Children = { mark, words } };
        }
        yield return Ui.Row(0, Ui.Plain("Clear Changes", () =>
        {
            gear.ClearKlangLog(item);
            Match();
        }, Ui.Red));
    }
}
