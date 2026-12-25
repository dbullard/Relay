using System.Security.Cryptography;
using System.Text.Json;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>
/// What this PC remembers about sharing. It stays on this PC, not with a Windows account that moves between
/// computers, because two computers with one identity couldn't tell each other apart.
/// </summary>
public sealed class LinkStore : ILinkStore
{
    public const int UsualPort = 38475;

    private sealed class Saved
    {
        public string DeviceId { get; set; } = Json.NewId();
        public bool IsOn { get; set; } = true;
        public int Port { get; set; } = UsualPort;
        public List<LinkedComputer> Computers { get; set; } = [];
        public HashSet<string> ViewOnlyTabs { get; set; } = [];
    }

    private readonly string? folder;
    private readonly Saved saved;
    private readonly Dictionary<string, byte[]> secrets;

    /// <param name="folder">Null keeps everything in memory, for tests.</param>
    public LinkStore(string? folder)
    {
        this.folder = folder;
        saved = Read<Saved>(SettingsFile, protect: false) ?? new();
        saved.Computers ??= [];
        saved.ViewOnlyTabs ??= [];
        secrets = Read<Dictionary<string, byte[]>>(SecretsFile, protect: true) ?? [];
        Save();
    }

    public static string DefaultFolder { get; } = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Relay");

    private string? SettingsFile => folder is null ? null : Path.Combine(folder, "sharing.json");
    private string? SecretsFile => folder is null ? null : Path.Combine(folder, "sharing-keys.dat");

    public string DeviceId => saved.DeviceId;
    public string DeviceName { get; init; } = Environment.MachineName;
    public ISet<string> ViewOnlyTabs => saved.ViewOnlyTabs;
    public bool IsOn { get => saved.IsOn; set { saved.IsOn = value; Save(); } }
    public int Port { get => saved.Port is >= 1024 and <= 65535 ? saved.Port : UsualPort; set { saved.Port = value; Save(); } }
    public IReadOnlyDictionary<string, LinkedComputer> Computers => saved.Computers.GroupBy(c => c.DeviceId).ToDictionary(g => g.Key, g => g.Last());

    public void Save(LinkedComputer computer)
    {
        saved.Computers.RemoveAll(c => c.DeviceId == computer.DeviceId);
        saved.Computers.Add(computer);
        Save();
    }

    public void Forget(string deviceId)
    {
        saved.Computers.RemoveAll(c => c.DeviceId == deviceId);
        Save();
    }

    public byte[]? Secret(string deviceId) => secrets.GetValueOrDefault(deviceId);

    public void SetSecret(string deviceId, byte[]? secret)
    {
        if (secret is null) secrets.Remove(deviceId);
        else secrets[deviceId] = secret;
        Write(SecretsFile, secrets, protect: true);
    }

    public void Save() => Write(SettingsFile, saved, protect: false);

    private static T? Read<T>(string? path, bool protect) where T : class
    {
        if (path is null || (protect && !OperatingSystem.IsWindows())) return null;
        try
        {
            byte[] data = File.ReadAllBytes(path);
            if (protect && OperatingSystem.IsWindows()) data = ProtectedData.Unprotect(data, null, DataProtectionScope.CurrentUser);
            return JsonSerializer.Deserialize<T>(data);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException or JsonException) { return null; }
    }

    /// <summary>
    /// Keys are only written where Windows can encrypt them. Elsewhere, such as a developer's Mac, a link lasts
    /// until Relay closes, and so it does when the disk is full.
    /// </summary>
    private static void Write<T>(string? path, T value, bool protect)
    {
        if (path is null || (protect && !OperatingSystem.IsWindows())) return;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            byte[] data = JsonSerializer.SerializeToUtf8Bytes(value);
            if (protect && OperatingSystem.IsWindows()) data = ProtectedData.Protect(data, null, DataProtectionScope.CurrentUser);
            File.WriteAllBytes(path + ".saving", data);
            File.Move(path + ".saving", path, overwrite: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException) { }
    }
}
