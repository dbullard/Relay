using System.Globalization;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Input.Platform;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Speech;

namespace Relay.Desktop;

/// <summary>What was said, as it's said: a line for each sentence or breath, with who and when.</summary>
public sealed class TranscriptionView : GearView
{
    /// <summary>The tile lists this many lines at most. Copy and Export have them all.</summary>
    private const int MostShown = 400;

    private readonly TranscriptionSettings settings;
    private readonly ModuleModel module;
    private readonly TileText text;
    private readonly StackPanel list = OnBlack.Column(6);
    private readonly ScrollViewer scroll;
    private readonly Button latest;
    private readonly TextBlock level = OnBlack.Text("", 11, 400, OnBlack.White(0.72));
    private readonly List<(TranscriptLine Line, Control Row, TextBlock Time)> rows = [];
    private IReadOnlyList<(string Phrase, bool WholeWord)> underlined = [];
    private int version = -1;
    private DateTimeOffset? clearedAt;
    private long minute;
    private bool follows = true, moving;

    public TranscriptionView(ModuleModel module, TileModel tile, ModuleContext context) : base(context)
    {
        (this.module, settings, text) = (module, TranscriptionSettings.From(module), new(tile, usualWeight: 400));
        list.Margin = new(0, 6);
        scroll = new() { Content = list, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        AutomationProperties.SetName(scroll, "Transcript");
        latest = OnBlack.Button(OnBlack.Row(5, OnBlack.Icon(Icons.Latest, 12), OnBlack.Text("Jump to latest", 12)), Follow, null, 99, new SolidColorBrush(Colors.Black, 0.75));
        (latest.Padding, latest.HorizontalAlignment, latest.VerticalAlignment, latest.Margin, latest.IsVisible) = (new(10, 6), HorizontalAlignment.Right, VerticalAlignment.Bottom, new(6), false);
        scroll.ScrollChanged += (_, e) =>
        {
            // New lines move the end away. Only the person moving stops the tile from following.
            if (e.ExtentDelta.Y != 0 || e.ViewportDelta.Y != 0) { if (follows) scroll.ScrollToEnd(); }
            else if (!moving && e.OffsetDelta.Y != 0) follows = scroll.Offset.Y >= scroll.Extent.Height - scroll.Viewport.Height - 24;
            latest.IsVisible = !follows && rows.Count > 0;
        };
    }

    private Transcription Tile => Context.Transcripts[module.Id];
    private double Small => Math.Max(12, Math.Clamp(text.Size, 10, 96) * 0.56);
    private bool Listens => settings.Wanted(Context.IsLive).Any();
    private bool ShowsUndo => clearedAt is { } at && Tile.Transcript.CanUndoClear && Gear.Network.Now() - at < TimeSpan.FromSeconds(10);

    protected override IDisposable? Hold() => null;
    protected override object Shown() => (Tile.State, Tile.Problem, Listens, Context.IsLive, ShowsUndo, Gear.Speech.Progress?.Model);

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        Context.Tick += Update;
        Update();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        Context.Tick -= Update;
        base.OnDetachedFromVisualTree(e);
    }

    private void Follow()
    {
        (follows, moving) = (true, true);
        scroll.ScrollToEnd();
        moving = false;
        latest.IsVisible = false;
    }

    // Lines

    private int Most => settings.Limits is { IsOn: true, Lines: > MostShown } limits ? limits.Lines : MostShown;

    /// <summary>Draws only the lines that changed: words come in several times a second, and a transcript gets long.</summary>
    private void Update()
    {
        if (settings.ShowsDiagnostics) level.Text = Tile.State == TranscriptionState.Listening ? $"Input level: {(Tile.Level * 100).ToString("0", CultureInfo.InvariantCulture)}%" : "";
        var words = Context.Automations.Runtime.WordsHeard(module.Id);
        if (!words.SequenceEqual(underlined)) (underlined, version) = (words, -1);
        if (version != Tile.Transcript.Version)
        {
            if (version == -1) rows.Clear();
            version = Tile.Transcript.Version;
            var lines = Tile.Transcript.Lines;
            int skipped = Math.Max(0, lines.Count - Most), gone = 0;
            string? first = skipped < lines.Count ? lines[skipped].Id : null;
            while (gone < rows.Count && rows[gone].Line.Id != first) gone++;
            rows.RemoveRange(0, gone);
            if (rows.Count == 0) list.Children.Clear();
            else list.Children.RemoveRange(0, gone);
            for (int i = skipped; i < lines.Count; i++)
            {
                int at = i - skipped;
                if (at < rows.Count && rows[at].Line == lines[i]) continue;
                var row = Row(lines[i]);
                if (at < rows.Count) (rows[at], list.Children[at]) = (row, row.Row);
                else
                {
                    rows.Add(row);
                    list.Children.Add(row.Row);
                }
            }
            latest.IsVisible = !follows && rows.Count > 0;
        }
        long now = Gear.Network.Now().ToUnixTimeSeconds();
        if (!settings.RelativeTimes || now == minute) return;
        minute = now;
        foreach (var (line, _, time) in rows) time.Text = Time(line);
    }

    private string Time(TranscriptLine line)
    {
        if (!settings.RelativeTimes) return line.At.ToLocalTime().ToString("t", CultureInfo.CurrentCulture);
        var ago = Gear.Network.Now() - line.At;
        static string Count(int n, string unit) => $"{n} {unit}{(n == 1 ? "" : "s")} ago";
        return ago.TotalSeconds < 1 ? "now" : ago.TotalMinutes < 1 ? Count((int)ago.TotalSeconds, "second") : ago.TotalHours < 1 ? Count((int)ago.TotalMinutes, "minute") : Count((int)ago.TotalHours, "hour");
    }

    private (TranscriptLine Line, Control Row, TextBlock Time) Row(TranscriptLine line)
    {
        var color = settings.Sources.FirstOrDefault(s => Json.SameId(s.Id, line.SourceId))?.Color ?? RelayColor.White;
        var brush = color.ToBrush();
        var head = OnBlack.Row(6);
        if (line.Source.Length > 0) head.Children.Add(OnBlack.Text(line.Source, Small, 600, brush));
        var time = OnBlack.Text(Time(line), Small, 500, OnBlack.White(0.55));
        head.Children.Add(time);
        if (!line.IsFinal) head.Children.Add(OnBlack.Text("In progress", Small * 0.92, 500, OnBlack.Secondary));

        double Mix(double words, double source) => words * 0.9 + source * 0.1;
        var words = OnBlack.Wrapped("", Math.Clamp(text.Size, 10, 96), new RelayColor(Mix(text.Color.Red, color.Red), Mix(text.Color.Green, color.Green), Mix(text.Color.Blue, color.Blue), text.Color.Alpha).ToBrush());
        words.FontWeight = (FontWeight)text.Weight;
        string shown = text.Caps(line.Text);
        var marks = underlined.SelectMany(u => TranscriptPhrase.Find(shown, u.Phrase, u.WholeWord)).OrderBy(m => m.Start).ToList();
        if (marks.Count == 0) words.Text = shown;
        else
        {
            int at = 0;
            foreach (var (start, length) in marks)
            {
                if (start < at) continue;
                if (start > at) words.Inlines!.Add(new Run(shown[at..start]));
                words.Inlines!.Add(new Run(shown.Substring(start, length)) { TextDecorations = TextDecorations.Underline });
                at = start + length;
            }
            if (at < shown.Length) words.Inlines!.Add(new Run(shown[at..]));
        }
        var mark = new Panel
        {
            Width = 14, Height = 14, VerticalAlignment = VerticalAlignment.Top, Margin = new(0, Small + 7, 10, 0),
            Children = { new Ellipse { Fill = color.Faded(0.18).ToBrush(), Stroke = color.Faded(0.82).ToBrush(), StrokeThickness = 1.5 }, new Ellipse { Width = 5, Height = 5, Fill = brush } },
        };
        DockPanel.SetDock(mark, Dock.Left);
        return (line, new DockPanel { Children = { mark, OnBlack.Column(2, head, words) } }, time);
    }

    // The rest

    protected override Control Draw()
    {
        foreach (Control kept in (Control[])[scroll, latest, level]) (kept.Parent as Panel)?.Children.Remove(kept);
        var header = Header();
        DockPanel.SetDock(header, Dock.Top);
        var body = new Panel { Children = { scroll, latest } };
        var tile = new DockPanel { Margin = new(10), Children = { header, body } };
        if (settings.IsEnabled) return tile;
        (tile.Opacity, tile.IsHitTestVisible) = (0.45, false);
        return new Panel
        {
            Children =
            {
                tile, new Border { Background = new SolidColorBrush(Colors.Black, 0.35), CornerRadius = new(12) },
                new Border
                {
                    Child = OnBlack.Text("Disabled", 12, 400, OnBlack.White(0.72)), Padding = new(10, 4), CornerRadius = new(99), Background = OnBlack.White(0.08), HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                },
            },
        };
    }

    private Grid Header()
    {
        double size = Math.Clamp(text.Size, 10, 96), small = Math.Max(10, size * 0.56);
        var column = OnBlack.Column(8, text.Line(settings.Label, size, text.Weight));
        var names = settings.Sources.Any(s => s.IsEnabled) ? settings.Sources.Where(s => s.IsEnabled) : settings.Sources;
        var inputs = Gear.Connections.TranscriptionInputs;
        var sources = OnBlack.Text(string.Join(" • ", names.Select(s => s.Name(inputs)).Where(n => n.Length > 0)), small, 500, OnBlack.White(0.72));
        (sources.TextTrimming, sources.VerticalAlignment) = (TextTrimming.CharacterEllipsis, VerticalAlignment.Center);
        var badge = Badge(small);
        DockPanel.SetDock(badge, Dock.Left);
        column.Children.Add(new DockPanel { HorizontalSpacing = 8, Children = { badge, sources } });
        if (ShowsUndo)
            column.Children.Add(OnBlack.Row(8, OnBlack.Icon(Icons.Trash, small, OnBlack.White(0.72)), OnBlack.Text("Transcript cleared", small, 500, OnBlack.White(0.72)), OnBlack.Plain("Undo", Undo)));
        if (Tile.State == TranscriptionState.NoModel)
        {
            bool loading = Gear.Speech.Progress is not null;
            column.Children.Add(OnBlack.Wrapped(loading ? "Downloading the speech model…" : "Relay needs to download a speech model once.", 12, Brushes.Orange));
            var open = OnBlack.Plain(loading ? "Show Download" : "Get Speech Model…", () => Context.OpenSettings(ModuleCards.TranscriptionPage));
            open.HorizontalAlignment = HorizontalAlignment.Left;
            column.Children.Add(open);
        }
        if (Tile.Problem is { } problem) column.Children.Add(OnBlack.Wrapped(problem, 12, Brushes.Orange));
        if (settings.ShowsDiagnostics) column.Children.Add(level);
        return OnBlack.Split(column, Actions());
    }

    private Border Badge(double size)
    {
        var (word, color) = !Listens ? (Context.IsLive || !settings.IsEnabled ? "Idle" : "Live Mode Off", OnBlack.White(0.58)) : Tile.State switch
        {
            TranscriptionState.Listening => ("Listening", OnBlack.Green), TranscriptionState.Loading => ("Starting…", OnBlack.White(0.58)), TranscriptionState.NoModel => ("Needs a speech model", Brushes.Orange),
            TranscriptionState.Failed => ("Error", OnBlack.Red), _ => ("Idle", OnBlack.White(0.58)),
        };
        var tint = ((ISolidColorBrush)color).Color;
        return new()
        {
            Child = OnBlack.Row(6, new Ellipse { Width = 7, Height = 7, Fill = color, VerticalAlignment = VerticalAlignment.Center }, OnBlack.Text(word, size, 600, color)), Padding = new(9, 4), CornerRadius = new(99),
            Background = new SolidColorBrush(tint, 0.13), BorderBrush = new SolidColorBrush(tint, 0.24), BorderThickness = new(1),
        };
    }

    private Button Actions()
    {
        var menu = new MenuFlyout { Placement = PlacementMode.BottomEdgeAlignedRight };
        // Filled when it opens, so it shows what's true then.
        menu.Opening += (_, _) =>
        {
            menu.Items.Clear();
            var o = module.Settings;
            bool times = o.Bool("includeTimestampsInExport") ?? true, names = o.Bool("includeSourceNamesInExport") ?? true;
            Add("Export Transcript (.txt)", () => _ = Context.SaveText("Export Transcript", $"transcript-{Gear.Network.Now().ToLocalTime().ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)}.txt", Tile.Transcript.Export(times, names)));
            Add("Copy Transcript", () => { if (TopLevel.GetTopLevel(this)?.Clipboard is { } clipboard) _ = clipboard.SetTextAsync(Tile.Transcript.Export(times, names)); });
            Add("Include Timestamps", () => Context.Automations.Session.Edit("Change Live Transcription Settings", () => o["includeTimestampsInExport"] = !times), times);
            Add("Include Source Names", () => Context.Automations.Session.Edit("Change Live Transcription Settings", () => o["includeSourceNamesInExport"] = !names), names);
            menu.Items.Add(new Separator());
            if (Tile.Transcript.CanUndoClear) Add("Undo Clear", Undo);
            Add("Clear Transcript", () =>
            {
                Tile.Transcript.Clear();
                clearedAt = Gear.Network.Now();
                Refreshed();
            });
        };
        var button = OnBlack.Glyph(Icons.More, "Transcript actions", () => { }, OnBlack.Primary, 16);
        (button.Flyout, button.VerticalAlignment) = (menu, VerticalAlignment.Top);
        return button;

        void Add(string title, Action action, bool? isOn = null)
        {
            var item = new MenuItem { Header = title };
            if (isOn is { } on) (item.ToggleType, item.IsChecked) = (MenuItemToggleType.CheckBox, on);
            item.Click += (_, _) => action();
            menu.Items.Add(item);
        }
    }

    private void Undo()
    {
        Tile.Transcript.UndoClear();
        clearedAt = null;
        Refreshed();
    }

    private void Refreshed()
    {
        Update();
        Redraw();
    }
}
