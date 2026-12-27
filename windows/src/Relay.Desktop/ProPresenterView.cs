using System.Globalization;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>What ProPresenter has on screen: slides, timers, the video countdown or a message. It only watches, and only in Live Mode.</summary>
public sealed class ProPresenterView : GearView
{
    private const double FlashSeconds = 0.6;
    private static readonly RelayColor Gray = new(0.18, 0.18, 0.18), Blue = new(0.04, 0.52, 1);
    private readonly ProPresenterSettings settings;
    private readonly TileText text;
    private ProPresenterProfile? profile;
    private ProPresenterMonitor.Key key;
    private Shared<ProPresenterMonitor.Key, ProPresenterMonitor>.Lease? lease;
    private bool? reachable;
    private (byte[]? Data, Bitmap? Image) picture, nextPicture;

    public ProPresenterView(ModuleModel module, TileModel tile, ModuleContext context) : base(context) =>
        (settings, text) = (ProPresenterSettings.From(module), new(tile));

    protected override IDisposable? Hold()
    {
        lease = null;
        profile = Gear.Connections.ProPresenterFor(settings.ProfileId);
        if (profile is null) return null;
        key = new(profile.Endpoint, Gear.Connections.Secret(profile.Id), profile.Transport, settings.Feed, settings.Interval ?? Gear.ProPresenterInterval);
        if (Context.IsLive) return lease = Gear.ProPresenter.Hold(key);
        Probe(key);
        return null;
    }

    /// <summary>While editing it only checks that ProPresenter is there.</summary>
    private async void Probe(ProPresenterMonitor.Key asked)
    {
        reachable = null;
        bool answered;
        try
        {
            await new ProPresenterClient(asked.Endpoint, asked.Password, asked.Transport, Gear.Network).Get("/v1/status/slide", default);
            answered = true;
        }
        catch (GearException) { answered = false; }
        if (asked == key) reachable = answered;
    }

    private ProPresenterState? State
    {
        get
        {
            if (lease?.Value is not { } monitor) return Gear.Paused.GetValueOrDefault(key);
            if (monitor.SucceededAt is not null) Gear.Paused[key] = monitor.State;
            return monitor.State;
        }
    }

    private bool Connected => lease?.Value is { SucceededAt: not null, Error: null };

    /// <summary>The badge's word and age, or null when what's shown is current.</summary>
    private (string Word, bool Offline, TimeSpan Age)? Old
    {
        get
        {
            if (lease?.Value is not { SucceededAt: { } at } monitor) return null;
            var age = Gear.Network.Now() - at;
            return monitor.Error is not null ? ("Offline", true, age) : age > monitor.StaleAfter ? ("No new data", false, age) : null;
        }
    }

    private bool FlashIsOn
    {
        get
        {
            if (settings.Mode != "stageMessage" || !settings.Flashes || lease?.Value.MessageAt is not { } at) return false;
            int step = (int)(Math.Max(0, (Gear.Network.Now() - at).TotalSeconds) / FlashSeconds);
            return step % 2 == 0 && (settings.FlashesOn || step < settings.FlashCount * 2);
        }
    }

    protected override object Shown() =>
        (State, lease?.Value.Error, Connected, reachable, Old is { } old ? (old.Word, Ago(old.Age)) : default, FlashIsOn, Context.IsLive);

    protected override Control Draw()
    {
        var column = OnBlack.Column(10, Header());
        if (profile is null)
            column.Children.Add(Card("Not set up", "Add a ProPresenter connection in Settings, then choose it in this tile's settings.", 0.65, 400, 4));
        else if (Context.IsLive || State is not null)
        {
            var content = Content();
            if (Old is not null) content.Opacity = 0.5;
            column.Children.Add(content);
            if (!Context.IsLive)
            {
                var paused = new Border
                {
                    Child = OnBlack.Row(6, OnBlack.Icon(Icons.PauseCircle, 11, OnBlack.Secondary), OnBlack.Text("Updates paused · Enable live mode", 10, 400, OnBlack.Secondary)),
                    Background = OnBlack.Fill, CornerRadius = new(99), Padding = new(8, 4), HorizontalAlignment = HorizontalAlignment.Center,
                };
                column.Children.Add(paused);
            }
        }
        else
        {
            var (icon, color, word) = Probed;
            var row = OnBlack.Row(8, OnBlack.Icon(icon, text.Size * 0.7, color), OnBlack.Text(word, text.Size * 0.7, 400, color));
            row.Margin = new(0, 4, 0, 0);
            column.Children.Add(row);
        }
        return new Border { Padding = new(10), ClipToBounds = true, Child = column };
    }

    private (string, IBrush, string) Probed => reachable switch
    {
        null => (Icons.DashedCircle, Brushes.Yellow, "Checking…"),
        true => (Icons.CheckCircle, Brushes.LimeGreen, "Connected"),
        false => (Icons.CrossCircle, OnBlack.Red, "Unreachable"),
    };

    private Grid Header()
    {
        // The shape says the state as well as the color.
        var (icon, color, word) = profile is null ? (Icons.Help, text.Secondary, "Not set up")
            : !Context.IsLive ? State is not null ? (Icons.PauseCircle, text.Secondary, "Paused") : Probed
            : Connected ? (Icons.CheckCircle, Brushes.LimeGreen, "Connected")
            : lease?.Value.Error is null ? (Icons.DashedCircle, Brushes.Yellow, "Connecting") : (Icons.Warning, OnBlack.Red, "Offline");
        var mark = OnBlack.Icon(icon, text.Size * 0.9, color);
        AutomationProperties.SetName(mark, $"ProPresenter connection: {word}");

        var names = OnBlack.Column(2, text.Line(profile is null ? "ProPresenter" : profile.Name, text.Size * 0.9, text.Weight));
        if (settings.ShowsPresentation && State?.Presentation is { } presentation) names.Children.Add(text.Line(presentation, text.Size * 0.65, 400, text.Secondary));
        if (settings.ShowsAddress && profile is not null) names.Children.Add(text.Digits(profile.Endpoint.ToString(), text.Size * 0.65, 400, text.Secondary));
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), ColumnSpacing = 10 };
        Control[] cells = Old is { } old ? [mark, names, StatusBadge(old.Word, old.Age, old.Offline, HeaderSize)] : [mark, names];
        for (int i = 0; i < cells.Length; i++)
        {
            Grid.SetColumn(cells[i], i);
            row.Children.Add(cells[i]);
        }
        if (cells.Length > 2 && lease?.Value.Error is { } reason) ToolTip.SetTip(cells[2], reason);
        return row;
    }

    private double HeaderSize => Math.Max(9, text.Size * 0.5);

    private StackPanel Content()
    {
        var state = State!;
        var column = OnBlack.Column(10);
        if (Context.IsLive && !Connected && lease?.Value.Error is var error && (error is not null || lease?.Value.SucceededAt is null))
        {
            column.Children.Add(Card(settings.Label, error ?? "Waiting for ProPresenter…", 0.7, 400, 3));
            return column;
        }
        if (!settings.IsSlides)
        {
            Other(column, state);
            return column;
        }

        bool nextOnly = settings.Mode == "slideNextOnly";
        int? shown = nextOnly ? state.NextSlide : state.Slide;
        column.Children.Add(Slide(settings.Label, state, shown, nextOnly, 0.85, text.Weight, 1.15));
        if (settings.Mode == "slideCurrentNext" && (settings.Content != "thumbnail" || state.NextPicture is not null)
            && (settings.Content == "notes" ? state.NextNotes : settings.Content == "text" ? state.NextText : "") is not null)
            column.Children.Add(Slide("Next", state, state.NextSlide, true, 0.75, 400, 0.85));
        return column;
    }

    private Border Slide(string title, ProPresenterState state, int? position, bool next, double scale, int weight, double lineScale)
    {
        var group = state.GroupOf(position);
        double header = HeaderSize;
        var left = OnBlack.Row(6, new Border
        {
            Child = OnBlack.Text(title, header, 600, Brushes.White), Background = Brushes.Black, CornerRadius = new(99), Padding = new(8, 4),
        });
        if (settings.ShowsGroup && group?.Name is { } name) left.Children.Add(OnBlack.Text(name, header, 600, Brushes.White));
        string number = settings.ShowsNumbers && position is { } p ? state.Total is { } total ? $"{p + 1}/{total}" : $"{p + 1}" : "";
        var bar = new Border
        {
            Child = OnBlack.Split(left, OnBlack.Text(number, header, 600, Brushes.White)), Padding = new(8, 4), CornerRadius = new(6),
            Background = (settings.ShowsGroupColor ? group?.Color ?? Blue : Gray).ToBrush(),
        };
        var column = OnBlack.Column(6, bar);
        if (settings.Content == "thumbnail")
        {
            var data = next ? state.NextPicture : state.Picture;
            ref var known = ref next ? ref nextPicture : ref picture;
            if (known.Data != data) known = (data, Gear.Decode(data));
            column.Children.Add(known.Image is { } image
                ? new Border { CornerRadius = new(8), ClipToBounds = true, Child = new Image { Source = image, Stretch = Stretch.Uniform } }
                : Body("Thumbnail unavailable", scale, weight, settings.Lines));
        }
        else
        {
            // ProPresenter doesn't say whether a slide holds a picture or video, so a slide with no words can't be called blank.
            string? words = settings.Content == "notes" ? next ? state.NextNotes : state.Notes : next ? state.NextText : state.Text;
            column.Children.Add(Body(string.IsNullOrEmpty(words) ? "[No Text]" : words, scale, weight, settings.Lines));
        }
        return Backed(column, text.Size * lineScale * settings.Lines + header + 36);
    }

    private void Other(StackPanel column, ProPresenterState state)
    {
        if (settings.Mode == "stageMessage")
        {
            column.Children.Add(Card(settings.Label, state.Message ?? "No data yet.", 0.85, text.Weight, settings.Lines, FlashIsOn && state.Message is not null));
            if (lease?.Value.MessageAt is { } at)
                column.Children.Add(text.Digits($"Last received: {at.ToLocalTime().ToString("h:mm:ss tt", CultureInfo.InvariantCulture)}", HeaderSize, 400, text.Secondary));
            return;
        }
        string words = settings.Mode == "timerVideoCountdown" ? state.Text ?? "No countdown selected"
            : state.Timers.FirstOrDefault(t => t.Id == settings.Timer) is { } one ? one.Line
            : state.Timers.Count > 0 ? string.Join('\n', state.Timers.Select(t => t.Line)) : "No timers available";
        column.Children.Add(Card(settings.Label, words, 1.05, text.Weight, 6));
    }

    private TextBlock Body(string words, double scale, int weight, int lines, bool flash = false)
    {
        var body = text.Digits(words.Replace("\r\n", "\n").Replace('\r', '\n').Trim(), text.Size * scale, weight, flash ? settings.FlashColor.ToBrush() : text.Primary);
        (body.TextWrapping, body.TextAlignment) = (TextWrapping.Wrap, ModuleViews.Alignment(text.Justify));
        // Six means as many as it takes.
        if (lines < 6) body.MaxLines = lines;
        if (flash) body.Effect = new DropShadowEffect { BlurRadius = 6, OffsetX = 0, OffsetY = 0, Color = settings.FlashColor.ToColor(), Opacity = 0.7 };
        return body;
    }

    private Border Card(string title, string words, double scale, int weight, int lines, bool flash = false) =>
        Backed(OnBlack.Column(6, text.Line(title, HeaderSize, 600, text.Secondary), Body(words, scale, weight, lines, flash)), 0);

    private static Border Backed(Control child, double height) => new() { Child = child, Padding = new(10), CornerRadius = new(12), Background = OnBlack.White(0.08), MinHeight = height };
}
