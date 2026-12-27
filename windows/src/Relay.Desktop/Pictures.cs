using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Runtime.Versioning;
using Avalonia;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Windows.Graphics.Imaging;

namespace Relay.Desktop;

/// <summary>
/// Opens picture files. HEIC, the format of iPhone photos, goes through Windows, which needs Microsoft's HEVC
/// extension for it. The format is patented, so Relay doesn't come with a decoder of its own.
/// </summary>
internal static class Pictures
{
    public const string NeedsHevc = "Windows can't open HEIC photos yet. Install HEVC Video Extensions from the Microsoft Store, or save the photo as a JPEG.";
    /// <summary>The names to offer when choosing a picture.</summary>
    public static readonly string[] Patterns = ["*.png", "*.jpg", "*.jpeg", "*.heic", "*.heif", "*.bmp", "*.gif", "*.webp"];

    /// <summary>Reads HEIC, no larger than asked. Tests set their own; there's none on other systems.</summary>
    public static Func<byte[], int, Task<Bitmap?>> ReadHeic { get; set; } =
        (data, most) => OperatingSystem.IsWindowsVersionAtLeast(10, 0, 17763) ? WindowsPictures.Read(data, most) : Task.FromResult<Bitmap?>(null);

    public static bool IsHeic(string path) => Path.GetExtension(path).ToLowerInvariant() is ".heic" or ".heif";

    /// <summary>Whether the data is HEIC, whatever its file is called: a box named "ftyp" with one of its brands.</summary>
    public static bool IsHeic(ReadOnlySpan<byte> data) =>
        data.Length > 12 && data[4..8].SequenceEqual("ftyp"u8) && (data[8..12].SequenceEqual("heic"u8) || data[8..12].SequenceEqual("heix"u8) || data[8..12].SequenceEqual("mif1"u8) || data[8..12].SequenceEqual("msf1"u8));

    /// <summary>A picture whose longer side is at most this long, or null when it can't be opened.</summary>
    public static async Task<Bitmap?> Open(string path, int most)
    {
        try
        {
            byte[] data = await File.ReadAllBytesAsync(path).ConfigureAwait(false);
            if (IsHeic(data)) return await ReadHeic(data, most).ConfigureAwait(false);
            var full = new Bitmap(new MemoryStream(data));
            double scale = (double)most / Math.Max(full.PixelSize.Width, full.PixelSize.Height);
            if (scale >= 1) return full;
            using (full) return full.CreateScaledBitmap(new(Math.Max(1, (int)(full.PixelSize.Width * scale)), Math.Max(1, (int)(full.PixelSize.Height * scale))));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException) { return null; }
    }
}

[SupportedOSPlatform("windows10.0.17763")]
internal static class WindowsPictures
{
    public static async Task<Bitmap?> Read(byte[] data, int most)
    {
        try
        {
            using var memory = new MemoryStream(data);
            var decoder = await BitmapDecoder.CreateAsync(memory.AsRandomAccessStream()).AsTask().ConfigureAwait(false);
            double scale = Math.Min(1, (double)most / Math.Max(1, Math.Max(decoder.PixelWidth, decoder.PixelHeight)));
            uint width = Math.Max(1, (uint)Math.Round(decoder.PixelWidth * scale)), height = Math.Max(1, (uint)Math.Round(decoder.PixelHeight * scale));
            // A phone held upright saves the photo on its side, with a note to turn it.
            var got = await decoder.GetPixelDataAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied,
                new BitmapTransform { ScaledWidth = width, ScaledHeight = height, InterpolationMode = Windows.Graphics.Imaging.BitmapInterpolationMode.Fant },
                ExifOrientationMode.RespectExifOrientation, ColorManagementMode.ColorManageToSRgb).AsTask().ConfigureAwait(false);
            byte[] pixels = got.DetachPixelData();
            if (decoder.OrientedPixelWidth != decoder.PixelWidth) (width, height) = (height, width);
            if (pixels.Length < width * height * 4) return null;
            var pinned = GCHandle.Alloc(pixels, GCHandleType.Pinned);
            try { return new Bitmap(PixelFormat.Bgra8888, AlphaFormat.Premul, pinned.AddrOfPinnedObject(), new((int)width, (int)height), new Vector(96, 96), (int)width * 4); }
            finally { pinned.Free(); }
        }
        // Windows says so with a COM error when it has no decoder, or the file is damaged.
        catch (Exception e) when (e is COMException or ArgumentException or InvalidOperationException or NotSupportedException or FileNotFoundException or IOException) { return null; }
    }
}
