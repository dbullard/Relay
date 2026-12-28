using System.Runtime.InteropServices;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>Draws PDF pages with PDFium, the engine in Chrome.</summary>
internal static partial class Pdf
{
    private const string Library = "pdfium";
    private const int Annotations = 1, White = -1;

    [LibraryImport(Library)] private static partial void FPDF_InitLibrary();
    [LibraryImport(Library)] private static partial nint FPDF_LoadMemDocument64(nint data, nuint size, nint password);
    [LibraryImport(Library)] private static partial void FPDF_CloseDocument(nint document);
    [LibraryImport(Library)] private static partial int FPDF_GetPageCount(nint document);
    [LibraryImport(Library)] private static partial nint FPDF_LoadPage(nint document, int index);
    [LibraryImport(Library)] private static partial void FPDF_ClosePage(nint page);
    [LibraryImport(Library)] private static partial float FPDF_GetPageWidthF(nint page);
    [LibraryImport(Library)] private static partial float FPDF_GetPageHeightF(nint page);
    [LibraryImport(Library)] private static partial nint FPDFBitmap_CreateEx(int width, int height, int format, nint first, int stride);
    [LibraryImport(Library)] private static partial void FPDFBitmap_FillRect(nint bitmap, int left, int top, int width, int height, uint color);
    [LibraryImport(Library)] private static partial void FPDFBitmap_Destroy(nint bitmap);
    [LibraryImport(Library)] private static partial void FPDF_RenderPageBitmap(nint bitmap, nint page, int x, int y, int width, int height, int rotate, int flags);

    // PDFium does one thing at a time.
    private static readonly Lock Turn = new();
    private static bool started;

    private static T? With<T>(byte[] file, Func<nint, T?> use) where T : class
    {
        lock (Turn)
        {
            if (!started) FPDF_InitLibrary();
            started = true;
            var pinned = GCHandle.Alloc(file, GCHandleType.Pinned);
            try
            {
                nint document = FPDF_LoadMemDocument64(pinned.AddrOfPinnedObject(), (nuint)file.Length, 0);
                if (document == 0) return null;
                try { return use(document); }
                finally { FPDF_CloseDocument(document); }
            }
            finally { pinned.Free(); }
        }
    }

    /// <summary>How many pages there are. Null when it isn't a PDF, or needs a password.</summary>
    public static int? Pages(byte[] file) => With(file, d => FPDF_GetPageCount(d) is > 0 and var n ? (object)n : null) as int?;

    /// <summary>One page, as large as fits in the size asked for.</summary>
    public static Bitmap? Page(byte[] file, int index, double width, double height) => With(file, document =>
    {
        nint page = FPDF_LoadPage(document, Math.Clamp(index, 0, Math.Max(0, FPDF_GetPageCount(document) - 1)));
        if (page == 0) return null;
        try
        {
            double w = FPDF_GetPageWidthF(page), h = FPDF_GetPageHeightF(page);
            if (!(w > 0 && h > 0)) return null;
            double scale = Math.Min(width / w, height / h);
            int across = Math.Clamp((int)Math.Round(w * scale), 1, 4096), down = Math.Clamp((int)Math.Round(h * scale), 1, 4096);
            var image = new WriteableBitmap(new(across, down), new(96, 96), PixelFormat.Bgra8888, AlphaFormat.Opaque);
            using var pixels = image.Lock();
            nint bitmap = FPDFBitmap_CreateEx(across, down, 4, pixels.Address, pixels.RowBytes);
            if (bitmap == 0) return null;
            FPDFBitmap_FillRect(bitmap, 0, 0, across, down, unchecked((uint)White));
            FPDF_RenderPageBitmap(bitmap, page, 0, 0, across, down, 0, Annotations);
            FPDFBitmap_Destroy(bitmap);
            return (Bitmap)image;
        }
        finally { FPDF_ClosePage(page); }
    });
}

/// <summary>The PDFs behind Document tiles. A Word document is turned into one when it's chosen.</summary>
public sealed class Documents
{
    private readonly Dictionary<string, (DateTime Written, Task<byte[]?> Data)> files = [];
    private readonly Dictionary<(string Path, DateTime Written, int Page, int Width, int Height), Task<Bitmap?>> pages = [];

    public static string Folder => Path.Combine(AppSettings.Folder, "Documents");

    /// <summary>The chosen document, wherever it can still be found.</summary>
    public static string? Find(System.Text.Json.Nodes.JsonObject settings) =>
        new[] { settings.Str("cachedFilePath"), settings.Str("filePath") }.FirstOrDefault(p => !string.IsNullOrEmpty(p) && System.IO.File.Exists(p));

    public Task<Bitmap?> Page(string path, int index, Size size)
    {
        var written = System.IO.File.GetLastWriteTimeUtc(path);
        if (!files.TryGetValue(path, out var file) || file.Written != written) files[path] = file = (written, Task.Run(() => Read(path)));
        var key = (path, written, index, (int)size.Width, (int)size.Height);
        if (pages.TryGetValue(key, out var page)) return page;
        if (pages.Count >= 40) pages.Clear();
        return pages[key] = Task.Run(async () => await file.Data is { } data ? Pdf.Page(data, index, size.Width, size.Height) : null);
    }

    private static byte[]? Read(string path)
    {
        try { return System.IO.File.ReadAllBytes(path); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    public sealed record Imported(string Path, string Name, int Pages, byte[]? Picture);

    /// <summary>Copies the document into Relay's own folder, so it stays when the original moves.</summary>
    /// <exception cref="IOException">It couldn't be read, or isn't a document Relay can show. The message says which.</exception>
    public static async Task<Imported> Import(string source, string? folder = null)
    {
        folder ??= Folder;
        byte[] data = Read(source) ?? throw new IOException("That document couldn't be opened.");
        switch (Path.GetExtension(source).ToLowerInvariant())
        {
            case ".docx" or ".docm" or ".doc":
                try { data = await WordPages.Pdf(data); }
                catch (InvalidDataException e) when (e.InnerException is NotSupportedException && data is [0xD0, 0xCF, ..]) { throw new IOException("Relay can't open documents made before Word 97. Save it as .docx or PDF in Word first."); }
                catch (InvalidDataException) { throw new IOException("Relay can't open that Word document. If it has a password, take it off, or save it as a PDF."); }
                break;
        }
        if (Pdf.Pages(data) is not { } count) throw new IOException("That document isn't a PDF Relay can open. Save it as a PDF without a password first.");
        Directory.CreateDirectory(folder);
        string saved = Path.Combine(folder, $"{Json.NewId()}.pdf");
        System.IO.File.WriteAllBytes(saved, data);
        return new(saved, Path.GetFileName(source), count, Snapshot(data, 0));
    }

    /// <summary>A picture of the page, kept in the dashboard for computers that don't have the document.</summary>
    public static byte[]? Snapshot(byte[] data, int page)
    {
        if (Pdf.Page(data, page, 1000, 1000) is not { } image) return null;
        using var stream = new MemoryStream();
        image.Save(stream, new PngBitmapEncoderOptions());
        return stream.ToArray();
    }

    public static byte[]? Snapshot(string path, int page) => Read(path) is { } data ? Snapshot(data, page) : null;
}

/// <summary>One page of a PDF.</summary>
public sealed class DocumentView : Panel
{
    private readonly ModuleContext context;
    private readonly string? path;
    private readonly int page;
    private readonly byte[]? snapshot;
    private readonly Image image = new() { Stretch = Stretch.Uniform };
    private Size drawn;

    public DocumentView(ModuleModel module, ModuleContext context)
    {
        this.context = context;
        var s = module.Settings;
        (path, page) = (Documents.Find(s), Math.Max(0, s.Int("selectedPageIndex") ?? 0));
        if (s.Str("snapshotImageData") is { } text)
            try { snapshot = Convert.FromBase64String(text); }
            catch (FormatException) { }
        bool chosen = new[] { "cachedFilePath", "filePath", "fileBookmarkData", "relayFileHash" }.Any(k => !string.IsNullOrEmpty(s.Str(k)));
        if (path is not null) Children.Add(image);
        else if (Gear.Decode(snapshot) is { } picture) Children.Add(new Border { Padding = new(10), Child = new Image { Source = picture, Stretch = Stretch.Uniform } });
        else Children.Add(chosen ? ModuleViews.Unavailable("Document not found", "It may have been moved or renamed. Choose it again in this tile's settings.")
            : ModuleViews.Unavailable("No document chosen", "Choose a document in this tile's settings."));
        Avalonia.Automation.AutomationProperties.SetName(this, s.Str("displayName") ?? "Document");
        SizeChanged += (_, e) => Draw(e.NewSize);
    }

    private async void Draw(Size size)
    {
        // Twice the size, so it's still sharp with the canvas zoomed in or on a display at 200%.
        var wanted = new Size(Math.Round(size.Width * 2), Math.Round(size.Height * 2));
        if (path is null || wanted == drawn || wanted.Width < 1 || wanted.Height < 1) return;
        drawn = wanted;
        var picture = await context.Documents.Page(path, page, wanted);
        if (drawn != wanted) return;
        if (picture is not null) image.Source = picture;
        else
        {
            Children.Clear();
            Children.Add(ModuleViews.Unavailable("Document can't be shown", "Choose it again in this tile's settings."));
        }
    }
}
