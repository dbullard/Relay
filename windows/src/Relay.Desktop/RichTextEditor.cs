using System.Globalization;
using System.Runtime.CompilerServices;
using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Presenters;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Templates;
using Avalonia.Data;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.TextFormatting;
using Avalonia.Threading;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>A text field that shows each word in its own font and color, on the dark background it has in a tile.</summary>
internal sealed class RichTextBox : TextBox
{
    private readonly record struct Step(RichText Rich, int Start, int End);

    private readonly TextLook usual;
    private readonly List<Step> undo = [], redo = [];
    private RichText rich;
    private JsonObject? typing;
    private bool following;
    private string? lastEdit;
    private DateTime lastEditAt;

    protected override Type StyleKeyOverride => typeof(TextBox);

    public RichText Rich => rich;
    public TextLook Usual => usual;
    /// <summary>Something about the text changed.</summary>
    public event Action? Edited;
    /// <summary>The selection moved, or what typing would look like changed.</summary>
    public event Action? Moved;

    public RichTextBox(RichText rich, TextLook usual, TextAlignment alignment, double lineSpacing)
    {
        (this.rich, this.usual, LineSpacing) = (rich, usual, lineSpacing);
        (AcceptsReturn, TextWrapping, IsUndoEnabled, ClearSelectionOnLostFocus) = (true, TextWrapping.Wrap, false, false);
        (FontSize, FontWeight, Foreground, TextAlignment, LetterSpacing) = (usual.Size, (FontWeight)usual.Weight, usual.Color.ToBrush(), alignment, RichTexts.Kerning(rich));
        (CaretBrush, MinHeight, MaxHeight, Padding) = (Brushes.White, 220, 480, new(8));
        Template = new FuncControlTemplate<RichTextBox>((box, scope) =>
        {
            var presenter = new RichTextPresenter(box)
            {
                Name = "PART_TextPresenter", VerticalAlignment = VerticalAlignment.Top,
                [!TextPresenter.TextProperty] = new TemplateBinding(TextProperty) { Mode = BindingMode.TwoWay },
                [!TextPresenter.CaretIndexProperty] = new TemplateBinding(CaretIndexProperty),
                [!TextPresenter.SelectionStartProperty] = new TemplateBinding(SelectionStartProperty),
                [!TextPresenter.SelectionEndProperty] = new TemplateBinding(SelectionEndProperty),
                [!TextPresenter.TextAlignmentProperty] = new TemplateBinding(TextAlignmentProperty),
                [!TextPresenter.TextWrappingProperty] = new TemplateBinding(TextWrappingProperty),
                [!TextPresenter.LetterSpacingProperty] = new TemplateBinding(LetterSpacingProperty),
                [!TextPresenter.CaretBrushProperty] = new TemplateBinding(CaretBrushProperty),
                SelectionBrush = new SolidColorBrush(Ui.AccentColor, 0.6),
            }.RegisterInNameScope(scope);
            var scroll = new ScrollViewer
            {
                Name = "PART_ScrollViewer", Content = presenter, Padding = box.Padding, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            }.RegisterInNameScope(scope);
            return new Border
            {
                Child = scroll, CornerRadius = new(8), ClipToBounds = true, Background = new SolidColorBrush(Color.FromRgb(0x16, 0x16, 0x18)),
                BorderBrush = OnBlack.White(0.14), BorderThickness = new(1),
            };
        });
        Text = rich.Text;
        AddHandler(KeyDownEvent, Shortcut, RoutingStrategies.Tunnel);
    }

    public double LineSpacing { get; private set; }

    /// <summary>The selected part, or everything when nothing is selected.</summary>
    public (int Start, int Length) Target => HasSelection ? Selection : (0, rich.Length);
    public bool HasSelection => SelectionStart != SelectionEnd;
    private (int Start, int Length) Selection
    {
        get
        {
            int start = Math.Clamp(Math.Min(SelectionStart, SelectionEnd), 0, rich.Length), end = Math.Clamp(Math.Max(SelectionStart, SelectionEnd), 0, rich.Length);
            return (start, end - start);
        }
    }

    /// <summary>The look of the first selected letter, or of what would be typed.</summary>
    public JsonObject Current => HasSelection ? rich.FormatAt(Selection.Start) : typing ?? rich.TypingFormat(CaretIndex);

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs change)
    {
        if (change.Property == TextProperty && rich is not null && !following && change.GetNewValue<string?>() is var text && (text ?? "") != rich.Text)
        {
            Remember("type");
            var before = Current;
            rich.Follow(text ?? "", Math.Min(SelectionStart, SelectionEnd), Math.Max(SelectionStart, SelectionEnd), typing);
            // An empty field goes on in the look it had.
            typing = rich.Length == 0 ? before : null;
            base.OnPropertyChanged(change);
            Edited?.Invoke();
            return;
        }
        base.OnPropertyChanged(change);
        if (rich is null || following || (change.Property != SelectionStartProperty && change.Property != SelectionEndProperty && change.Property != CaretIndexProperty)) return;
        if (rich.Length > 0) typing = null;
        Moved?.Invoke();
    }

    /// <summary>Keeps the text as it was for Undo. Edits of one kind close together count as one.</summary>
    private void Remember(string kind)
    {
        if (kind != lastEdit || DateTime.UtcNow - lastEditAt > TimeSpan.FromSeconds(1))
        {
            undo.Add(new(rich.Copy(), SelectionStart, SelectionEnd));
            if (undo.Count > 200) undo.RemoveAt(0);
        }
        redo.Clear();
        (lastEdit, lastEditAt) = (kind, DateTime.UtcNow);
    }

    private void Move(List<Step> from, List<Step> to)
    {
        if (from.Count == 0) return;
        to.Add(new(rich.Copy(), SelectionStart, SelectionEnd));
        var step = from[^1];
        from.RemoveAt(from.Count - 1);
        lastEdit = null;
        Show(step.Rich.Copy(), step.Start, step.End);
        Edited?.Invoke();
        Moved?.Invoke();
    }

    /// <summary>Puts changed words or looks on show without losing the selection.</summary>
    private void Show(RichText next, int start, int end)
    {
        following = true;
        rich = next;
        Text = rich.Text;
        (SelectionStart, SelectionEnd) = (start, end);
        if (start == end) CaretIndex = end;
        following = false;
        typing = null;
        LetterSpacing = RichTexts.Kerning(rich);
        Redraw();
    }

    private void Redraw() => Presenter?.InvalidateMeasure();
    private RichTextPresenter? Presenter { get; set; }

    protected override void OnApplyTemplate(TemplateAppliedEventArgs e)
    {
        base.OnApplyTemplate(e);
        Presenter = e.NameScope.Find<RichTextPresenter>("PART_TextPresenter");
    }

    /// <summary>
    /// Changes how the selected words look. With nothing selected, it's what is typed next that changes, and
    /// with <paramref name="orAll"/> the whole text too, as on the Mac.
    /// </summary>
    public void Restyle(string kind, Action<JsonObject> change, bool orAll)
    {
        bool selected = HasSelection;
        if (selected || (orAll && rich.Length > 0))
        {
            Remember(kind);
            var (start, length) = Target;
            var next = rich.Copy();
            next.Restyle(start, length, change);
            Show(next, SelectionStart, SelectionEnd);
            Edited?.Invoke();
        }
        else typing = RichText.Changed(Current, change);
        Moved?.Invoke();
    }

    /// <summary>For what the whole text has only one of.</summary>
    public void SetParagraphs(Justify? justify, double? lineSpacing)
    {
        if (justify is { } j) TextAlignment = ModuleViews.Alignment(j);
        if (lineSpacing is { } spacing) LineSpacing = spacing;
        var next = rich.Copy();
        next.Restyle(0, next.Length, f => MacFormat.SetParagraph(f, justify, lineSpacing));
        Show(next, SelectionStart, SelectionEnd);
        Edited?.Invoke();
        Moved?.Invoke();
    }

    public void Recase(Func<string, string> change)
    {
        Remember("case");
        var (start, length) = Target;
        var next = rich.Copy();
        next.Recase(start, length, change);
        Show(next, SelectionStart, SelectionEnd);
        Edited?.Invoke();
        Moved?.Invoke();
    }

    public MacFont FontOf(JsonObject format) => RichTexts.Font(format, usual);

    public void ToggleBold()
    {
        bool bold = FontOf(Current).IsBold;
        Restyle("bold", f => { var font = FontOf(f); Fonts.With(font, bold ? 400 : 700, font.IsItalic).Save(f); }, false);
    }

    public void ToggleItalic()
    {
        bool italic = FontOf(Current).IsItalic;
        Restyle("italic", f => { var font = FontOf(f); Fonts.With(font, font.Weight, !italic).Save(f); }, false);
    }

    public void ToggleUnderline()
    {
        bool on = HasSelection ? rich.Within(Selection.Start, Selection.Length).Any(p => MacFormat.IsUnderlined(p.Format)) : MacFormat.IsUnderlined(Current);
        Restyle("underline", f => f["NSUnderline"] = on ? 0 : 1, false);
    }

    private void Shortcut(object? sender, KeyEventArgs e)
    {
        if (e.KeyModifiers != KeyModifiers.Control) return;
        switch (e.Key)
        {
            case Key.B: ToggleBold(); break;
            case Key.I: ToggleItalic(); break;
            case Key.U: ToggleUnderline(); break;
            case Key.Z: Move(undo, redo); break;
            case Key.Y: Move(redo, undo); break;
            default: return;
        }
        e.Handled = true;
    }
}

/// <summary>Lays out the words of a <see cref="RichTextBox"/>. The caret, the selection and the mouse stay Avalonia's own.</summary>
internal sealed class RichTextPresenter(RichTextBox box) : TextPresenter
{
    private Size room = Size.Infinity;

    protected override Size MeasureOverride(Size availableSize)
    {
        room = availableSize;
        return base.MeasureOverride(availableSize);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        room = finalSize;
        return base.ArrangeOverride(finalSize);
    }

    protected override TextLayout CreateTextLayout()
    {
        string text = Text ?? "", unfinished = PreeditText ?? "";
        var rich = box.Rich;
        if (rich.Text != text)
        {
            rich = rich.Copy();
            rich.Follow(text, CaretIndex, CaretIndex);
        }
        var runs = new List<(string Text, TextRunProperties Look)>();
        void Add(IEnumerable<RichText.Part> parts) => runs.AddRange(parts.Select(p => (p.Text, RichTexts.Properties(p.Format, box.Usual))));
        int caret = Math.Clamp(CaretIndex, 0, text.Length);
        Add(rich.Within(0, unfinished.Length > 0 ? caret : text.Length));
        // Letters still being put together, as for Japanese, are underlined until they're done.
        if (unfinished.Length > 0)
        {
            runs.Add((unfinished, RichTexts.Properties(box.Current, box.Usual, underline: true)));
            Add(rich.Within(caret, text.Length - caret));
        }
        var usual = RichTexts.Properties(box.Current, box.Usual);
        double width = double.IsFinite(room.Width) && room.Width > 0 ? room.Width : double.PositiveInfinity;
        var paragraph = new GenericTextParagraphProperties(FlowDirection.LeftToRight, TextAlignment, false, false, usual, TextWrapping, double.NaN, 0, LetterSpacing);
        SetLineSpacing(paragraph, box.LineSpacing);
        return new TextLayout(new Source(runs), paragraph, TextTrimming.None, width);
    }

    // TextBlock has this setting for the tile, but Avalonia doesn't let a layout made here have it.
    [UnsafeAccessor(UnsafeAccessorKind.Method, Name = "set_LineSpacing")]
    private static extern void SetLineSpacing(TextParagraphProperties paragraph, double spacing);

    private sealed class Source(List<(string Text, TextRunProperties Look)> runs) : ITextSource
    {
        public TextRun? GetTextRun(int index)
        {
            foreach (var (text, look) in runs)
            {
                if (index < text.Length) return new TextCharacters(text.AsMemory(index), look);
                index -= text.Length;
            }
            return new TextEndOfParagraph();
        }
    }
}

/// <summary>The Content card of a Text module: the Mac's toolbar above the text.</summary>
internal static class RichTextEditor
{
    private const string Mixed = "—";

    public static Control[] Rows(DashboardSession session, ModuleModel module, TileModel tile)
    {
        var settings = module.Settings;
        var (justify, spacing) = RichTexts.Paragraphs(settings, tile);
        var box = new RichTextBox(RichText.Read(settings["content"]), TextLook.Of(tile), ModuleViews.Alignment(justify), spacing);
        AutomationProperties.SetName(box, "Content");
        void Save(string key, JsonNode value) => session.Edit("Edit Text", () => settings[key] = value, SessionChange.Content, $"text-{module.Id}");
        box.Edited += () => Save("content", box.Rich.ToJson());

        var refresh = new List<Action>();
        bool showing = false;
        void Refresh()
        {
            showing = true;
            foreach (var part in refresh) part();
            showing = false;
        }

        IEnumerable<JsonObject> Formats() => box.Rich.Length == 0 ? [box.Current] : box.Rich.Within(box.Target.Start, box.Target.Length).Select(p => p.Format);
        // The value all of it has, or null when it differs.
        T? Same<T>(Func<JsonObject, T> read) where T : struct => Formats().Select(read).Distinct().Take(2).ToList() is [var one] ? one : null;

        Button Toggle(string name, string icon, Key key, Func<JsonObject, bool> isOn, Action toggle)
        {
            var button = Ui.Button(Ui.Icon(icon, 15), () => { toggle(); box.Focus(); }, $"{name} (Ctrl+{key})", 5);
            (button.Width, button.Height, button.Padding) = (28, 28, default);
            refresh.Add(() =>
            {
                bool on = isOn(box.Current);
                button.Background = on ? Ui.Accent : Ui.Clear;
                button.Content = Ui.Icon(icon, 15, on ? Brushes.White : Ui.Primary);
                AutomationProperties.SetItemStatus(button, on ? "On" : "");
            });
            return button;
        }
        Button Align(string name, string icon, Justify to)
        {
            var button = Ui.Button(Ui.Icon(icon, 15), () =>
            {
                Save("alignment", to switch { Justify.Center => "center", Justify.Trailing => "trailing", _ => "leading" });
                box.SetParagraphs(to, null);
                box.Focus();
            }, name, 5);
            (button.Width, button.Height, button.Padding) = (28, 28, default);
            return button;
        }
        var line = Ui.Divider(true);
        (line.Height, line.Margin) = (18, new(4, 0));
        var style = Ui.Row(2,
            Toggle("Bold", Icons.Bold, Key.B, f => box.FontOf(f).IsBold, box.ToggleBold),
            Toggle("Italic", Icons.Italic, Key.I, f => box.FontOf(f).IsItalic, box.ToggleItalic),
            Toggle("Underline", Icons.Underline, Key.U, MacFormat.IsUnderlined, box.ToggleUnderline), line,
            Align("Align Left", Icons.AlignStart, Justify.Leading), Align("Align Center", Icons.AlignCenter, Justify.Center), Align("Align Right", Icons.AlignEnd, Justify.Trailing));

        // A number with arrows beside it, like the Mac's stepper. Empty when the selected words differ.
        Control Stepper(string name, double min, double max, double step, string format, Func<double?> read, Action<double> set)
        {
            var field = Ui.Field(name, "", _ => { });
            (field.Width, field.MinWidth, field.MinHeight, field.Height, field.Padding, field.FontSize) = (52, 0, 0, 26, new(6, 3), 12.5);
            void Show()
            {
                field.Text = read()?.ToString(format, CultureInfo.CurrentCulture) ?? "";
                field.PlaceholderText = read() is null ? Mixed : null;
            }
            void Commit()
            {
                if (double.TryParse(field.Text, out double typed) && double.IsFinite(typed) && typed.ToString(format, CultureInfo.CurrentCulture) != read()?.ToString(format, CultureInfo.CurrentCulture))
                    set(Math.Clamp(typed, min, max));
                Show();
            }
            field.LostFocus += (_, _) => Commit();
            field.KeyDown += (_, e) => { if (e.Key == Key.Enter) { Commit(); e.Handled = true; } };
            RepeatButton Arrow(string icon, string tip, double by)
            {
                var arrow = new RepeatButton
                {
                    Theme = null, Content = Ui.Icon(icon, 9), Width = 20, Height = 13, MinHeight = 0, MinWidth = 0, Padding = default, CornerRadius = new(3), Background = Ui.Fill, BorderThickness = default,
                    HorizontalContentAlignment = HorizontalAlignment.Center, VerticalContentAlignment = VerticalAlignment.Center,
                };
                arrow.Click += (_, _) => set(Math.Clamp((read() ?? box.FontOf(box.Current).Size) + by, min, max));
                return Ui.Label(arrow, $"{tip} {name.ToLowerInvariant()}");
            }
            refresh.Add(() => { if (!field.IsFocused) Show(); });
            return Ui.Row(3, field, Ui.Column(1, Arrow(Icons.ChevronUp, "Raise", step), Arrow(Icons.ChevronDown, "Lower", -step)));
        }
        Control Named(string icon, string tip, Control control)
        {
            var label = Ui.Icon(icon, 14, Ui.Secondary);
            ToolTip.SetTip(label, tip);
            return Ui.Row(6, label, control);
        }

        var size = Stepper("Font size", 1, 200, 1, "0", () => Same(f => Math.Round(box.FontOf(f).Size)),
            v => box.Restyle("size", f => (box.FontOf(f) with { Size = v }).Save(f), true));

        string[] families = ["System", .. Fonts.Families];
        var font = new ComboBox { FontSize = 12.5, CornerRadius = new(6), Width = 158, MinHeight = 0, Height = 28, ItemsSource = families };
        AutomationProperties.SetName(font, "Font");
        refresh.Add(() =>
        {
            var used = Formats().Select(box.FontOf).Select(f => f.IsSystem ? "System" : Fonts.Family(f) ?? f.Name).Distinct().Take(2).ToList();
            font.SelectedIndex = used is [var one] ? Array.IndexOf(families, one) : -1;
            // A font this computer doesn't have is named, though it can't show.
            font.PlaceholderText = used is [var other] ? other : Mixed;
        });
        font.SelectionChanged += (_, _) =>
        {
            if (showing || font.SelectedIndex < 0) return;
            string picked = families[font.SelectedIndex];
            box.Restyle("font", f =>
            {
                var old = box.FontOf(f);
                (font.SelectedIndex == 0 ? MacFont.System(old.Size, old.Weight, old.IsItalic) : Fonts.Named(picked, old.Size, old.Weight, old.IsItalic)).Save(f);
            }, true);
        };

        (string Name, Func<string, string>? Change)[] cases =
        [
            ("Normal", null), ("UPPERCASE", t => t.ToUpper()), ("lowercase", t => t.ToLower()), ("Title Case", t => CultureInfo.CurrentCulture.TextInfo.ToTitleCase(t.ToLower())),
        ];
        (int Start, string Before, string After)? recased = null;
        var letters = new ComboBox { FontSize = 12.5, CornerRadius = new(6), Width = 126, MinHeight = 0, Height = 28, ItemsSource = cases.Select(c => c.Name).ToList(), PlaceholderText = Mixed };
        AutomationProperties.SetName(letters, "Letter case");
        refresh.Add(() =>
        {
            string text = box.Rich.Text.Substring(box.Target.Start, box.Target.Length);
            letters.SelectedIndex = !text.Any(char.IsLetter) ? 0 : Array.FindIndex(cases, c => c.Change?.Invoke(text) == text);
        });
        letters.SelectionChanged += (_, _) =>
        {
            if (showing || letters.SelectedIndex < 0) return;
            var (start, length) = box.Target;
            string text = box.Rich.Text.Substring(start, length);
            if (cases[letters.SelectedIndex].Change is { } change)
            {
                // Normal goes back to what was typed, as long as it's still there.
                string before = recased is { } last && last.Start == start && last.After == text ? last.Before : text;
                box.Recase(change);
                recased = (start, before, change(text));
            }
            else if (recased is { } last && last.Start == start && last.After == text)
            {
                box.Recase(_ => last.Before);
                recased = null;
            }
            else Refresh();
        };

        var color = Ui.ColorWell("Text color", MacFormat.Color(box.Current) ?? box.Usual.Color, false, c =>
        {
            if (!showing) box.Restyle("color", f => MacFormat.SetColor(f, c), false);
        });
        color.Width = 44;
        refresh.Add(() => color.Color = (MacFormat.Color(box.Current) ?? box.Usual.Color).ToColor());

        var between = Stepper("Line spacing", 0, 50, 0.5, "0.0", () => box.LineSpacing, v =>
        {
            Save("lineSpacing", v);
            box.SetParagraphs(null, v);
        });
        var kerning = Stepper("Letter spacing", -10, 20, 0.5, "0.0", () => Same(MacFormat.Kerning), v => box.Restyle("kerning", f => f["NSKern"] = v, true));

        box.Moved += Refresh;
        Refresh();
        TextBlock Section(string name)
        {
            var label = Ui.Text(name, 9.5, 600, Ui.Secondary);
            label.LetterSpacing = 0.6;
            return label;
        }
        return
        [
            Ui.Column(8,
                Section("STYLE"), style,
                Section("TYPE"), Ui.Row(12, Named(Icons.TextSize, "Font size", size), Named(Icons.Typeface, "Font", font)),
                Ui.Row(12, Named(Icons.LetterCase, "Letter case", letters), color),
                Section("SPACING"), Ui.Row(12, Named(Icons.LineSpacing, "Line spacing", between), Named(Icons.LetterSpacing, "Letter spacing", kerning))),
            box,
        ];
    }
}
