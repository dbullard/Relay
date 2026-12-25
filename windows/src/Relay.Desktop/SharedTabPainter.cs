using System.Runtime.InteropServices;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>
/// Draws a tab for another computer that is viewing it, also one that isn't in view here. The drawing is part
/// of the window, far outside what's visible, so it looks exactly like the real one.
/// </summary>
public sealed class SharedTabPainter
{
    private const double LongestSide = 1920;
    private static readonly TimeSpan Idle = TimeSpan.FromSeconds(6), Fresh = TimeSpan.FromMilliseconds(700);

    private sealed class Drawing
    {
        public required Canvas Canvas;
        public string Key = "";
        public DateTime Asked;
        public (DateTime At, byte[] Data)? Last;
        public Task<byte[]?>? Work;
    }

    private readonly DashboardSession session;
    private readonly ModuleContext modules;
    private readonly Dictionary<string, Drawing> drawings = [];
    private readonly DispatcherTimer cleaner = new() { Interval = TimeSpan.FromSeconds(3) };

    public Canvas Host { get; } = new() { Width = 0, Height = 0, IsHitTestVisible = false, Margin = new(-100_000, 0, 0, 0) };

    public SharedTabPainter(DashboardSession session, ModuleContext modules)
    {
        (this.session, this.modules) = (session, modules);
        cleaner.Tick += (_, _) =>
        {
            foreach (var (id, drawing) in drawings.Where(d => DateTime.UtcNow - d.Value.Asked > Idle).ToList())
            {
                drawings.Remove(id);
                Host.Children.Remove(drawing.Canvas);
            }
            if (drawings.Count == 0) cleaner.Stop();
        };
    }

    public Task<byte[]?> Draw(TabModel tab)
    {
        if (!drawings.TryGetValue(tab.Id, out var drawing))
        {
            drawings[tab.Id] = drawing = new() { Canvas = new Canvas { Background = Brushes.Black, ClipToBounds = true } };
            Host.Children.Add(drawing.Canvas);
            cleaner.Start();
        }
        drawing.Asked = DateTime.UtcNow;
        if (drawing.Last is { } last && DateTime.UtcNow - last.At < Fresh) return Task.FromResult<byte[]?>(last.Data);
        // Two computers viewing one tab get the same picture.
        return drawing.Work is { IsCompleted: false } busy ? busy : drawing.Work = Paint(tab, drawing);
    }

    private async Task<byte[]?> Paint(TabModel tab, Drawing drawing)
    {
        if (session.File is not { } file) return null;
        var (width, height) = file.CanvasSize(tab);
        string key = $"{width}x{height}|{modules.IsLive}|{modules.PicturesVersion}|{tab.Json.ToJsonString()}";
        if (key != drawing.Key)
        {
            (drawing.Key, drawing.Canvas.Width, drawing.Canvas.Height) = (key, width, height);
            drawing.Canvas.Children.Clear();
            int index = 0;
            foreach (var tile in tab.Tiles)
            {
                int position = index++;
                if (tile.IsHidden) continue;
                var view = new TileView(tile, tab, modules, position);
                Canvas.SetLeft(view, tile.X);
                Canvas.SetTop(view, tile.Y);
                drawing.Canvas.Children.Add(view);
            }
        }
        // Long enough for the new tiles to be laid out.
        await Dispatcher.UIThread.InvokeAsync(() => { }, DispatcherPriority.Background);
        if (drawing.Canvas.Bounds.Width <= 0) return null;
        double scale = Math.Min(1, LongestSide / Math.Max(width, height));
        try
        {
            var bitmap = new RenderTargetBitmap(new((int)Math.Ceiling(width * scale), (int)Math.Ceiling(height * scale)), new Vector(96 * scale, 96 * scale));
            bitmap.Render(drawing.Canvas);
            byte[] data = await Task.Run(() =>
            {
                using (bitmap)
                {
                    using var stream = new MemoryStream();
                    bitmap.Save(stream, new PngBitmapEncoderOptions());
                    return stream.ToArray();
                }
            });
            drawing.Last = (DateTime.UtcNow, data);
            return data;
        }
        catch (Exception e) when (e is InvalidOperationException or ArgumentException or ExternalException) { return null; }
    }
}
