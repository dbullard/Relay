using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>A Person tile's photo, behind its name.</summary>
public sealed class PersonPhotoView : Panel
{
    private readonly ModuleContext context;
    private readonly PersonPhoto? photo;
    private readonly string? group;
    private readonly int pixels;
    private readonly Image image = new() { Stretch = Stretch.UniformToFill };
    private readonly Panel back;
    private CancellationTokenSource? following;

    public PersonPhotoView(ModuleModel module, TileModel tile, TabModel tab, ModuleContext context)
    {
        this.context = context;
        photo = PersonPhoto.From(module, tab);
        group = tab.Json.Bool("syncIsOwner") == true ? null : tab.SyncGroup;
        pixels = Math.Clamp((int)Math.Ceiling(Math.Max(tile.Width, tile.Height) * 1.2 / 64) * 64, 64, 2048);
        ClipToBounds = true;
        var p = module.Settings;
        var darken = new Border { Background = new SolidColorBrush(Colors.Black, Math.Clamp(p.Num("imageOverlayOpacity") ?? 0.4, 0, 1)) };
        // A little larger than the tile, so a small move doesn't show an edge.
        var place = new TranslateTransform();
        back = new Panel { Children = { image, darken }, ClipToBounds = false, IsVisible = false, RenderTransform = new TransformGroup { Children = { new ScaleTransform(1.1, 1.1), place } } };
        double x = p.Num("backgroundOffsetX") ?? 0, y = p.Num("backgroundOffsetY") ?? 0;
        SizeChanged += (_, e) => (place.X, place.Y) = (x * e.NewSize.Width / 2, y * e.NewSize.Height / 2);
        if (photo is null) return;
        // The Mac's gray until the photo is there.
        Background = new RelayColor(0.12, 0.12, 0.12).ToBrush();
        Children.Add(back);
        Show(photo.Chosen is null
            ? photo.FromFolder && photo.Name.Length > 0 ? context.People.Find(photo.Name, width: pixels) : null
            : context.People.Load(photo.Chosen, pixels) ?? context.People.Load(context.SharedPicture(photo.SharedId), pixels));
    }

    public Control Front { init => Children.Add(value); }

    private void Show(Bitmap? picture)
    {
        if (picture is not null) (image.Source, back.IsVisible) = (picture, true);
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        if (photo is null || back.IsVisible) return;
        if (photo.Chosen is null && photo.PlanningCenterUrl is { } url) Arrive(context.Planning.Photo(url, pixels));
        else FromHost();
    }

    private async void Arrive(Task<Bitmap?> loading)
    {
        Show(await loading);
        if (!back.IsVisible && VisualRoot is not null) FromHost();
    }

    /// <summary>The copy kept here shows at once, also while the other computer is away.</summary>
    private void FromHost()
    {
        if (group is null || context is not { SharedFiles: { } files, Link: { } link } || photo!.NamesOnHost() is not { Count: > 0 } names) return;
        Show(context.People.Load(files.PersonPhoto(group, names), pixels));
        following = new();
        _ = files.FollowPersonPhoto(group, names, (name, have) => link.FetchPersonPhoto(group, name, have), following.Token);
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnDetachedFromVisualTree(e);
        following?.Cancel();
        following = null;
    }
}
