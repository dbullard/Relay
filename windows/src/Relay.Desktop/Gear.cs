using System.Security.Cryptography;
using System.Text;
using Avalonia.Media.Imaging;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>Encrypts with a key only this Windows account has.</summary>
public sealed class WindowsSecretBox : ISecretBox
{
    /// <summary>Elsewhere, such as a developer's Mac, there's no such key, so nothing is written.</summary>
    public static ISecretBox Default() => OperatingSystem.IsWindows() ? new WindowsSecretBox() : new NoSecretBox();

    public string? Seal(string secret)
    {
        if (!OperatingSystem.IsWindows()) return null;
        try { return Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(secret), null, DataProtectionScope.CurrentUser)); }
        catch (CryptographicException) { return null; }
    }

    public string? Open(string sealed_)
    {
        if (!OperatingSystem.IsWindows()) return null;
        try { return Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(sealed_), null, DataProtectionScope.CurrentUser)); }
        catch (Exception e) when (e is CryptographicException or FormatException) { return null; }
    }
}

/// <summary>Everything the open dashboard is connected to besides Planning Center. Tiles hold what they show and let go when they close.</summary>
public sealed class Gear
{
    private readonly Dictionary<string, Task<Bitmap?>> pictures = [];

    public Connections Connections { get; }
    public GearNetwork Network { get; }
    public Shared<(Endpoint Endpoint, double Interval), ResolumeMonitor> Resolume { get; }
    public Shared<ProPresenterMonitor.Key, ProPresenterMonitor> ProPresenter { get; }

    /// <summary>What each tile last showed in Live Mode, kept on screen after it ends.</summary>
    public Dictionary<ProPresenterMonitor.Key, ProPresenterState> Paused { get; } = [];

    public Gear(Connections connections, GearNetwork? network = null)
    {
        (Connections, Network) = (connections, network ?? new());
        Resolume = new(k => new(k.Endpoint, k.Interval, Network));
        ProPresenter = new(k => new(k, Network));
    }

    public static Gear Default() => new(new(Path.Combine(AppSettings.Folder, "connections.json"), WindowsSecretBox.Default()));

    public double ProPresenterInterval => Connections.Settings("proPresenterSettings")?.Num("pollInterval") is { } s ? Math.Clamp(s, 0.1, 10) : 0.5;

    /// <summary>A picture from gear, loaded once for each version of it. Null until it's here, and when there isn't one.</summary>
    public Bitmap? Picture(Endpoint endpoint, string? path, string? version)
    {
        if (path is null) return null;
        string key = $"{endpoint}{path}|{version}";
        if (!pictures.TryGetValue(key, out var task))
        {
            // Clips come and go all day; the ones not on screen load again if they return.
            if (pictures.Count >= 200) pictures.Clear();
            pictures[key] = task = Load(endpoint, path);
        }
        return task.IsCompletedSuccessfully ? task.Result : null;
    }

    private async Task<Bitmap?> Load(Endpoint endpoint, string path)
    {
        try { return Decode(await Network.Send(HttpMethod.Get, endpoint, path, TimeSpan.FromSeconds(4), default)); }
        catch (GearException) { return null; }
    }

    public static Bitmap? Decode(byte[]? data)
    {
        if (data is not { Length: > 0 }) return null;
        try { return new Bitmap(new MemoryStream(data)); }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or IOException) { return null; }
    }
}
