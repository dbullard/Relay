using System.Text.Json.Nodes;

namespace Relay.Core.Gear;

/// <summary>An address on the network, with the port that service usually listens on already filled in by whoever makes it.</summary>
public readonly record struct Endpoint(string Host, int Port)
{
    /// <summary>An IPv6 address needs brackets in a web address.</summary>
    private string UrlHost => Host.Contains(':') && !Host.StartsWith('[') ? $"[{Host}]" : Host;

    /// <summary>Null when the host can't be part of an address, such as one with a space in it.</summary>
    public Uri? Url(string path, string scheme = "http") =>
        Host.Length > 0 && Port is > 0 and < 65536 && Uri.TryCreate($"{scheme}://{UrlHost}:{Port}{path}", UriKind.Absolute, out var url) ? url : null;

    public override string ToString() => $"{Host}:{Port}";
}

/// <summary>Encrypts the passwords kept beside the addresses.</summary>
public interface ISecretBox
{
    /// <summary>Null when it can't be encrypted here; the password then lasts only until Relay closes.</summary>
    string? Seal(string secret);
    string? Open(string sealed_);
}

/// <summary>For computers with nowhere safe to keep a password, and for tests.</summary>
public sealed class NoSecretBox : ISecretBox
{
    public string? Seal(string secret) => null;
    public string? Open(string sealed_) => null;
}

/// <summary>A saved Resolume.</summary>
public sealed class ResolumeProfile(JsonObject json) : JsonModel(json)
{
    public string Name { get => Json.Str("name") ?? ""; set => Json["name"] = value; }
    public bool IsEnabled { get => Json.Bool("isEnabled") ?? true; set => Json["isEnabled"] = value; }

    public Endpoint Endpoint
    {
        get => new(Json.Obj("endpoint")?.Str("host") ?? "", Json.Obj("endpoint")?.Int("port") ?? 8080);
        set => Json["endpoint"] = new JsonObject { ["host"] = value.Host, ["port"] = value.Port };
    }

    public static ResolumeProfile Create(string name = "", string host = "127.0.0.1", int port = 8080) => new(new()
    {
        ["id"] = Relay.Core.Json.NewId(), ["name"] = name, ["isEnabled"] = true,
        ["endpoint"] = new JsonObject { ["host"] = host, ["port"] = port },
    });
}

/// <summary>A saved ProPresenter. Its password is kept apart from the rest, encrypted.</summary>
public sealed class ProPresenterProfile(JsonObject json) : JsonModel(json)
{
    public string Name { get => Json.Str("name") ?? ""; set => Json["name"] = value; }

    public Endpoint Endpoint
    {
        get => new(Json.Str("host") ?? "", Json.Int("port") ?? 1025);
        set => (Json["host"], Json["port"]) = (value.Host, value.Port);
    }

    /// <summary>"auto", "http" or "tcp".</summary>
    public string Transport { get => Json.Str("transportRaw") is "http" or "tcp" ? Json.Str("transportRaw")! : "auto"; set => Json["transportRaw"] = value; }

    public static ProPresenterProfile Create(string name = "", string host = "", int port = 1025) => new(new()
    {
        ["id"] = Relay.Core.Json.NewId(), ["name"] = name, ["host"] = host, ["port"] = port, ["transportRaw"] = "auto", ["password"] = "",
    });
}

/// <summary>
/// The gear this computer knows how to reach. It stays on this computer: a dashboard only holds the ids. The
/// file keeps each connection in the shape Relay for Mac saves it in, so the two apps can hand them to each other.
/// </summary>
public sealed class Connections
{
    private readonly string? path;
    private readonly ISecretBox box;
    private readonly JsonObject root;
    private readonly Dictionary<string, string> secrets = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>A connection was added, changed or removed.</summary>
    public event Action? Changed;

    /// <param name="path">Null keeps everything in memory.</param>
    public Connections(string? path = null, ISecretBox? box = null)
    {
        (this.path, this.box) = (path, box ?? new NoSecretBox());
        JsonObject? read = null;
        try { read = path is null ? null : JsonNode.Parse(File.ReadAllBytes(path)) as JsonObject; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Text.Json.JsonException) { }
        root = read ?? [];
        // The same starting point as the Mac: Resolume on this computer.
        if (root["resolume"] is null) root["resolume"] = new JsonArray(ResolumeProfile.Create("Localhost").Json);
    }

    public JsonArray List(string kind)
    {
        if (root.Arr(kind) is { } list) return list;
        var created = new JsonArray();
        root[kind] = created;
        return created;
    }

    /// <summary>Settings that aren't a list, such as which ProPresenter is the main one.</summary>
    public string? Value(string key) => root.Str(key);

    public void SetValue(string key, string? value)
    {
        if (value is null) root.Remove(key);
        else root[key] = value;
        Save();
    }

    public JsonObject? Settings(string key) => root.Obj(key);

    public void EditSettings(string key, Action<JsonObject> change)
    {
        if (root.Obj(key) is not { } group) root[key] = group = [];
        change(group);
        Save();
    }

    public IReadOnlyList<ResolumeProfile> Resolume => [.. List("resolume").OfType<JsonObject>().Select(o => new ResolumeProfile(o))];
    public IReadOnlyList<ProPresenterProfile> ProPresenter => [.. List("proPresenter").OfType<JsonObject>().Select(o => new ProPresenterProfile(o))];

    public IReadOnlyList<LightProfile> Lights => [.. List(LightProfile.Kind).OfType<JsonObject>().Select(o => new LightProfile(o))];
    public IReadOnlyList<CompanionProfile> Companions => [.. List(CompanionProfile.Kind).OfType<JsonObject>().Select(o => new CompanionProfile(o))];

    /// <summary>Mixers and wireless receivers.</summary>
    public IReadOnlyList<DeviceProfile> Devices => [.. List("devices").OfType<JsonObject>().Select(o => new DeviceProfile(o))];
    public DeviceProfile? Device(string? id) => id is null ? null : Devices.FirstOrDefault(d => Json.SameId(d.Id, id));

    /// <summary>The microphones and interface channels tiles measure.</summary>
    public IReadOnlyList<Audio.AudioInput> AudioInputs => [.. List(Audio.AudioInput.Kind).OfType<JsonObject>().Select(o => new Audio.AudioInput(o))];
    public Audio.AudioInput? AudioInput(string? id) => id is null ? null : AudioInputs.FirstOrDefault(i => Json.SameId(i.Id, id));

    /// <summary>The microphones and interface channels Live Transcription listens to.</summary>
    public IReadOnlyList<Speech.TranscriptionInput> TranscriptionInputs => [.. List(Speech.TranscriptionInput.Kind).OfType<JsonObject>().Select(o => new Speech.TranscriptionInput(o))];

    /// <summary>The Resolume with this id; with no id, the first one that's turned on.</summary>
    public ResolumeProfile? ResolumeFor(string? id) =>
        id is null ? Resolume.FirstOrDefault(p => p.IsEnabled) : Resolume.FirstOrDefault(p => Json.SameId(p.Id, id));

    /// <summary>The ProPresenter with this id; without one, the main one.</summary>
    public ProPresenterProfile? ProPresenterFor(string? id)
    {
        var all = ProPresenter;
        return all.FirstOrDefault(p => Json.SameId(p.Id, id)) ?? all.FirstOrDefault(p => Json.SameId(p.Id, Value("proPresenterActive"))) ?? all.FirstOrDefault();
    }

    /// <summary>Adds the connection, or replaces the one with its id.</summary>
    public void Put(string kind, JsonModel item)
    {
        var list = List(kind);
        int index = IndexOf(list, item.Id);
        // A node can only be in one place, and the caller may be holding one that's already here.
        var json = item.Json.Parent is null ? item.Json : (JsonObject)item.Json.DeepClone();
        if (index >= 0) list[index] = json;
        else list.Add(json);
        Save();
    }

    public void Remove(string kind, string id)
    {
        var list = List(kind);
        if (IndexOf(list, id) is var index and >= 0) list.RemoveAt(index);
        // Some have more than one, under their id with a word behind it.
        bool IsOf(string key) => key.Equals(id, StringComparison.OrdinalIgnoreCase) || key.StartsWith(id + ".", StringComparison.OrdinalIgnoreCase);
        foreach (string key in secrets.Keys.Where(IsOf).ToList()) secrets.Remove(key);
        if (root.Obj("secrets") is { } saved)
            foreach (string key in saved.Select(s => s.Key).Where(IsOf).ToList()) saved.Remove(key);
        Save();
    }

    private static int IndexOf(JsonArray list, string id)
    {
        for (int i = 0; i < list.Count; i++)
            if (list[i] is JsonObject o && Json.SameId(o.Str("id"), id)) return i;
        return -1;
    }

    public string Secret(string id)
    {
        if (secrets.TryGetValue(id, out var known)) return known;
        string secret = root.Obj("secrets")?.Str(id.ToUpperInvariant()) is { } saved ? box.Open(saved) ?? "" : "";
        return secrets[id] = secret;
    }

    public void SetSecret(string id, string secret)
    {
        if (Secret(id) == secret) return;
        secrets[id] = secret;
        if (root.Obj("secrets") is not { } saved) root["secrets"] = saved = [];
        if (secret.Length > 0 && box.Seal(secret) is { } text) saved[id.ToUpperInvariant()] = text;
        else saved.Remove(id.ToUpperInvariant());
        Save();
    }

    private void Save()
    {
        if (path is not null)
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                // Written beside the old file first, so losing power can't leave half a list.
                File.WriteAllText(path + ".new", root.ToJsonString(Json.Options));
                File.Move(path + ".new", path, true);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        Changed?.Invoke();
    }
}

/// <summary>
/// One connection for each address, shared by every tile that shows it, so the same gear on two tiles is asked
/// once. It starts with its first tile and stops with its last.
/// </summary>
public sealed class Shared<TKey, T>(Func<TKey, T> start) where TKey : notnull where T : IDisposable
{
    private readonly Dictionary<TKey, (T Value, int Holders)> open = [];

    public IEnumerable<T> Running => open.Values.Select(o => o.Value);

    /// <summary>The one that's open now, without holding it.</summary>
    public T? Peek(TKey key) => open.TryGetValue(key, out var found) ? found.Value : default;

    public Lease Hold(TKey key)
    {
        open[key] = open.TryGetValue(key, out var found) ? (found.Value, found.Holders + 1) : (start(key), 1);
        return new(this, key, open[key].Value);
    }

    public sealed class Lease(Shared<TKey, T> owner, TKey key, T value) : IDisposable
    {
        private bool released;
        public T Value => value;

        public void Dispose()
        {
            if (released) return;
            released = true;
            var (held, holders) = owner.open[key];
            if (holders > 1) owner.open[key] = (held, holders - 1);
            else
            {
                owner.open.Remove(key);
                held.Dispose();
            }
        }
    }
}
