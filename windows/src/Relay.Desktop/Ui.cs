using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Presenters;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Controls.Templates;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Styling;
using Avalonia.Threading;
using Avalonia.VisualTree;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>The look shared by every panel, matched to Relay for Mac in its dark appearance.</summary>
public static class Ui
{
    public static readonly Color AccentColor = Color.FromRgb(0x0A, 0x7A, 0xFF);
    public static readonly Color PanelColor = Color.FromRgb(0x1C, 0x1C, 0x1E);
    public static readonly IBrush Accent = new SolidColorBrush(AccentColor).ToImmutable();
    public static readonly IBrush Primary = White(0.92), Secondary = White(0.6), Tertiary = White(0.35);
    public static readonly IBrush Panel = new SolidColorBrush(Color.FromArgb(0xF5, 0x1C, 0x1C, 0x1E)).ToImmutable();
    public static readonly IBrush Solid = new SolidColorBrush(Color.FromRgb(0x2A, 0x2A, 0x2C)).ToImmutable();
    public static readonly IBrush Green = new SolidColorBrush(Color.FromRgb(0x30, 0xD1, 0x58)).ToImmutable();
    public static readonly IBrush Red = new SolidColorBrush(Color.FromRgb(0xFF, 0x45, 0x3A)).ToImmutable();
    public static readonly IBrush Hairline = White(0.12), Fill = White(0.08), Selected = White(0.16), Clear = Brushes.Transparent;

    public static IBrush White(double opacity) => new SolidColorBrush(Colors.White, opacity).ToImmutable();

    public static Color ToColor(this RelayColor c) =>
        Color.FromArgb((byte)Math.Round(c.Alpha * 255), (byte)Math.Round(c.Red * 255), (byte)Math.Round(c.Green * 255), (byte)Math.Round(c.Blue * 255));

    public static IBrush ToBrush(this RelayColor c) => new SolidColorBrush(c.ToColor()).ToImmutable();
    public static RelayColor ToRelay(this Color c) => new(c.R / 255.0, c.G / 255.0, c.B / 255.0, c.A / 255.0);

    public static TextBlock Text(string text, double size = 13, int weight = 400, IBrush? color = null) => new()
    {
        Text = text, FontSize = size, FontWeight = (FontWeight)weight, Foreground = color ?? Primary,
        VerticalAlignment = VerticalAlignment.Center,
    };

    public static TextBlock Wrapped(string text, double size = 12, IBrush? color = null)
    {
        var block = Text(text, size, 400, color ?? Secondary);
        block.TextWrapping = TextWrapping.Wrap;
        return block;
    }

    public static Control Icon(string path, double size = 16, IBrush? color = null, bool filled = false)
    {
        color ??= Primary;
        return new Viewbox
        {
            Width = size, Height = size, VerticalAlignment = VerticalAlignment.Center, IsHitTestVisible = false,
            Child = new Canvas
            {
                Width = 24, Height = 24,
                Children =
                {
                    new Avalonia.Controls.Shapes.Path
                    {
                        Data = Geometry.Parse(path), Stroke = color, StrokeThickness = 2, Fill = filled ? color : null,
                        StrokeLineCap = PenLineCap.Round, StrokeJoin = PenLineJoin.Round,
                    },
                },
            },
        };
    }

    public static StackPanel Row(double spacing, params Control[] children) => Stack(Orientation.Horizontal, spacing, children);
    public static StackPanel Column(double spacing, params Control[] children) => Stack(Orientation.Vertical, spacing, children);

    private static StackPanel Stack(Orientation orientation, double spacing, Control[] children)
    {
        var stack = new StackPanel { Orientation = orientation, Spacing = spacing };
        stack.Children.AddRange(children);
        return stack;
    }

    /// <summary>Something on the left, something on the right.</summary>
    public static Grid Split(Control left, Control right)
    {
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto"), ColumnSpacing = 8 };
        Grid.SetColumn(right, 1);
        grid.Children.Add(left);
        grid.Children.Add(right);
        return grid;
    }

    public static Border Divider(bool vertical = false) => vertical
        ? new Border { Width = 1, Height = 18, Background = White(0.18), Margin = new(2, 0), VerticalAlignment = VerticalAlignment.Center }
        : new Border { Height = 1, Background = Hairline };

    /// <summary>A floating glass panel, such as the toolbar.</summary>
    public static Border Glass(Control child, double radius = 18) => new()
    {
        Child = child, Background = Panel, BorderBrush = Hairline, BorderThickness = new(1), CornerRadius = new(radius),
        BoxShadow = BoxShadows.Parse("0 6 22 0 #73000000"),
    };

    // Buttons

    /// <summary>A button with nothing of its own but a hover tint and a keyboard focus ring.</summary>
    private static readonly ControlTheme ButtonTheme = CreateButtonTheme(typeof(Button));

    private static ControlTheme CreateButtonTheme(Type type)
    {
        var theme = new ControlTheme(type)
        {
            Setters =
            {
                new Setter(TemplatedControl.TemplateProperty, new FuncControlTemplate<Button>((b, scope) =>
                {
                    var content = new ContentPresenter
                    {
                        Name = "PART_ContentPresenter",
                        [!ContentPresenter.ContentProperty] = b[!ContentControl.ContentProperty],
                        [!ContentPresenter.PaddingProperty] = b[!TemplatedControl.PaddingProperty],
                        [!ContentPresenter.HorizontalContentAlignmentProperty] = b[!ContentControl.HorizontalContentAlignmentProperty],
                        [!ContentPresenter.VerticalContentAlignmentProperty] = b[!ContentControl.VerticalContentAlignmentProperty],
                    }.RegisterInNameScope(scope);
                    var hover = new Border
                    {
                        Name = "Hover", BorderThickness = new(2), IsHitTestVisible = false,
                        [!Border.CornerRadiusProperty] = b[!TemplatedControl.CornerRadiusProperty],
                    }.RegisterInNameScope(scope);
                    return new Border
                    {
                        [!Border.BackgroundProperty] = b[!TemplatedControl.BackgroundProperty],
                        [!Border.BorderBrushProperty] = b[!TemplatedControl.BorderBrushProperty],
                        [!Border.BorderThicknessProperty] = b[!TemplatedControl.BorderThicknessProperty],
                        [!Border.CornerRadiusProperty] = b[!TemplatedControl.CornerRadiusProperty],
                        Child = new Panel { Children = { content, hover } },
                    };
                })),
                new Setter(TemplatedControl.BackgroundProperty, Clear),
                new Setter(ContentControl.VerticalContentAlignmentProperty, VerticalAlignment.Center),
                new Setter(ContentControl.HorizontalContentAlignmentProperty, HorizontalAlignment.Center),
            },
        };
        Style When(string pseudo, string? part, AvaloniaProperty property, object value) => new(x =>
        {
            var self = x.Nesting().Class(pseudo);
            return part is null ? self : self.Template().Name(part);
        }) { Setters = { new Setter(property, value) } };
        theme.Add(When(":pointerover", "Hover", Border.BackgroundProperty, White(0.08)));
        theme.Add(When(":pressed", "Hover", Border.BackgroundProperty, White(0.16)));
        theme.Add(When(":focus-visible", "Hover", Border.BorderBrushProperty, Accent));
        theme.Add(When(":disabled", null, Visual.OpacityProperty, 0.35));
        return theme;
    }

    public static Button Button(Control content, Action action, string? tip = null, double radius = 8, IBrush? background = null)
    {
        var button = new Button
        {
            Theme = ButtonTheme, Content = content, CornerRadius = new(radius), Background = background ?? Clear, Padding = new(10, 5),
            VerticalAlignment = VerticalAlignment.Center,
        };
        button.Click += (_, _) => action();
        if (tip is not null) Label(button, tip);
        return button;
    }

    /// <summary>Names a control that has no words of its own, for the pointer and for screen readers.</summary>
    public static T Label<T>(T control, string text) where T : Control
    {
        ToolTip.SetTip(control, text);
        AutomationProperties.SetName(control, text);
        return control;
    }

    /// <summary>A round toolbar button.</summary>
    public static Button Disc(string icon, string tip, Action action, bool active = false, double size = 36)
    {
        var button = Button(Icon(icon, size * 0.44, active ? Accent : Primary), action, tip, size / 2, active ? new SolidColorBrush(AccentColor, 0.22) : White(0.05));
        (button.Width, button.Height, button.Padding) = (size, size, default);
        (button.BorderBrush, button.BorderThickness) = (active ? new SolidColorBrush(AccentColor, 0.7) : White(0.08), new(1));
        return button;
    }

    /// <summary>
    /// Opens a menu that is filled each time. Not through Button.Flyout and Opening: by then Avalonia has already
    /// laid the menu out, and what's added shows as an empty sliver.
    /// </summary>
    public static void OpensMenu(Button button, Action<MenuFlyout> fill)
    {
        var menu = new MenuFlyout { Placement = PlacementMode.BottomEdgeAlignedRight };
        FlyoutBase.SetAttachedFlyout(button, menu);
        button.Click += (_, _) =>
        {
            menu.Items.Clear();
            fill(menu);
            menu.ShowAt(button);
        };
    }

    /// <summary>
    /// Draws at once, or when the button that's held down in there is let go. Drawing puts new buttons in place of the
    /// old ones, and a button that's gone by then never gets its click. For news that comes in by itself.
    /// </summary>
    public static void DrawAfterPress(Control place, Action draw)
    {
        if (place.GetVisualDescendants().OfType<Button>().FirstOrDefault(b => b.IsPressed) is not { } held)
        {
            draw();
            return;
        }
        held.PropertyChanged += LetGo;

        void LetGo(object? sender, AvaloniaPropertyChangedEventArgs e)
        {
            if (e.Property != Avalonia.Controls.Button.IsPressedProperty || held.IsPressed) return;
            held.PropertyChanged -= LetGo;
            // The click comes right after this. More news may have, too.
            Dispatcher.UIThread.Post(() => DrawAfterPress(place, draw));
        }
    }

    public static Button Plain(string text, Action action, IBrush? color = null, bool enabled = true)
    {
        var button = Button(Text(text, 13, 500, color), action, null, 7, Fill);
        button.IsEnabled = enabled;
        return button;
    }

    public static Button Prominent(string text, Action action, IBrush? background = null)
    {
        var button = Button(Text(text, 13, 600, Brushes.White), action, null, 7, background ?? Accent);
        button.Padding = new(14, 6);
        return button;
    }

    /// <summary>A small icon button inside a panel.</summary>
    public static Button Glyph(string icon, string tip, Action action, IBrush? color = null, double size = 13)
    {
        var button = Button(Icon(icon, size, color ?? Secondary), action, tip, 6);
        button.Padding = new(6);
        return button;
    }

    /// <summary>A row of choices where one is picked. Each label is text, or an icon path beginning with "M ".</summary>
    public static Border Segments<T>(IReadOnlyList<(T Value, string Label, string Tip)> choices, T selected, Action<T> pick, bool accent = true, double radius = 7)
    {
        var row = Row(0);
        foreach (var (value, label, tip) in choices)
        {
            bool on = EqualityComparer<T>.Default.Equals(value, selected);
            var color = on ? Brushes.White : Primary;
            Control content = label.StartsWith("M ", StringComparison.Ordinal) ? Icon(label, 14, color) : Text(label, 12.5, on ? 600 : 500, color);
            var button = Button(content, () => { if (!on) pick(value); }, null, radius, on ? accent ? Accent : Selected : Clear);
            button.Padding = new(12, 5);
            if (tip.Length > 0) Label(button, tip);
            AutomationProperties.SetItemStatus(button, on ? "Selected" : "");
            row.Children.Add(button);
        }
        return new Border { Child = row, Background = Fill, CornerRadius = new(radius), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
    }

    // Fields

    private static readonly ControlTheme SwitchTheme = CreateSwitchTheme();

    private static ControlTheme CreateSwitchTheme()
    {
        var theme = new ControlTheme(typeof(ToggleButton))
        {
            Setters =
            {
                new Setter(TemplatedControl.TemplateProperty, new FuncControlTemplate<ToggleButton>((_, scope) =>
                {
                    var knob = new Ellipse
                    {
                        Name = "Knob", Width = 16, Height = 16, Fill = Brushes.White, Margin = new(2), VerticalAlignment = VerticalAlignment.Center,
                    }.RegisterInNameScope(scope);
                    return new Border
                    {
                        Name = "Track", Width = 36, Height = 20, CornerRadius = new(10), Child = knob,
                    }.RegisterInNameScope(scope);
                })),
            },
        };
        // Set by styles, not on the parts themselves, or the checked styles below couldn't override them.
        theme.Add(new Style(x => x.Nesting().Template().Name("Track")) { Setters = { new Setter(Border.BackgroundProperty, White(0.18)) } });
        theme.Add(new Style(x => x.Nesting().Template().Name("Knob")) { Setters = { new Setter(Layoutable.HorizontalAlignmentProperty, HorizontalAlignment.Left) } });
        theme.Add(new Style(x => x.Nesting().Class(":checked").Template().Name("Track")) { Setters = { new Setter(Border.BackgroundProperty, Accent) } });
        theme.Add(new Style(x => x.Nesting().Class(":checked").Template().Name("Knob")) { Setters = { new Setter(Layoutable.HorizontalAlignmentProperty, HorizontalAlignment.Right) } });
        theme.Add(new Style(x => x.Nesting().Class(":focus-visible").Template().Name("Track"))
        {
            Setters = { new Setter(Border.BorderBrushProperty, Brushes.White), new Setter(Border.BorderThicknessProperty, new Thickness(1.5)) },
        });
        return theme;
    }

    public static ToggleButton Switch(string name, bool value, Action<bool> changed)
    {
        var toggle = new ToggleButton
        {
            Theme = SwitchTheme, IsChecked = value, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center,
        };
        AutomationProperties.SetName(toggle, name);
        toggle.IsCheckedChanged += (_, _) => changed(toggle.IsChecked == true);
        return toggle;
    }

    public static TextBox Field(string name, string value, Action<string> changed, string? hint = null, bool multiline = false)
    {
        var box = new TextBox
        {
            Text = value, PlaceholderText = hint, FontSize = 13, CornerRadius = new(6), Background = White(0.06), BorderBrush = Hairline,
            AcceptsReturn = multiline, TextWrapping = multiline ? TextWrapping.Wrap : TextWrapping.NoWrap,
            VerticalContentAlignment = multiline ? VerticalAlignment.Top : VerticalAlignment.Center,
        };
        if (multiline) box.MinHeight = 110;
        AutomationProperties.SetName(box, name);
        box.TextChanged += (_, _) => { if (box.Text != value) changed(value = box.Text ?? ""); };
        return box;
    }

    /// <summary>A number that takes effect on Enter or on leaving the field, and goes back when it isn't a number.
    /// NaN stands for a value that differs between tiles: the field starts empty, and leaving it empty changes nothing.</summary>
    public static TextBox Number(string name, double value, double min, double max, Action<double> changed, double width = 56, string? hint = null)
    {
        var box = Field(name, Format(value), _ => { }, hint);
        (box.Width, box.MinWidth, box.TextAlignment, box.VerticalAlignment) = (width, 0, TextAlignment.Right, VerticalAlignment.Center);
        void Commit()
        {
            if (double.TryParse(box.Text, out double typed) && double.IsFinite(typed))
            {
                typed = Math.Clamp(typed, min, max);
                if (!(Math.Abs(typed - value) <= 0.0001)) changed(value = typed);
            }
            box.Text = Format(value);
        }
        box.LostFocus += (_, _) => Commit();
        box.KeyDown += (_, e) => { if (e.Key == Avalonia.Input.Key.Enter) { Commit(); e.Handled = true; } };
        return box;
    }

    public static string Format(double value) => double.IsNaN(value) ? "" : Math.Round(value, 1).ToString("0.#");

    public static ComboBox Choice<T>(string name, IReadOnlyList<(T Value, string Label)> choices, T selected, Action<T> pick)
    {
        var box = new ComboBox { FontSize = 13, CornerRadius = new(6), HorizontalAlignment = HorizontalAlignment.Right };
        foreach (var (_, label) in choices) box.Items.Add(label);
        box.SelectedIndex = choices.ToList().FindIndex(c => EqualityComparer<T>.Default.Equals(c.Value, selected));
        AutomationProperties.SetName(box, name);
        box.SelectionChanged += (_, _) => { if (box.SelectedIndex >= 0) pick(choices[box.SelectedIndex].Value); };
        return box;
    }

    public static ColorPicker ColorWell(string name, RelayColor value, bool alpha, Action<RelayColor> changed)
    {
        var well = new ColorPicker
        {
            Color = value.ToColor(), IsAlphaEnabled = alpha, IsAlphaVisible = alpha, Width = 56, Height = 24, MinHeight = 24, MinWidth = 0,
            HorizontalAlignment = HorizontalAlignment.Right, CornerRadius = new(12),
        };
        AutomationProperties.SetName(well, name);
        well.ColorChanged += (_, e) => { if (e.NewColor != e.OldColor) changed(e.NewColor.ToRelay()); };
        return well;
    }

    // Panels of settings

    public static Border Card(string title, params Control?[] rows)
    {
        var stack = Column(10, Text(title, 11, 400, Secondary));
        foreach (var row in rows) if (row is not null) stack.Children.Add(row);
        return new Border
        {
            Child = stack, Padding = new(12), CornerRadius = new(10), Background = White(0.04), BorderBrush = Hairline, BorderThickness = new(1),
        };
    }

    public static Grid Setting(string label, Control control) => Split(Text(label), control);

    public static void AddStyles(Styles styles)
    {
        styles.Add(new Style(x => x.OfType<ToolTip>()) { Setters = { new Setter(TemplatedControl.FontSizeProperty, 12.0) } });
        styles.Add(new Style(x => x.OfType<MenuItem>()) { Setters = { new Setter(TemplatedControl.FontSizeProperty, 13.0) } });
        styles.Add(new Style(x => x.OfType<Window>()) { Setters = { new Setter(TemplatedControl.FontFamilyProperty, new FontFamily("fonts:Inter#Inter")) } });
    }
}
