using Avalonia;
using Avalonia.Animation;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Relay.Core;
using Relay.Core.Music;

namespace Relay.Desktop;

/// <summary>A Music Player tile's settings.</summary>
public sealed record MusicTileSettings(MusicApp App, bool ShowsArtwork, bool ShowsVolume, bool ShowsFadeOut, bool ShowsPlaylists, double FadeSeconds, bool WorksWhileEditing)
{
    public static MusicTileSettings From(ModuleModel module)
    {
        var o = module.Settings;
        return new(MusicApps.From(o.Str("app")), o.Bool("showsArtwork") ?? true, o.Bool("showsVolume") ?? true, o.Bool("showsFadeOutButton") ?? true, o.Bool("showsPlaylists") ?? true,
            o.Num("fadeOutSeconds") is { } s && double.IsFinite(s) ? Math.Clamp(s, 1, MusicAction.MaxSeconds) : 5, o.Bool("worksWhileEditing") ?? false);
    }
}

/// <summary>What a player's setup looks like now, and the one button that moves it along.</summary>
public sealed record MusicSetup(string Text, string Icon, bool IsReady, string? Button, Action? Act)
{
    public static MusicSetup Of(MusicHub hub) => (hub.Snapshot.State, hub.Snapshot.DeviceName) switch
    {
        (MusicState.Unsupported, _) => new("Not on this computer", Icons.Monitor, false, null, null),
        (MusicState.NotRunning, _) => new("Not open", Icons.Music, false, $"Open {hub.App.AppName()}", hub.OpenApp),
        (MusicState.SignedOut, _) => new("Not signed in", Icons.Person, false, null, null),
        (MusicState.DeviceOffline, var device) => new(device is null ? "Not playing anywhere" : $"{device} is offline", Icons.CloudOff, false, "Check Again", () => _ = hub.Refresh()),
        (_, { } device) => new($"Connected to {device}", Icons.CheckCircle, true, null, null),
        _ => new("Connected", Icons.CheckCircle, true, null, null),
    };
}

/// <summary>Now playing, the transport, volume and Fade Out for a player.</summary>
public sealed class MusicPlayerView : GearView
{
    private readonly MusicTileSettings settings;
    private readonly MusicHub hub;
    private readonly TextBlock elapsed = Small(), left = Small(), level = Small();
    private readonly Border bar = new() { Height = 4, CornerRadius = new(2), Background = OnBlack.White(0.8), HorizontalAlignment = HorizontalAlignment.Left };
    private readonly Panel track;
    private readonly Slider volume;
    private MusicTrack? pictured;
    private Bitmap? picture;
    private bool dragging;

    public MusicPlayerView(ModuleModel module, ModuleContext context) : base(context)
    {
        settings = MusicTileSettings.From(module);
        hub = context.Online.Music(settings.App);
        track = new() { Height = 4, Children = { new Border { CornerRadius = new(2), Background = OnBlack.White(0.15) }, bar } };
        volume = new() { Minimum = 0, Maximum = 100, MinWidth = 70, VerticalAlignment = VerticalAlignment.Center, Foreground = OnBlack.White(0.8), SmallChange = 5 };
        AutomationProperties.SetName(volume, "Volume");
        // Sent when let go, so a drag is one change and what the player reports doesn't fight the pointer.
        volume.AddHandler(PointerPressedEvent, (_, _) => dragging = true, RoutingStrategies.Tunnel);
        volume.AddHandler(PointerReleasedEvent, (_, _) => SendVolume(), RoutingStrategies.Bubble | RoutingStrategies.Tunnel, true);
        volume.AddHandler(PointerCaptureLostEvent, (_, _) => dragging = false, RoutingStrategies.Bubble, true);
        volume.AddHandler(KeyDownEvent, (_, _) => dragging = true, RoutingStrategies.Tunnel);
        volume.KeyUp += (_, _) => SendVolume();
        volume.PropertyChanged += (_, e) => { if (e.Property == RangeBase.ValueProperty) level.Text = $"{Math.Round(volume.Value)}"; };
        level.Width = 24;
        level.TextAlignment = TextAlignment.Right;
    }

    private static TextBlock Small()
    {
        var text = OnBlack.Text("", 11, 400, OnBlack.Secondary);
        text.FontFeatures = FontFeatureCollection.Parse("tnum");
        return text;
    }

    private bool Works => Context.IsLive || settings.WorksWhileEditing;

    protected override IDisposable? Hold()
    {
        if (settings.App.SupportsPlaylists() && settings.ShowsPlaylists) _ = hub.LoadPlaylists();
        return hub.Watch();
    }

    // Where it is in the song and the volume are kept up without drawing the rest again.
    protected override object Shown() => (hub.Snapshot with { Position = 0, ReadAt = default, Volume = hub.Snapshot.Volume is null ? null : 0 }, hub.IsFading, hub.Error, Context.IsLive, picture, hub.Playlists.Count);

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        Context.Tick += Follow;
        Follow();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        Context.Tick -= Follow;
        base.OnDetachedFromVisualTree(e);
    }

    private void Follow()
    {
        var now = hub.Snapshot;
        if (now.Track is { Duration: > 0 and var length })
        {
            double at = Math.Min(now.PositionAt(Context.Online.Now()), length);
            (elapsed.Text, left.Text) = (MusicFade.Clock(at), "−" + MusicFade.Clock(length - at));
            bar.Width = Math.Max(4, track.Bounds.Width * at / length);
        }
        if (!dragging) volume.Value = now.Volume ?? 0;
        if (settings.ShowsArtwork && (now.Track?.Artwork != pictured?.Artwork || now.Track?.ArtworkUrl != pictured?.ArtworkUrl)) LoadPicture(now.Track);
    }

    private async void LoadPicture(MusicTrack? wanted)
    {
        pictured = wanted;
        var found = await Context.Online.Picture(wanted);
        if (pictured == wanted) picture = found;
    }

    private void SendVolume()
    {
        if (!dragging) return;
        dragging = false;
        Send(new(MusicVerb.SetVolume, (int)Math.Round(volume.Value)));
    }

    private void Send(MusicCommand command)
    {
        if (Works) _ = hub.Perform(command);
    }

    protected override Control Draw() => hub.Snapshot.State == MusicState.Ready ? Player() : NotReady();

    // Setting up

    private Control NotReady()
    {
        string name = settings.App.Title();
        var (icon, title, hint) = hub.Snapshot.State switch
        {
            MusicState.Unsupported => (Icons.Music, $"Plays through {name} on a PC or a Mac", $"Add this tile on the computer that runs {name}."),
            MusicState.NotRunning => (Icons.Music, $"{name} isn’t open", null),
            MusicState.SignedOut => (Icons.Person, "Not signed in to Spotify", "Sign in under Settings › Music."),
            _ => (Icons.CloudOff, hub.Snapshot.DeviceName is { } device ? $"{device} isn’t available" : "Nothing is playing Spotify", "Open Spotify on the music computer, signed in to the same account."),
        };
        var setup = MusicSetup.Of(hub);
        var (button, act) = hub.Snapshot.State == MusicState.SignedOut ? ("Open Music Settings…", () => Context.OpenSettings("Music")) : (setup.Button, setup.Act);
        var column = OnBlack.Column(8, OnBlack.Icon(icon, 22, OnBlack.White(0.7)), Centered(OnBlack.Text(title, 14, 600)));
        if (hint is not null) column.Children.Add(Centered(OnBlack.Wrapped(hint, 11.5)));
        if (button is not null && act is not null)
            column.Children.Add(Works ? OnBlack.Plain(button, act) : Centered(OnBlack.Wrapped($"Use “{button}” in the tile’s settings, or in Live Mode.", 11.5)));
        foreach (var child in column.Children) child.HorizontalAlignment = HorizontalAlignment.Center;
        (column.MaxWidth, column.VerticalAlignment, column.HorizontalAlignment) = (280, VerticalAlignment.Center, HorizontalAlignment.Center);
        return new Border { Padding = new(8), IsHitTestVisible = Works, Child = new Viewbox { Child = column, StretchDirection = StretchDirection.DownOnly } };

        static TextBlock Centered(TextBlock text)
        {
            (text.TextWrapping, text.TextAlignment) = (TextWrapping.Wrap, TextAlignment.Center);
            return text;
        }
    }

    // The player

    private Control Player()
    {
        double width = Bounds.Width, height = Bounds.Height, padding = width < 320 ? 12 : 16;
        // Beside the artwork, the controls keep at least 300 points.
        double beside = Math.Min(Math.Min(height - padding * 2, width * 0.4), Math.Min(280, width - padding * 3 - 4 - 300));
        bool side = settings.ShowsArtwork && beside >= 120 && width >= height * 1.15;
        double art = side ? beside : Math.Max(44, Math.Min(Math.Min(width * 0.2, height * 0.26), 96));
        bool large = width >= 380 && height >= 240;

        var controls = Controls(large, settings.ShowsArtwork && !side ? art : 0);
        controls.VerticalAlignment = VerticalAlignment.Center;
        Control body = controls;
        if (side)
        {
            var grid = new Grid { ColumnDefinitions = new("Auto,*"), ColumnSpacing = padding + 4 };
            var cover = Artwork(art);
            cover.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(controls, 1);
            grid.Children.Add(cover);
            grid.Children.Add(controls);
            body = grid;
        }
        // On a tile too short for everything, all of it gets smaller together.
        double inner = Math.Max(1, width - padding * 2);
        body.Width = inner;
        return new Border { Padding = new(padding), IsHitTestVisible = Works, Child = new Viewbox { Child = body, StretchDirection = StretchDirection.DownOnly } };
    }

    private StackPanel Controls(bool large, double art)
    {
        var now = hub.Snapshot;
        var head = new DockPanel { HorizontalSpacing = 12 };
        if (art > 0) Dock(Artwork(art), Avalonia.Controls.Dock.Left);
        if (settings.App.SupportsPlaylists() && settings.ShowsPlaylists) Dock(PlaylistsButton(), Avalonia.Controls.Dock.Right);
        head.Children.Add(NowPlaying(now, large));
        var column = OnBlack.Column(large ? 14 : 8, head);

        if (now.Track is { Duration: > 0 })
        {
            Free(track, elapsed, left);
            var progress = OnBlack.Column(4, track, OnBlack.Split(elapsed, left));
            AutomationProperties.SetName(progress, "Position");
            column.Children.Add(progress);
        }

        double size = large ? 54 : 42;
        var play = OnBlack.Button(OnBlack.Icon(now.IsPlaying ? Icons.Pause : Icons.Play, size * 0.4, Brushes.Black, true), () => Send(new(MusicVerb.Toggle)), now.IsPlaying ? "Pause" : "Play", size / 2, OnBlack.White(0.92));
        (play.Width, play.Height, play.Padding, play.IsEnabled) = (size, size, new(now.IsPlaying ? 0 : size * 0.06, 0, 0, 0), Works);
        var transport = OnBlack.Row(large ? 28 : 18, Skip(Icons.SkipBack, "Previous Track", size, MusicVerb.Previous), play, Skip(Icons.SkipNext, "Next Track", size, MusicVerb.Next));
        transport.HorizontalAlignment = HorizontalAlignment.Center;
        column.Children.Add(transport);

        if (settings.ShowsVolume || settings.ShowsFadeOut)
        {
            var row = new DockPanel { HorizontalSpacing = 10 };
            if (settings.ShowsFadeOut)
            {
                var fade = FadeButton(now);
                DockPanel.SetDock(fade, Avalonia.Controls.Dock.Right);
                fade.HorizontalAlignment = HorizontalAlignment.Right;
                row.Children.Add(fade);
            }
            if (settings.ShowsVolume)
            {
                Free(volume, level);
                volume.IsEnabled = Works && now.Volume is not null;
                var slider = new Grid { ColumnDefinitions = new("Auto,*,Auto"), ColumnSpacing = 8, Children = { OnBlack.Icon(Icons.Volume, 13, OnBlack.Secondary), volume, level } };
                Grid.SetColumn(volume, 1);
                Grid.SetColumn(level, 2);
                row.Children.Add(slider);
            }
            column.Children.Add(row);
        }

        if (hub.Error is { } error)
        {
            var words = OnBlack.Wrapped(error, 11, Brushes.Gold);
            words.MaxLines = 2;
            var line = new DockPanel { HorizontalSpacing = 6, Children = { OnBlack.Icon(Icons.Warning, 12, Brushes.Gold), words } };
            column.Children.Add(line);
        }
        else if (!Works) column.Children.Add(OnBlack.Text("Controls work in Live Mode.", 10.5, 400, OnBlack.Tertiary));
        return column;

        void Dock(Control control, Dock where)
        {
            DockPanel.SetDock(control, where);
            control.VerticalAlignment = VerticalAlignment.Top;
            head.Children.Add(control);
        }
    }

    /// <summary>Takes parts that outlive a drawing out of the last one.</summary>
    private static void Free(params Control[] parts)
    {
        foreach (var part in parts) (part.Parent as Panel)?.Children.Remove(part);
    }

    private Button Skip(string icon, string label, double size, MusicVerb verb)
    {
        var button = OnBlack.Button(OnBlack.Icon(icon, size * 0.42, OnBlack.Primary, true), () => Send(new(verb)), label, size / 2);
        (button.Width, button.Height, button.Padding, button.IsEnabled) = (Math.Max(44, size), Math.Max(44, size), default, Works);
        return button;
    }

    private StackPanel NowPlaying(MusicSnapshot now, bool large)
    {
        var title = OnBlack.Text(now.Track?.Title is { Length: > 0 } name ? name : "Nothing loaded", large ? 20 : 14, 600, now.Track is null ? OnBlack.Secondary : OnBlack.Primary);
        (title.TextWrapping, title.MaxLines, title.TextTrimming) = (TextWrapping.Wrap, 2, TextTrimming.CharacterEllipsis);
        var words = OnBlack.Column(3, title);
        if (now.Track?.Artist is { Length: > 0 } artist) words.Children.Add(Line(artist, large ? 14 : 12.5, OnBlack.Secondary));
        if (now.ContextName is { Length: > 0 } from) words.Children.Add(Line(from, 11, OnBlack.Tertiary));

        var (state, color) = hub.IsFading ? ("Fading", Brushes.Orange) : now.Playback switch
        {
            MusicPlayback.Playing => ("Playing", OnBlack.Green), MusicPlayback.Paused => ("Paused", OnBlack.Secondary), _ => ("Stopped", OnBlack.Secondary),
        };
        var status = OnBlack.Row(6, new Border { Width = 6, Height = 6, CornerRadius = new(3), Background = color, VerticalAlignment = VerticalAlignment.Center }, OnBlack.Text(state, 11, 400, OnBlack.Secondary));
        if (Bounds.Width >= 260)
        {
            status.Children.Add(OnBlack.Text("·", 11, 400, OnBlack.Tertiary));
            status.Children.Add(OnBlack.Icon(settings.App.IsOnThisPc() ? Icons.Monitor : Icons.Speaker, 11, OnBlack.Secondary));
            status.Children.Add(Line(now.DeviceName ?? settings.App.AppName(), 11, OnBlack.Secondary));
        }
        if (now.Shuffling) status.Children.Add(OnBlack.Label(OnBlack.Icon(Icons.Shuffle, 11, OnBlack.Secondary), "Shuffle on"));
        status.Margin = new(0, 2, 0, 0);
        words.Children.Add(status);
        return words;

        static TextBlock Line(string text, double size, IBrush color)
        {
            var line = OnBlack.Text(text, size, 400, color);
            line.TextTrimming = TextTrimming.CharacterEllipsis;
            return line;
        }
    }

    private Border Artwork(double size)
    {
        double radius = Math.Max(6, size * 0.06);
        var note = OnBlack.Icon(Icons.Music, size * 0.32, OnBlack.Tertiary);
        note.HorizontalAlignment = HorizontalAlignment.Center;
        var layers = new Panel { Children = { note } };
        if (picture is not null) layers.Children.Add(new Image { Source = picture, Stretch = Stretch.UniformToFill });
        return new()
        {
            Width = size, Height = size, CornerRadius = new(radius), ClipToBounds = true, Background = OnBlack.White(0.08), BorderBrush = OnBlack.White(0.1), BorderThickness = new(1), Child = layers,
        };
    }

    private Button PlaylistsButton()
    {
        var button = OnBlack.Button(OnBlack.Icon(Icons.Playlist, 15, OnBlack.Secondary), () => { }, "Play a playlist", 16, OnBlack.Fill);
        (button.Width, button.Height, button.Padding, button.IsEnabled) = (32, 32, default, Works);
        var menu = new MenuFlyout { Placement = PlacementMode.BottomEdgeAlignedRight };
        menu.Opening += (_, _) =>
        {
            menu.Items.Clear();
            if (hub.Playlists.Count == 0) menu.Items.Add(new MenuItem { Header = hub.PlaylistProblem ?? "No playlists.", IsEnabled = false });
            foreach (var playlist in hub.Playlists)
            {
                var item = new MenuItem { Header = new TextBlock { Text = playlist.Name } };
                if (playlist.Uri == hub.Snapshot.ContextUri) item.Icon = OnBlack.Icon(Icons.Volume, 13);
                item.Click += (_, _) => Send(new(MusicVerb.PlayItem, Item: playlist.Uri));
                menu.Items.Add(item);
            }
            menu.Items.Add(new Separator());
            var reload = new MenuItem { Header = "Reload Playlists" };
            reload.Click += (_, _) => _ = hub.LoadPlaylists(true);
            menu.Items.Add(reload);
        };
        button.Flyout = menu;
        return button;
    }

    private Button FadeButton(MusicSnapshot now)
    {
        bool fading = hub.IsFading;
        var face = OnBlack.Row(6, OnBlack.Icon(fading ? Icons.Stop : Icons.Volume, 13, fading ? Brushes.Orange : OnBlack.Primary, fading));
        if (Bounds.Width >= 280) face.Children.Add(OnBlack.Text(fading ? "Stop Fade" : "Fade Out", 13, 500, fading ? Brushes.Orange : OnBlack.Primary));
        var button = OnBlack.Button(face, () =>
        {
            if (hub.IsFading) hub.CancelFade();
            else Send(MusicCommand.FadeOut(settings.FadeSeconds));
        }, null, 14, fading ? new SolidColorBrush(Colors.Orange, 0.18) : OnBlack.Fill);
        (button.IsEnabled, button.MinHeight) = (Works && (now.IsPlaying || fading), 28);
        AutomationProperties.SetName(button, fading ? "Stop Fade" : "Fade Out");
        ToolTip.SetTip(button, $"Fade to silence over {MusicFade.Words(settings.FadeSeconds)}, then pause and put the volume back");
        return button;
    }
}
