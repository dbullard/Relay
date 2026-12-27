using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core.Automation;

namespace Relay.Desktop;

/// <summary>One node in Automation View: its name, what it last did, its settings, and the dots links are drawn from.</summary>
public sealed class NodeCard : Panel
{
    public const double CardWidth = 420, OutputGap = 24, ButtonGap = 34;

    private static readonly IBrush NubFill = Ui.White(0.55), NubEdge = new SolidColorBrush(Colors.Black, 0.55).ToImmutable();
    public static readonly IBrush Orange = new SolidColorBrush(Color.FromRgb(0xFF, 0x9F, 0x0A)).ToImmutable(), Green = new SolidColorBrush(Color.FromRgb(0x30, 0xD1, 0x58)).ToImmutable(),
        Purple = new SolidColorBrush(Color.FromRgb(0xBF, 0x5A, 0xF2)).ToImmutable();

    private readonly AutomationView view;
    private readonly Border outline, plate;
    private readonly StackPanel body = Ui.Column(10), status = Ui.Column(6);
    private readonly Border full, brief;
    private readonly List<Action> live = [];

    public GraphNode Node { get; }
    public IReadOnlyList<(string Port, string Label)> Outputs { get; }

    /// <summary>A dot on the right side was pressed, to drag a link from it.</summary>
    public event Action<NodeCard, string, PointerPressedEventArgs>? OutputPressed;

    public NodeCard(AutomationView view, AutomationGraph graph, GraphNode node)
    {
        (this.view, Node, Width) = (view, node, CardWidth);
        ClipToBounds = false;
        Outputs = view.OutputsOf(graph, node);
        var accent = Accent(node.Kind.Category);
        string title = view.NameOf(graph, node);
        AutomationProperties.SetName(this, title + " node");
        // Tall enough for every output's dot.
        double gap = OutputSpacing;
        MinHeight = Math.Max(90, (Outputs.Count - 1) * gap + 48);

        plate = new Border
        {
            CornerRadius = new(14), BorderThickness = new(1), BorderBrush = Tint(accent, 0.35),
            Background = new SolidColorBrush(Blend(accent)).ToImmutable(),
        };
        outline = new Border { CornerRadius = new(14), BorderThickness = new(2), Margin = new(-1), IsHitTestVisible = false };

        full = new Border { Padding = new(14), Child = body };
        brief = new Border { Padding = new(14), IsVisible = false, VerticalAlignment = VerticalAlignment.Center };
        Children.AddRange([plate, full, brief, outline]);

        body.Children.Add(Header(graph, title, accent));
        body.Children.Add(status);
        var form = new NodeForm(view, graph, node, live);
        if (form.Build() is { } settings)
        {
            settings.IsEnabled = view.Session.CanEdit;
            body.Children.Add(Ui.Divider());
            body.Children.Add(settings);
        }
        if (node.Kind.Category == NodeCategory.Triggers && !graph.Downstream(node.Id).Any())
            body.Children.Add(Note(Icons.Warning, "This trigger isn't connected to anything, so firing it won't do anything. Connect it to an action or destination node.", Orange));
        brief.Child = Summary(graph, title, accent);
        AddNubs();
        RefreshLive();
    }

    public double OutputSpacing => Node.Kind.Key == NodeCatalog.Button ? ButtonGap : OutputGap;

    /// <summary>How far an output's dot is above or below the middle.</summary>
    public double OutputOffset(string port)
    {
        int index = Outputs.ToList().FindIndex(o => string.Equals(o.Port, port, StringComparison.OrdinalIgnoreCase));
        return (Math.Max(0, index) - (Outputs.Count - 1) / 2.0) * OutputSpacing;
    }

    public bool HasInput => LinkPolicy.SourcesFor(Node.Kind.Role).Count > 0 || !Node.Kind.OnWindows && Node.Kind.Category is NodeCategory.Actions or NodeCategory.Destinations;

    public static Color Accent(NodeCategory category) => category switch
    {
        NodeCategory.Triggers => Color.FromRgb(0xFF, 0x9F, 0x0A), NodeCategory.Actions => Color.FromRgb(0x30, 0xD1, 0x58),
        NodeCategory.Destinations => Color.FromRgb(0x0A, 0x84, 0xFF), NodeCategory.Utility => Color.FromRgb(0xBF, 0x5A, 0xF2), _ => Color.FromRgb(0x98, 0x98, 0x9D),
    };

    public static Border Preview() => new Border { Child = Ui.Text("PREVIEW", 9.5, 700, Ui.Secondary), Padding = new(7, 3), CornerRadius = new(6), Background = Ui.Fill, VerticalAlignment = VerticalAlignment.Center };

    public static string Badge(NodeCategory category) => category switch
    {
        NodeCategory.Triggers => "TRIGGER", NodeCategory.Actions => "ACTION", NodeCategory.Destinations => "DESTINATION", NodeCategory.Utility => "UTILITY",
        NodeCategory.Sources => "SOURCE", _ => "",
    };

    private static IBrush Tint(Color color, double opacity) => new SolidColorBrush(color, opacity).ToImmutable();

    /// <summary>The accent laid thinly over a dark card. Solid, so links pass behind it.</summary>
    private static Color Blend(Color accent)
    {
        static byte Mix(byte low, byte high) => (byte)(low + (high - low) * 0.09);
        return Color.FromRgb(Mix(0x17, accent.R), Mix(0x17, accent.G), Mix(0x19, accent.B));
    }

    // Header

    private StackPanel Header(AutomationGraph graph, string title, Color accent)
    {
        var name = Ui.Text(title, 15, 600);
        (name.TextTrimming, name.MaxWidth) = (TextTrimming.CharacterEllipsis, 210);
        var badge = new Border
        {
            Child = Ui.Text(Badge(Node.Kind.Category), 9.5, 700, new SolidColorBrush(accent)), Padding = new(7, 3), CornerRadius = new(6), Background = Tint(accent, 0.18),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var left = Ui.Row(9, Ui.Icon(NodeIcons.Node(Node.Kind.Icon), 17, new SolidColorBrush(accent)), name, badge);
        if (Node.Kind.Preview) left.Children.Add(Preview());
        Control right = new Panel();
        var (act, word) = Node.Kind.Category switch
        {
            _ when !Node.Kind.OnWindows => (null, ""),
            NodeCategory.Actions or NodeCategory.Destinations => (() => view.Run(Node, title), "Run"),
            NodeCategory.Utility when Node.Kind.Key != "utility.variable" => ((Action?)(() => view.Test(Node, title)), "Test"),
            _ => (null, ""),
        };
        if (act is not null)
        {
            var run = Ui.Button(Ui.Row(5, Ui.Icon(Icons.Play, 9, Brushes.White, true), Ui.Text(word, 12, 600, Brushes.White)), act, null, 7, Ui.Accent);
            AutomationProperties.SetName(run, $"{word} {title}");
            right = run;
        }
        var column = Ui.Column(5, Ui.Split(left, right));
        if (Node.Kind.Subtitle.Length > 0) column.Children.Add(Ui.Wrapped(Node.Kind.Subtitle, 11));
        if (view.TabOf(graph, Node) is { } tab) column.Children.Insert(0, Ui.Row(5, Ui.Icon(Icons.Grid, 10, Ui.Secondary), Ui.Text(tab, 10.5, 600, Ui.Secondary)));
        if (!Node.Kind.OnWindows)
            column.Children.Add(Note(Icons.Warning, "This node isn’t on Windows yet. Its settings and links are kept as they are for Relay for Mac.", Ui.Secondary));
        return column;
    }

    private Control Summary(AutomationGraph graph, string title, Color accent)
    {
        int links = graph.Links.Count(l => Relay.Core.Json.SameId(graph.FromNode(l), Node.Id) || Relay.Core.Json.SameId(graph.ToNode(l), Node.Id));
        var icon = new Border
        {
            Width = 44, Height = 44, CornerRadius = new(11), Background = Tint(accent, 0.25), Child = Ui.Icon(NodeIcons.Node(Node.Kind.Icon), 24, new SolidColorBrush(accent)),
        };
        var name = Ui.Text(title, 23, 700);
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        string category = Badge(Node.Kind.Category);
        var words = Ui.Column(3, name, Ui.Text(category.Length > 0 ? category[..1] + category[1..].ToLowerInvariant() : "", 15, 500, Ui.Secondary),
            Ui.Text(NodeForm.Brief(graph, Node) ?? (links == 0 ? "No linked items" : $"{links} linked connection{(links == 1 ? "" : "s")}"), 15, 400, Ui.Secondary));
        foreach (var line in words.Children.OfType<TextBlock>()) (line.MaxWidth, line.TextTrimming, line.HorizontalAlignment) = (320, TextTrimming.CharacterEllipsis, HorizontalAlignment.Left);
        words.VerticalAlignment = VerticalAlignment.Center;
        return Ui.Row(14, icon, words);
    }

    public static Control Note(string icon, string text, IBrush color)
    {
        var words = Ui.Wrapped(text, 11, color);
        var mark = Ui.Icon(icon, 12, color);
        mark.VerticalAlignment = VerticalAlignment.Top;
        Grid.SetColumn(words, 1);
        return new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*"), ColumnSpacing = 6, Children = { mark, words } };
    }

    // What changes while automations run

    /// <summary>Shows the latest status and counts, without touching a field someone is typing in.</summary>
    public void RefreshLive()
    {
        foreach (var update in live) update();
        status.Children.Clear();
        if (view.Runtime.Status(Node.Id) is { } now)
        {
            var (text, icon, color) = now.Run switch
            {
                NodeRun.Sending => ("Sending…", Icons.Refresh, Ui.Secondary), NodeRun.Sent => ("Sent", Icons.CheckCircle, Green),
                NodeRun.Failed => ("Failed", Icons.Warning, Ui.Red), _ => ("Not Sent", Icons.PauseCircle, Orange),
            };
            var detail = Ui.Wrapped(now.Detail, 11, now.Run == NodeRun.Failed ? Ui.Red : Ui.Secondary);
            var heading = Ui.Row(6, Ui.Icon(icon, 12, color), Ui.Text(text, 11.5, 600, color), Ui.Text(now.At.ToString("T"), 10.5, 400, Ui.Tertiary));
            status.Children.Add(now.Run == NodeRun.Failed ? Ui.Split(heading, Ui.Glyph(Icons.Close, "Dismiss", () => view.Runtime.Dismiss(Node.Id), size: 10)) : heading);
            if (now.Detail.Length > 0) status.Children.Add(detail);
        }
        status.IsVisible = status.Children.Count > 0;
    }

    /// <summary>When zoomed out, a card shows its name large and leaves its settings out.</summary>
    public void SetBrief(bool isBrief)
    {
        brief.IsVisible = isBrief;
        // Hidden but still measured, so a card never changes size and links stay where they are.
        (full.Opacity, full.IsHitTestVisible) = (isBrief ? 0 : 1, !isBrief);
    }

    public enum Look { Plain, Selected, Receiver, Refused, Faded }

    public void Show(Look look)
    {
        outline.BorderBrush = look switch
        {
            Look.Selected => Tint(Ui.AccentColor, 0.9), Look.Receiver => Ui.Accent, Look.Refused => Ui.Red, _ => null,
        };
        Opacity = look == Look.Faded ? 0.4 : 1;
    }

    // Dots

    private void AddNubs()
    {
        if (HasInput)
        {
            var input = Nub();
            (input.HorizontalAlignment, input.VerticalAlignment, input.Margin, input.IsHitTestVisible) = (HorizontalAlignment.Left, VerticalAlignment.Center, new(-5, 0, 0, 0), false);
            Children.Add(input);
        }
        foreach (var (port, label) in Outputs)
        {
            double offset = OutputOffset(port);
            string name = label.Length == 0 ? $"Drag to link from {view.NameOf(null, Node)}" : $"Drag to link from output {label}";
            // The dot is small, so what can be grabbed is larger.
            var grab = Ui.Label(new Border
            {
                Width = 24, Height = 24, Background = Brushes.Transparent, Child = Nub(), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center,
                Margin = new(0, 0, -12, 0), RenderTransform = new TranslateTransform(0, offset), Cursor = new Cursor(StandardCursorType.Cross), Tag = port,
            }, name);
            grab.PointerPressed += (_, e) =>
            {
                if (!e.GetCurrentPoint(grab).Properties.IsLeftButtonPressed) return;
                e.Handled = true;
                OutputPressed?.Invoke(this, port, e);
            };
            Children.Add(grab);
            if (label.Length == 0) continue;
            var words = Ui.Text(label, 9, 600, Brushes.White);
            (words.TextTrimming, words.MaxWidth) = (TextTrimming.CharacterEllipsis, 110);
            Children.Add(new Border
            {
                Child = words, Padding = new(6, 2), CornerRadius = new(8), Background = new SolidColorBrush(Colors.Black, 0.72), HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Center, Margin = new(CardWidth + 10, 0, -140, 0), RenderTransform = new TranslateTransform(0, offset), IsHitTestVisible = false,
            });
        }
    }

    private static Ellipse Nub() => new()
    {
        Width = 10, Height = 10, Fill = NubFill, Stroke = NubEdge, StrokeThickness = 1, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
    };
}
