using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Relay.Core;

public sealed class DashboardFileException(string message, Exception? inner = null) : Exception(message, inner);

/// <summary>A Relay dashboard (<c>.relay</c>): the same file Relay for Mac opens and saves.</summary>
public sealed class DashboardFile
{
    public const int CurrentVersion = 5;
    public JsonObject Root { get; }

    private DashboardFile(JsonObject root) => Root = root;

    public IReadOnlyList<TabModel> Tabs => TabArray.OfType<JsonObject>().Select(t => new TabModel(t)).ToList();
    public JsonArray TabArray => (JsonArray)Root["tabs"]!;

    /// <summary>Saved by a version of Relay whose file format this app hasn't seen.</summary>
    public bool IsNewer => (Root.Int("version") ?? 1) > CurrentVersion;

    public int SelectedTabIndex
    {
        get => Math.Clamp(Root.Int("selectedTabIndex") ?? 0, 0, Math.Max(0, TabArray.Count - 1));
        set => Root["selectedTabIndex"] = value;
    }

    public (double Width, double Height) CanvasSize(TabModel tab) =>
        tab.CanvasSize
        ?? (Root.Pair("canvasSize") is { A: > 0, B: > 0 } a ? a
            : Root.Pair("referenceCanvasSize") is { A: > 0, B: > 0 } b ? b
            : (1920, 1080));

    public static DashboardFile CreateNew(double width = 1920, double height = 1080) => new(new JsonObject
    {
        ["version"] = CurrentVersion,
        ["tabs"] = new JsonArray(TabModel.Create("Tab 1")),
        ["rosters"] = new JsonArray(),
        ["selectedTabIndex"] = 0,
        ["canvasGuides"] = new JsonArray(),
        ["canvasSize"] = Json.Pair(width, height),
        ["referenceCanvasSize"] = Json.Pair(width, height),
    });

    public static DashboardFile Parse(ReadOnlySpan<byte> utf8)
    {
        JsonNode? node;
        try
        {
            if (utf8.StartsWith(Encoding.UTF8.Preamble)) utf8 = utf8[Encoding.UTF8.Preamble.Length..];
            // A repeated key is refused here; otherwise it would fail later, in the middle of a service.
            node = JsonNode.Parse(utf8, documentOptions: new JsonDocumentOptions { MaxDepth = 256, AllowDuplicateProperties = false });
        }
        catch (Exception e) when (e is JsonException or ArgumentException or InvalidOperationException)
        {
            throw new DashboardFileException("This isn't a Relay dashboard, or the file is damaged.", e);
        }
        if (node is not JsonObject root || root["tabs"] is not JsonArray tabs || !tabs.OfType<JsonObject>().Any())
            throw new DashboardFileException("This isn't a Relay dashboard: it has no tabs.");
        var file = new DashboardFile(root);
        foreach (var tile in file.Tabs.SelectMany(t => t.Tiles).ToList()) UpgradeLegacyTile(tile.Json);
        return file;
    }

    /// <summary>
    /// Tiles from before modules kept a person or clock on the tile itself. Relay for Mac turns those into
    /// modules when it opens the file; this does the same.
    /// </summary>
    private static void UpgradeLegacyTile(JsonObject tile)
    {
        if (tile.Arr("modules") is { Count: > 0 } || tile.Obj("shureChannelSelection") is not null) return;
        string? type = tile.Str("kind") ?? tile.Obj("kind")?.Str("type");
        JsonObject kind;
        switch (type?.ToLowerInvariant())
        {
            case "time":
                kind = new JsonObject { ["type"] = "time" };
                break;
            case "person" when tile.Obj("kind")?.Obj("person") is { } person:
                kind = new JsonObject { ["type"] = "person", ["person"] = person.DeepClone() };
                break;
            case "pcoplaceholder" or "pcorundown":
                kind = new JsonObject { ["type"] = "pcoRundown" };
                break;
            default:
                return;
        }
        tile["modules"] = new JsonArray(new JsonObject
        {
            ["id"] = Json.NewId(), ["kind"] = kind, ["order"] = 0, ["paddingTop"] = 0.0, ["paddingBottom"] = 0.0,
        });
        tile["kind"] = new JsonObject { ["type"] = "empty" };
    }

    public static DashboardFile Load(string path)
    {
        byte[] bytes;
        try { bytes = File.ReadAllBytes(path); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new DashboardFileException($"Relay couldn't read {Path.GetFileName(path)}. {e.Message}", e);
        }
        return Parse(bytes);
    }

    public byte[] ToBytes() => JsonSerializer.SerializeToUtf8Bytes(Root, Json.Options);

    /// <summary>Writes beside the file and swaps it in, so a crash or full disk never leaves half a dashboard.</summary>
    public void Save(string path)
    {
        string temp = path + ".saving";
        try
        {
            using (var stream = new FileStream(temp, FileMode.Create, FileAccess.Write))
            {
                stream.Write(ToBytes());
                stream.Flush(flushToDisk: true);
            }
            File.Move(temp, path, overwrite: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            try { File.Delete(temp); } catch (Exception d) when (d is IOException or UnauthorizedAccessException) { }
            throw new DashboardFileException($"Relay couldn't save {Path.GetFileName(path)}. {e.Message}", e);
        }
    }

    public DashboardFile Copy() => new((JsonObject)Root.DeepClone());
}
