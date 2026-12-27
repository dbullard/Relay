using System.Globalization;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>
/// "Battery in Channel Names" on a console's settings: which mic feeds which input, what each input shows, and the
/// options. While it's open it reads the console's names and the receivers.
/// </summary>
public sealed class BatteryNamesCard : UserControl
{
    private static readonly IBrush Orange = new SolidColorBrush(Color.FromRgb(0xFF, 0x9F, 0x0A)).ToImmutable();

    private readonly Gear gear;
    private readonly Batteries batteries;
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(1) };
    private readonly ContentControl top = new(), notes = new(), removedBar = new(), found = new(), foundDetail = new(), options = new();
    private readonly WrapPanel tiles = new();
    private readonly Dictionary<string, (Button Button, Flyout Editor)> byMapping = [];
    private readonly Button match, add;
    private readonly List<IDisposable> open = [];
    private string? drawn, editing, drawnEditor;
    private bool showsOptions, isMatched;
    private (string Text, string? Detail, DateTime Until)? result;
    private (BatteryMapping Mapping, int Index, bool WasRemembered, DateTime Until)? removed;

    public string ConsoleId { get; }

    public BatteryNamesCard(string consoleId, Gear gear, Batteries batteries)
    {
        (ConsoleId, this.gear, this.batteries) = (consoleId, gear, batteries);
        match = Ui.Button(Ui.Row(6, Ui.Icon(Icons.Sparkles, 12), Ui.Text("Match by Name", 13, 500)), Match, null, 7, Ui.Fill);
        AutomationProperties.SetName(match, "Match by Name");
        add = Ui.Button(Ui.Row(6, Ui.Icon(Icons.Plus, 12), Ui.Text("Add Mic", 13, 500)), () => { }, "Pick a mic; Relay pairs it with the input of the same name if there is one.", 7);
        AutomationProperties.SetName(add, "Add Mic");
        Ui.OpensMenu(add, FillMics);
        var stack = Ui.Column(12, top, Ui.Divider(), notes, tiles, removedBar, Ui.Row(12, match, add, found), foundDetail, Ui.Divider(), options);
        Content = Ui.Card("Battery in Channel Names", stack);
        timer.Tick += (_, _) => Draw();
    }

    private DeviceProfile? Console => gear.Connections.Device(ConsoleId);
    private BatteryNameSettings Settings => Console?.BatteryNames() ?? new();
    private void Edit(Func<BatteryNameSettings, BatteryNameSettings> change)
    {
        batteries.Names.Edit(ConsoleId, change);
        Draw();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        // Names saved long ago may be wrong by now, and a level needs its receiver.
        if (Console is { } console)
            foreach (var source in gear.Connections.Devices.Where(d => d.IsMicReceiver()).Select(d => (IDisposable?)gear.HoldShure(d)).Append(batteries.ReadNames(console)))
                if (source is not null) open.Add(source);
        gear.Connections.Changed += Draw;
        batteries.Names.Changed += Draw;
        timer.Start();
        drawn = null;
        Draw();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        gear.Connections.Changed -= Draw;
        batteries.Names.Changed -= Draw;
        timer.Stop();
        foreach (var source in open) source.Dispose();
        open.Clear();
        base.OnDetachedFromVisualTree(e);
    }

    private void Draw()
    {
        if (Console is not { } console || console.NameLimit() is not { } limit) return;
        var settings = Settings;
        int length = settings.Length ?? limit.Length;
        var names = batteries.Names.ConsoleNames(console);
        var mics = batteries.Mics();
        if (result?.Until < DateTime.UtcNow) result = null;
        if (removed?.Until < DateTime.UtcNow) removed = null;
        string? hold = batteries.Names.HoldReason(ConsoleId);
        var rows = settings.Mappings.OrderBy(m => m.Input).Select(m => (Mapping: m, Strip: Strip(m, settings, length), Note: SharedNote(m, mics), IsTwice: settings.Mappings.First(o => o.Input == m.Input).Id != m.Id)).ToList();

        // Drawn again only when something shown changed, so a list isn't closed under the person's hands.
        string key = $"{console.IsEnabled} {console.Name} {hold} {length} {settings.ShouldOffer} {settings.Fingerprint}\n{string.Join('\n', rows.Select(r => $"{r.Mapping.Id}{r.Mapping.LastSent}{r.Strip}{r.Note}"))}\n"
            + $"{string.Join('\n', batteries.Names.NotSharing)}\n{result}{removed}{showsOptions}{editing}\n{string.Join('\n', names)}\n{string.Join('\n', mics.Select(m => (m.DeviceId, m.Channel, m.Name)))}";
        if (key == drawn) return;
        drawn = key;

        top.Content = Top(console, settings, length, hold);
        notes.Content = rows.Count == 0 ? Empty(mics.Count > 0, settings.LinksByName)
            : Ui.Wrapped(settings.IsEnabled && hold is null ? "What each input shows. Click one to change its mic or name." : "What each input will show. Click one to change its mic or name.", 11);
        DrawTiles(rows.Select(r => (r.Mapping, r.Strip, r.Note, r.IsTwice)).ToList(), names, mics, settings);
        removedBar.Content = removed is not { } gone ? null : new Border
        {
            Child = Ui.Split(Ui.Row(8, Ui.Icon(Icons.MinusCircle, 13, Ui.Secondary), Ui.Text($"Removed {(gone.Mapping.BaseName.Length == 0 ? $"input {gone.Mapping.Input}" : $"“{gone.Mapping.BaseName}” (input {gone.Mapping.Input})")}", 12, 400, Ui.Secondary)), Ui.Plain("Undo", Undo)),
            Padding = new(10, 6), CornerRadius = new(8), Background = Ui.Fill,
        };
        removedBar.IsVisible = removed is not null;
        match.IsEnabled = add.IsEnabled = mics.Count > 0;
        found.Content = result is { } r ? Ui.Row(6, Ui.Icon(isMatched ? Icons.CheckCircle : Icons.Question, 13, isMatched ? Ui.Green : Ui.Secondary), Ui.Text(r.Text, 12, 400, Ui.Secondary)) : null;
        foundDetail.Content = result?.Detail is { } detail ? Alert(detail) : null;
        foundDetail.IsVisible = result?.Detail is not null;
        options.Content = Options(settings, length, limit);
    }

    private static Control Alert(string text)
    {
        var row = new DockPanel();
        var icon = Ui.Icon(Icons.Warning, 13, Orange);
        (icon.Margin, icon.VerticalAlignment) = (new(0, 1, 7, 0), VerticalAlignment.Top);
        DockPanel.SetDock(icon, Dock.Left);
        row.Children.Add(icon);
        row.Children.Add(Ui.Wrapped(text, 12, Orange));
        return row;
    }

    // The offer and the switch

    private StackPanel Top(DeviceProfile console, BatteryNameSettings settings, int length, string? hold)
    {
        var column = Ui.Column(10);
        if (settings.ShouldOffer && console.IsEnabled)
        {
            var linked = settings.Effective.Where(m => m.ByName).ToList();
            var strips = new WrapPanel();
            foreach (var mapping in linked.Take(4))
            {
                var strip = Strip(mapping, settings with { IsEnabled = false }, length).Draw();
                strip.Margin = new(0, 0, 6, 4);
                strips.Children.Add(strip);
            }
            if (linked.Count > 4) strips.Children.Add(Ui.Text($"+{linked.Count - 4} more", 12, 400, Ui.Secondary));
            column.Children.Add(new Border
            {
                Child = Ui.Column(10, Ui.Row(7, Ui.Icon(Icons.Sparkles, 14), Ui.Text($"Relay matched {Count(linked.Count, "mic")} to channels with the same name", 13, 600)), strips,
                    Ui.Wrapped("Show each pack’s battery level in these names, like “Wes 80%”?"),
                    Ui.Row(8, Ui.Prominent("Turn On", () => Edit(s => s with { IsEnabled = true })), Ui.Plain("Not Now", () => Edit(s => s with { OfferDismissed = true })))),
                Padding = new(12), CornerRadius = new(10), Background = new SolidColorBrush(Ui.AccentColor, 0.1),
            });
        }
        const string label = "Show Shure battery levels in channel names";
        var toggle = Ui.Switch(label, settings.IsEnabled, on => Edit(s => s with { IsEnabled = on }));
        toggle.IsEnabled = console.IsEnabled;
        int count = settings.Effective.Count();
        var (icon, text, color) = hold is not null ? (Icons.PauseCircle, hold + (hold == BatteryNames.NotLive.Reason ? ": renaming starts when you go Live" : ""), Ui.Secondary)
            : count == 0 ? (Icons.Latest, "Link a mic below to start.", Ui.Secondary) : (Icons.Broadcast, $"Live: {count} {(count == 1 ? "input follows its pack" : "inputs follow their packs")}", Ui.Green);
        column.Children.Add(Ui.Column(4, Ui.Setting(label, toggle), !console.IsEnabled ? Ui.Wrapped("Turn this console on in Relay to use this.")
            : !settings.IsEnabled ? Ui.Wrapped("Each input shows its name plus the pack’s level, like “Wes 80%”.")
            : Ui.Column(2, Ui.Row(6, Ui.Icon(icon, 13, color), Ui.Text(text, 12, 400, color)), Ui.Wrapped("Names go back to normal when you turn this off, leave Live mode or quit."))));
        if (settings.HasContent)
            foreach (var (name, reason) in batteries.Names.NotSharing.OrderBy(n => n.Name)) column.Children.Add(Alert($"Not shared with {name}: it {reason}."));
        return column;
    }

    private static string Count(int count, string what) => $"{count} {what}{(count == 1 ? "" : "s")}";

    private static StackPanel Empty(bool hasMics, bool linksByName)
    {
        var (icon, title, detail) = !hasMics ? (Icons.Wireless, "No Shure receivers yet", "Add a Shure receiver in Devices, then link its mics here.")
            : linksByName ? (Icons.Sparkles, "Waiting for matching names", "When a mic and a console input share a name, like “Wes”, Relay links them by itself. Match by Name links the ones it already knows.")
            : (Icons.Sparkles, "No mics linked yet", "Match by Name pairs mics with inputs of the same name; Add Mic pairs one by hand.");
        var column = Ui.Column(6, Ui.Icon(icon, 20, Ui.Secondary), Ui.Text(title, 13, 500), Ui.Wrapped(detail));
        ((TextBlock)column.Children[2]).TextAlignment = TextAlignment.Center;
        foreach (var child in column.Children) child.HorizontalAlignment = HorizontalAlignment.Center;
        column.Margin = new(0, 8);
        return column;
    }

    // What an input shows

    /// <param name="IsPreview">Relay hasn't sent this name.</param>
    private sealed record StripLook(string Text, BatteryLevel Level, bool IsPreview)
    {
        public Border Draw()
        {
            var row = Ui.Row(5);
            if (Level.Amount is { } amount)
                row.Children.Add(Ui.Icon(amount >= 63 ? Icons.BatteryFull : amount >= 13 ? Icons.BatteryLow : Icons.Battery, 14, amount >= 50 ? Ui.Green : amount >= 25 ? Brushes.Yellow : Ui.Red));
            var text = Ui.Text(Text, 12, 500, Brushes.White);
            text.FontFamily = new("Consolas, Menlo, DejaVu Sans Mono, monospace");
            row.Children.Add(text);
            var strip = new Border { Child = row, Padding = new(7, 3), CornerRadius = new(5), Background = new SolidColorBrush(Colors.Black, 0.82), BorderBrush = Ui.White(0.08), BorderThickness = new(1) };
            ToolTip.SetTip(strip, Level == default ? "No battery reading: the pack is off, out of range, or the receiver isn’t connected. The input keeps its plain name."
                : IsPreview ? "What this input will show." : "What this input shows on the console now.");
            AutomationProperties.SetName(strip, IsPreview ? $"Preview: {Text}" : $"Console shows {Text}");
            return strip;
        }
    }

    private StripLook Strip(BatteryMapping mapping, BatteryNameSettings settings, int length)
    {
        if (settings.IsEnabled && mapping.LastSent is { } sent) return new(sent, BatteryNameFormat.LevelIn(sent) ?? default, false);
        var level = gear.Connections.Device(mapping.ShureId) is { Kind: DeviceProfile.Shure } receiver ? batteries.Read(receiver, mapping.ShureChannel).Level : default;
        return new(BatteryNameFormat.Compose(mapping.BaseName, level, length), level, true);
    }

    private string MicName(BatteryMapping mapping) => $"{gear.Connections.Device(mapping.ShureId)?.Name ?? "Missing receiver"} CH {mapping.ShureChannel}";

    /// <summary>Another pack has the same name, so Relay may have picked the wrong one.</summary>
    private string? SharedNote(BatteryMapping mapping, IReadOnlyList<MicChannel> mics)
    {
        if (mics.FirstOrDefault(m => m.Key == (mapping.ShureId.ToUpperInvariant(), mapping.ShureChannel)) is not { } mine || BatteryNameMatcher.IsGeneric(mine.Name)) return null;
        string name = BatteryNameMatcher.Normalized(mine.Name);
        var twins = mics.Where(m => m.Key != mine.Key && BatteryNameMatcher.Normalized(m.Name) == name).ToList();
        return twins.Count == 0 || gear.Connections.Device(twins[0].DeviceId) is not { } receiver ? null
            : $"{receiver.Name} CH {twins[0].Channel}{(twins.Count > 1 ? $" and {twins.Count - 1} more" : "")} is also named “{BatteryNameFormat.Strip(mine.Name)}”. Pick the mic that feeds this input.";
    }

    // The inputs

    /// <summary>A tile stays the same button while its look changes, so its editor stays open.</summary>
    private void DrawTiles(IReadOnlyList<(BatteryMapping Mapping, StripLook Strip, string? Note, bool IsTwice)> rows, IReadOnlyDictionary<int, string> names, IReadOnlyList<MicChannel> mics, BatteryNameSettings settings)
    {
        foreach (string gone in byMapping.Keys.Except(rows.Select(r => r.Mapping.Id)).ToList()) byMapping.Remove(gone);
        foreach (var (mapping, strip, note, isTwice) in rows)
        {
            if (!byMapping.TryGetValue(mapping.Id, out var tile))
            {
                string id = mapping.Id;
                var flyout = new Flyout { Placement = PlacementMode.Bottom };
                var button = Ui.Button(new Panel(), () => Open(id), null, 9);
                (button.Width, button.Margin, button.Padding, button.HorizontalContentAlignment) = (150, new(0, 0, 8, 8), new(6), HorizontalAlignment.Stretch);
                flyout.Closed += (_, _) =>
                {
                    if (editing == id) editing = null;
                };
                byMapping[id] = tile = (button, flyout);
            }
            bool needsLook = isTwice || mapping.BaseName.Length == 0 || note is not null;
            var mic = Ui.Text(MicName(mapping), 10, 400, Ui.Tertiary);
            (mic.TextTrimming, mic.MaxWidth) = (TextTrimming.CharacterEllipsis, 95);
            var line = Ui.Row(4, Ui.Text($"{mapping.Input}", 10, 600, Ui.Secondary), mic);
            tile.Button.Content = Ui.Column(3, needsLook ? Ui.Split(line, Ui.Icon(Icons.Warning, 11, Orange)) : line, strip.Draw());
            (tile.Button.Background, tile.Button.BorderBrush, tile.Button.BorderThickness) = (Ui.White(editing == mapping.Id ? 0.14 : 0.07), needsLook ? Orange : Ui.Clear, new(1));
            ToolTip.SetTip(tile.Button, $"Input {mapping.Input} follows {MicName(mapping)}. Click to change it.");
            AutomationProperties.SetName(tile.Button, $"Input {mapping.Input}, {mapping.BaseName}, from {MicName(mapping)}{(needsLook ? ", needs checking" : "")}");
            if (editing != mapping.Id) continue;
            string key = $"{mapping}{strip}{note}{isTwice}{settings.IsEnabled}{string.Join('|', names)}{string.Join('|', mics.Select(m => m.Name))}{settings.Fingerprint}";
            if (key == drawnEditor) continue;
            drawnEditor = key;
            tile.Editor.Content = Editor(mapping, strip, note, isTwice, names, mics, settings);
        }
        var order = rows.Select(r => (Control)byMapping[r.Mapping.Id].Button).ToList();
        if (tiles.Children.SequenceEqual(order)) return;
        string? kept = editing;
        tiles.Children.Clear();
        tiles.Children.AddRange(order);
        // Moving to another input moves its tile, which closes the editor.
        if (kept is not null) Dispatcher.UIThread.Post(() => Open(kept));
    }

    private void Open(string id)
    {
        if (!byMapping.TryGetValue(id, out var tile) || !tile.Button.IsAttachedToVisualTree()) return;
        (editing, drawnEditor, drawn) = (id, null, null);
        Draw();
        tile.Editor.ShowAt(tile.Button);
    }

    private StackPanel Editor(BatteryMapping mapping, StripLook strip, string? note, bool isTwice, IReadOnlyDictionary<int, string> names, IReadOnlyList<MicChannel> mics, BatteryNameSettings settings)
    {
        void Change(Func<BatteryMapping, BatteryMapping> change) => Edit(s => s.Changing(mapping.Id, change));
        var picked = (mapping.ShureId.ToUpperInvariant(), mapping.ShureChannel);
        var micChoices = mics.Select(m => (m.Key, Label: MicLabel(m, settings.Mappings.Where(o => o.Id != mapping.Id && (o.ShureId.ToUpperInvariant(), o.ShureChannel) == m.Key)))).ToList();
        if (micChoices.All(m => m.Key != picked)) micChoices.Insert(0, (picked, gear.Connections.Device(mapping.ShureId) is { IsIem: true } iem ? $"{iem.Name} CH {mapping.ShureChannel} (in-ear, no battery)" : "Missing receiver"));
        var mic = Ui.Choice("Shure mic", micChoices, picked, key => Change(m => m with { ShureId = key.Item1, ShureChannel = key.Item2, ByName = false }));
        mic.Width = 210;

        int most = new[] { ConsoleInputs(), names.Keys.DefaultIfEmpty(0).Max(), settings.Mappings.Max(m => m.Input) }.Max();
        var input = Ui.Choice("Console input", [.. Enumerable.Range(1, most).Select(n => (n, names.TryGetValue(n, out string? known) ? $"{n} · {known}" : $"Input {n}"))], mapping.Input,
            n => Change(m => m with { Input = n, BaseName = BatteryNameFormat.Strip(names.GetValueOrDefault(n) ?? ""), LastSent = null, ByName = false }));
        input.Width = 140;
        var remove = Ui.Glyph(Icons.MinusCircle, $"Remove input {mapping.Input}", () => Remove(mapping), Ui.Red, 15);

        string typed = mapping.BaseName;
        var name = Ui.Field("Name on console", mapping.BaseName, v => typed = v, "Name on console");
        name.Width = 150;
        void Save()
        {
            string own = BatteryNameFormat.Strip(typed);
            if (own != mapping.BaseName) Change(m => m with { BaseName = own });
        }
        name.LostFocus += (_, _) => Save();
        name.KeyDown += (_, e) =>
        {
            if (e.Key == Avalonia.Input.Key.Enter) Save();
        };
        Control beside;
        if (isTwice) beside = Alert($"Input {mapping.Input} is listed twice; this row is ignored.");
        else if (mapping.BaseName.Length == 0) beside = Alert("Type the name the console shows.");
        else
        {
            var row = Ui.Row(6, strip.Draw(), Ui.Text(strip.IsPreview ? "preview" : "on the console", 10, 400, Ui.Tertiary));
            if (mapping.ByName && note is null) row.Children.Add(Ui.Row(4, Ui.Icon(Icons.Sparkles, 11, Ui.Secondary), Ui.Text("Linked by name", 11, 400, Ui.Secondary)));
            beside = row;
        }
        var column = Ui.Column(8, Ui.Row(8, mic, Ui.Icon(Icons.ArrowRight, 13, Ui.Secondary), input, remove), Ui.Row(8, name, beside));
        if (note is not null && !isTwice) column.Children.Add(Alert(note));
        column.MaxWidth = 460;
        return column;
    }

    private int ConsoleInputs() => Console?.Model?.Id switch { "Behringer_X32" or "Midas_M32" => 32, "Behringer_Wing" => 40, "AH_Avantis" => 96, "DiGiCo" => 256, _ => 128 };

    private string MicLabel(MicChannel mic, IEnumerable<BatteryMapping> others)
    {
        string label = gear.Connections.Device(mic.DeviceId) is { } receiver ? (mic.Name.Length > 0 ? $"{mic.Name} — " : "") + $"{receiver.Name} — CH {mic.Channel}" : "Missing receiver";
        var inputs = others.Select(o => o.Input).Order().ToList();
        return inputs.Count == 0 ? label : $"{label} (on input {string.Join(", ", inputs)})";
    }

    private void Remove(BatteryMapping mapping)
    {
        var settings = Settings;
        removed = (mapping, settings.Mappings.FindIndex(m => m.Id == mapping.Id), settings.Removed.Contains(mapping.PairKey), DateTime.UtcNow.AddSeconds(8));
        byMapping[mapping.Id].Editor.Hide();
        editing = null;
        Edit(s => s.Without(mapping.Id));
    }

    private void Undo()
    {
        if (removed is not { } gone) return;
        removed = null;
        Edit(s => s.Restoring(gone.Mapping, gone.Index, !gone.WasRemembered));
    }

    private void FillMics(MenuFlyout menu)
    {
        var used = Settings.Mappings.Select(m => (m.ShureId.ToUpperInvariant(), m.ShureChannel)).ToHashSet();
        foreach (var mic in batteries.Mics().Where(m => !used.Contains(m.Key)))
        {
            var item = new MenuItem { Header = new TextBlock { Text = MicLabel(mic, []) } };
            item.Click += (_, _) => Add(mic);
            menu.Items.Add(item);
        }
        if (menu.Items.Count == 0) menu.Items.Add(new MenuItem { Header = "Every mic is linked", IsEnabled = false });
    }

    private void Add(MicChannel mic)
    {
        if (Console is not { } console) return;
        var names = batteries.Names.ConsoleNames(console);
        int input = BatteryNameMatcher.BestInput(mic, names, Settings.Mappings);
        var added = new BatteryMapping(Json.NewId(), input, mic.DeviceId, mic.Channel, BatteryNameFormat.Strip(names.GetValueOrDefault(input) ?? ""));
        Edit(s => s with { Mappings = s.Mappings.Add(added) });
        // So the input can be checked or changed.
        Dispatcher.UIThread.Post(() => Open(added.Id));
    }

    private void Match()
    {
        if (Console is not { } console) return;
        var names = batteries.Names.ConsoleNames(console);
        var report = BatteryNameMatcher.Match(names, batteries.Mics(), Settings.Mappings, guesses: true);
        static string Quoted(IReadOnlyList<string> list) => BatteryNames.List([.. list.Select(n => $"“{n}”")]);
        string detail = string.Join(' ', new[]
        {
            report.GuessedMics.Count == 0 ? null : $"More than one pack is named {Quoted(report.GuessedMics)}. Relay picked one for each; check the inputs marked in orange.",
            report.SharedInputs.Count == 0 ? null : $"More than one input is named {Quoted(report.SharedInputs)}, so those mics weren’t linked. Add them with Add Mic.",
        }.OfType<string>());
        isMatched = report.Mappings.Count > 0;
        result = (isMatched ? $"Linked {Count(report.Mappings.Count, "mic")}" : names.Count == 0 ? "Read the console’s channel names first." : "Everything with a matching name is linked.",
            detail.Length == 0 ? null : detail, DateTime.UtcNow.AddSeconds(detail.Length == 0 ? 4 : 12));
        Edit(s => s.Adding(report.Mappings));
    }

    // Options

    private StackPanel Options(BatteryNameSettings settings, int length, (int Length, string Source) limit)
    {
        static string Interval(double s) => s < 60 ? $"{s.ToString("0", CultureInfo.InvariantCulture)} s" : $"{(s / 60).ToString("0", CultureInfo.InvariantCulture)} min";
        var heading = Ui.Row(8, Ui.Icon(showsOptions ? Icons.ChevronDown : Icons.ChevronRight, 12), Ui.Text("Options", 13, 500));
        if (!showsOptions) heading.Children.Add(Ui.Text($"Every {settings.Step}% · at most every {Interval(settings.Interval)} · {length} characters", 11, 400, Ui.Secondary));
        var toggle = Ui.Button(heading, () =>
        {
            showsOptions = !showsOptions;
            Draw();
        });
        AutomationProperties.SetName(toggle, "Options");
        toggle.HorizontalAlignment = HorizontalAlignment.Left;
        var column = Ui.Column(8, toggle);
        if (!showsOptions) return column;
        const string link = "Link mics to inputs with the same name automatically";
        column.Children.Add(Ui.Setting(link, Ui.Switch(link, settings.LinksByName, on => Edit(s => s with { LinksByName = on }))));
        column.Children.Add(Ui.Setting("Rename when the level moves", Ui.Choice("Rename when the level moves", [.. BatteryNameSettings.Steps.Append(settings.Step).Distinct().Order().Select(s => (s, $"{s}%"))], settings.Step, step => Edit(s => s with { Step = step }))));
        column.Children.Add(Ui.Setting("At most once per input every", Ui.Choice("At most once per input every", [.. BatteryNameSettings.Intervals.Append(settings.Interval).Distinct().Order().Select(s => (s, Interval(s)))], settings.Interval, every => Edit(s => s with { Interval = every }))));
        var lengths = Ui.Row(8, Ui.Choice("Name length", [.. Enumerable.Range(4, 29).Append(length).Distinct().Order().Select(n => (n, $"{n} characters"))], length, n => Edit(s => s with { Length = n == limit.Length ? null : n })));
        if (settings.Length is not null) lengths.Children.Insert(0, Ui.Plain("Reset", () => Edit(s => s with { Length = null })));
        column.Children.Add(Ui.Setting("Name length", lengths));
        column.Children.Add(Ui.Wrapped($"{limit.Source} Relay cuts the name, never the level, to fit. AA packs only report bars, so they show “3/5”.", 11));
        column.Children.Add(Ui.Wrapped("Paired Relay computers share this setup; the one running automations does the renaming.", 11));
        return column;
    }
}
