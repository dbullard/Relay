using System.Security.Cryptography;
using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>
/// Pictures on shared tabs. A path only means something on the computer it came from, so shared tabs name a
/// picture by its contents and every computer keeps its own copy under that name.
/// </summary>
public sealed class SharedFiles(string folder)
{
    private readonly Dictionary<string, (DateTime Changed, long Length, string Id)> known = [];
    private readonly Dictionary<string, string> paths = [];
    private readonly Dictionary<string, (int Tries, DateTimeOffset Next)> missing = [];
    private bool isFetching;

    /// <summary>A picture arrived from another computer.</summary>
    public event Action? Arrived;

    public static string IdOf(byte[] data) => Convert.ToHexStringLower(SHA256.HashData(data));
    private static bool IsId(string? id) => id is { Length: 64 } && id.All(char.IsAsciiHexDigit);

    /// <summary>The copy kept here, if it has arrived.</summary>
    public string? Copy(string? id) => IsId(id) && Path.Combine(folder, id!.ToLowerInvariant()) is var path && File.Exists(path) ? path : null;

    /// <summary>The file with this id: one chosen here, or the copy.</summary>
    public string? Find(string id) => !IsId(id) ? null : paths.TryGetValue(id.ToLowerInvariant(), out string? path) && Id(path) == id.ToLowerInvariant() ? path : Copy(id);

    private string? Id(string path)
    {
        try
        {
            var info = new FileInfo(path);
            if (!info.Exists) return null;
            if (known.TryGetValue(path, out var seen) && seen.Changed == info.LastWriteTimeUtc && seen.Length == info.Length) return seen.Id;
            using var stream = info.OpenRead();
            string id = Convert.ToHexStringLower(SHA256.HashData(stream));
            known[path] = (info.LastWriteTimeUtc, info.Length, id);
            paths[id] = path;
            return id;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException) { return null; }
    }

    /// <summary>
    /// Gives the pictures chosen on this computer the id others ask for them by. A path from another computer
    /// isn't here, so the id that came with it stays. True when any changed.
    /// </summary>
    public bool Stamp(JsonObject tab)
    {
        bool changed = false;
        foreach (var (settings, path, field) in Pictures(tab))
        {
            string? current = settings.Str(field);
            if (path is not { Length: > 0 } || !Path.IsPathFullyQualified(path) || Id(path) is not { } id || current == id) continue;
            // Another file under the same path here isn't the picture that was shared.
            if (!string.IsNullOrEmpty(current) && !paths.ContainsKey(current)) continue;
            settings[field] = id;
            changed = true;
        }
        return changed;
    }

    /// <summary>Asks for the pictures that aren't here, less and less often while nobody has them.</summary>
    public async Task FetchMissing(IEnumerable<JsonObject> tabs, Func<string, Task<byte[]?>> fetch, DateTimeOffset now)
    {
        if (isFetching) return;
        isFetching = true;
        try
        {
            var wanted = tabs.SelectMany(Pictures).Select(p => p.Settings.Str(p.Field)?.ToLowerInvariant()).Where(IsId).Distinct().Where(id => Find(id!) is null).ToList();
            foreach (string? id in wanted)
            {
                if (missing.TryGetValue(id!, out var last) && now < last.Next) continue;
                if (await fetch(id!) is { } data && Keep(id!, data))
                {
                    missing.Remove(id!);
                    Arrived?.Invoke();
                    continue;
                }
                int tries = last.Tries + 1;
                missing[id!] = (tries, now + TimeSpan.FromSeconds(tries switch { 1 => 2, 2 => 5, 3 => 10, _ => 30 }));
            }
        }
        finally { isFetching = false; }
    }

    private bool Keep(string id, byte[] data)
    {
        string path = Path.Combine(folder, id), temp = path + ".saving";
        try
        {
            Directory.CreateDirectory(folder);
            File.WriteAllBytes(temp, data);
            File.Move(temp, path, overwrite: true);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    private static IEnumerable<(JsonObject Settings, string? Path, string Field)> Pictures(JsonObject tab)
    {
        foreach (var kind in TabMerge.Tiles(tab).SelectMany(t => (t.Arr("modules") ?? []).OfType<JsonObject>()).Select(m => m.Obj("kind")).OfType<JsonObject>())
        {
            if (kind.Str("type") == "image" && kind.Obj("image") is { } image) yield return (image, image.Str("cachedFilePath"), "relayFileHash");
            if (kind.Str("type") == "person" && kind.Obj("person") is { } person) yield return (person, person.Str("backgroundImageName"), "relayBackgroundImageHash");
            if (kind.Str("type") == "document" && kind.Obj("document") is { } document)
                yield return (document, document.Str("cachedFilePath") ?? document.Str("filePath"), "relayFileHash");
        }
    }
}
