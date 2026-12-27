using System.Text;
using System.Text.RegularExpressions;
using Relay.Core.Automation;

namespace Relay.Core.Gear;

/// <summary>What Shure gear says about itself when asked over its own discovery (SLP), and over its control port.</summary>
internal static partial class ShureScan
{
    public const int Port = 8427, ControlPort = 2202;
    public const string Group = "239.255.254.253";

    /// <summary>Asks for the name both ways: receivers know one, transmitters the other.</summary>
    public static readonly byte[] AskName = "< GET DEVICE_ID >\r\n< GET DEVICE_NAME >\r\n"u8.ToArray();

    private static readonly string[] Words =
        ["SHURE", "AXIENT", "ULX-D", "ULXD", "QLX-D", "QLXD", "SLX-D", "SLXD", "PSM", "P10T", "AD4", "ANX4", "ADTD", "ADTQ"];

    /// <summary>Asks everything in the group what it is.</summary>
    public static byte[] Probe(int id)
    {
        byte[] body = [0, 0, .. Sized("service:service-agent"), 0, 0, 0, 0, 0, 0];
        int length = 16 + body.Length;
        return [2, 1, 0, (byte)(length >> 8), (byte)length, 0x20, 0, 0, 0, 0, (byte)(id >> 8), (byte)id, 0, 2, (byte)'e', (byte)'n', .. body];

        static byte[] Sized(string text) => [(byte)(text.Length >> 8), (byte)text.Length, .. Encoding.ASCII.GetBytes(text)];
    }

    /// <summary>Null when the message isn't from Shure gear: other makers use the same discovery.</summary>
    public static FoundDevice? Read(byte[] data, string from)
    {
        if (data.Length < 16 || data[0] != 2 || data[1] is not (3 or 7 or 11)) return null;
        var values = Values(Attributes(data) ?? Encoding.ASCII.GetString([.. data.Select(b => b is >= 0x20 and <= 0x7E ? b : (byte)' ')]));
        string? Value(string key) => values.GetValueOrDefault(key) is { Length: > 0 } value ? value : null;
        string? name = Value("acn-uacn"), kind = Value("acn-fctn"), ddl = Value("device-description");
        var session = SessionPattern().Match(Value("csl-esta.dmp") ?? "");
        string? cid = Guid.TryParse(Value("cid")?.Trim('{', '}', '(', ')'), out var id) ? id.ToString().ToUpperInvariant() : null;
        string? model = Model(kind, name);
        bool isShure = cid is not null || session.Success || ddl is not null || model is not null || values.Keys.Any(k => k.StartsWith("acn-", StringComparison.Ordinal) || k.StartsWith("csl-esta.", StringComparison.Ordinal))
            || new[] { kind, name, ddl, Value("manufacturer"), Value("vendor") }.Any(v => v is not null && Words.Any(w => v.Contains(w, StringComparison.OrdinalIgnoreCase)));
        if (!isShure) return null;

        string sessionHost = session.Groups[1].Value is { Length: > 0 } host ? host : from;
        var found = new FoundDevice(DeviceProfile.Shure, name ?? kind ?? "Shure Device", new(from, ControlPort)) { Model = model ?? Short(kind), Identity = cid };
        // Saved under the names Relay for Mac gives them.
        if (cid is not null) found.Extra["shureDiscoveryCID"] = cid;
        if (name is not null) found.Extra["shureDiscoveryUACN"] = name;
        if (kind is not null) found.Extra["shureDiscoveryFCTN"] = kind;
        if (ddl?.IndexOf("tftp://", StringComparison.OrdinalIgnoreCase) is >= 0 and var at) found.Extra["shureDiscoveryDDLURL"] = ddl[at..].TrimEnd(';', ' ');
        if (session.Success && int.TryParse(session.Groups[2].Value, out int port) && port is > 0 and < 65536)
            (found.Extra["shureSdtHost"], found.Extra["shureSdtPort"], found.Extra["psmSessionHost"], found.Extra["psmSessionPort"]) = (sessionHost, port, sessionHost, port);
        return found;
    }

    [GeneratedRegex(@"esta\.sdt/([^:;/]*):(\d+)")]
    private static partial Regex SessionPattern();

    /// <summary>The part of the message that describes the device, or null when it isn't laid out as it should be.</summary>
    private static string? Attributes(byte[] data)
    {
        int at = 12;
        // An advert holds an address and its scopes first, a registration also a lifetime and a type.
        bool registers = data[1] != 11;
        if (!Skip() || (registers && (at += 3) > data.Length) || !Skip() || !Skip() || (registers && !Skip()) || at + 2 > data.Length) return null;
        int length = data[at] << 8 | data[at + 1];
        at += 2;
        return length > 0 && at + length <= data.Length ? Encoding.UTF8.GetString(data, at, length) : null;

        bool Skip()
        {
            if (at + 2 > data.Length) return false;
            at += 2 + (data[at] << 8 | data[at + 1]);
            return at <= data.Length;
        }
    }

    /// <summary>"(a=1),(b=2)", or the same without brackets.</summary>
    private static Dictionary<string, string> Values(string text)
    {
        var parts = BracketPattern().Matches(text).Select(m => m.Groups[1].Value).ToList();
        if (parts.Count == 0) parts = [.. text.Split(',')];
        var values = new Dictionary<string, string>();
        foreach (string part in parts)
            if (part.Split('=', 2) is [var key, var value] && key.Trim() is { Length: > 0 } name) values[name] = value.Trim();
        return values;
    }

    [GeneratedRegex(@"\(([^()]*)\)")]
    private static partial Regex BracketPattern();

    /// <summary>The most exact model any of the texts names, as "AD4" is part of "AD4Q".</summary>
    public static string? Model(params string?[] texts) => texts.Select(One).OfType<string>().MaxBy(m => m.Length);

    private static string? One(string? text)
    {
        string upper = (text ?? "").Trim().ToUpperInvariant();
        if (upper.Contains("PSM1000") || upper.Contains("PSM 1000")) return "P10T";
        if (upper.Contains("MCR AD") || upper.Contains("MCR_AD")) return "ANX4";
        if (upper.Contains("UXLD1") || upper.Contains("ULXD1")) return "ULXD4";
        if (upper.Contains("PSM 900") || upper.Contains("P9T")) return "PSM900";
        return DeviceProfile.ShureModels.Select(m => m.Id).OrderByDescending(m => m.Length).FirstOrDefault(upper.Contains);
    }

    private static string? Short(string? model) => model is null ? null : ModelEnd().Replace(model.Trim(), "");

    [GeneratedRegex("[-_][RT]X$", RegexOptions.IgnoreCase)]
    private static partial Regex ModelEnd();

    /// <summary>The name in what a device answered so far: "&lt; REP DEVICE_ID {MIC3.101   } &gt;" or "&lt; REPORT DEVICE_NAME IEM3.107 &gt;".</summary>
    public static string? Name(byte[] heard) => NamePattern().Matches(Encoding.UTF8.GetString(heard))
        .Select(m => m.Groups[1].Value.Trim('{', '}', ' ')).FirstOrDefault(n => n.Length > 0);

    [GeneratedRegex(@"<\s*REP(?:ORT)?\s+DEVICE_(?:ID|NAME)\s+(\{[^}]*\}|[^>]*?)\s*>")]
    private static partial Regex NamePattern();
}

internal static class KlangScan
{
    public const int Port = 9110;
    public const string NoName = "KLANG Processor";
    private const int Version = 60103, Technician = 40;

    /// <summary>The same request a connection starts with. It changes nothing on the processor.</summary>
    public static byte[] Probe(int replyPort, string uid) => new OscMessage("/KLANGfabrik/control/ConnectRequest", [replyPort, Version, Technician, "Relay Scan", uid]).ToBytes();

    /// <summary>Null when it isn't a processor, such as KLANG:app on an iPad, which answers too.</summary>
    public static FoundDevice? Read(byte[] data, string from)
    {
        FoundDevice? refused = null;
        foreach (var message in OscMessage.Parse(data))
        {
            if (message.Address is not ("/KLANGapp/control/UserInfo" or "/Ka/control/UserInfo")) continue;
            string Text(int i) => (message.Arguments.ElementAtOrDefault(i) as string ?? "").Trim();
            if (Text(0) == "Version Mismatch")
            {
                refused = new(DeviceProfile.Klang, NoName, new(from, Port)) { IsVague = true };
                continue;
            }
            if (message.Arguments.ElementAtOrDefault(2) is not int) continue;
            string product = Text(7), unit = Text(11), kos = Text(8);
            if (product.StartsWith("KLANG:app", StringComparison.OrdinalIgnoreCase)) return null;
            return new(DeviceProfile.Klang, unit.Length > 0 ? unit : product.Length > 0 ? product : NoName, new(from, Port))
            {
                Detail = string.Join(" · ", new[] { product, kos.Length > 0 ? $"KOS {kos}" : "" }.Where(t => t.Length > 0)),
                Identity = Text(4) is { Length: > 0 } serial ? serial : null, OwnAddress = Text(5), ReportedName = unit.Length > 0 ? unit : null,
            };
        }
        return refused;
    }
}

internal static class BehringerScan
{
    public const int Port = 10023, WingPort = 2223;
    public static readonly byte[] Probe = new OscMessage("/xinfo", []).ToBytes(), WingProbe = new OscMessage("/?", []).ToBytes();

    /// <summary>An X32 or M32. Both answer "/xinfo" with their address, name, model and version.</summary>
    public static FoundDevice? Read(byte[] data, string from)
    {
        foreach (var message in OscMessage.Parse(data))
        {
            if (message.Address is not ("/xinfo" or "/info") || message.Arguments.Count < 4) continue;
            string Text(int i) => (message.Arguments[i] as string ?? "").Trim();
            string model = Text(2).ToUpperInvariant(), name = Text(1);
            string? id = model.Contains("M32") ? "Midas_M32" : model.Contains("X32") ? "Behringer_X32" : null;
            if (id is null) continue;
            if (name.Length == 0 || name.Equals("osc-server", StringComparison.OrdinalIgnoreCase)) name = DeviceProfile.ConsoleModels.First(m => m.Id == id).Name;
            return new(DeviceProfile.Console, name, new(from, Port)) { Model = id };
        }
        return null;
    }

    /// <summary>"WING,10.0.0.50,FOH Wing,WING,SN12345,3.0.6"</summary>
    public static FoundDevice? ReadWing(byte[] data, string from) => OscMessage.Parse(data)
        .Where(m => m.Address == "/?").Select(m => (m.Arguments.FirstOrDefault() as string)?.Split(',')).FirstOrDefault(p => p is { Length: >= 4 }) is { } parts && parts[2].Trim() is { Length: > 0 } name
        ? new(DeviceProfile.Console, name, new(from, WingPort)) { Model = "Behringer_Wing" } : null;
}

/// <summary>Allen &amp; Heath consoles all listen on one port, so they're told apart by what they answer to.</summary>
internal static class AllenHeathScan
{
    public const int Port = 51325, SurfacePort = 51328;
    public const byte Input97 = 0x60, Input1 = 0, Input48Mute = 0x2F;
    private static readonly byte[] Header = [0xF0, 0, 0, 0x1A, 0x50, 0x10, 1, 0], QuHeader = [0xF0, 0, 0, 0x1A, 0x50, 0x11, 1, 0];

    /// <summary>Asks for the name of input 97, which only a dLive has, and then of input 1, on every MIDI channel it could use.</summary>
    public static readonly byte[] NameProbe = [.. from note in new[] { Input97, Input1 } from channel in Enumerable.Range(0, 12) from b in (byte[])[.. Header, (byte)channel, 1, note, 0xF7] select b];

    /// <summary>Asks whether input 1 is muted, on every MIDI channel.</summary>
    public static readonly byte[] MuteProbe = [.. Enumerable.Range(0, 16).SelectMany(channel => AskMute(channel, 0))];

    public static readonly byte[] QuProbe = [0xF0, 0, 0, 0x1A, 0x50, 0x11, 1, 0, 0x7F, 0x10, 0, 0xF7];

    /// <summary>The 7F at the end is what makes this a question. With 00 there it would switch the mute.</summary>
    public static byte[] AskMute(int channel, byte input)
    {
        byte status = (byte)(0xB0 | channel);
        return [status, 0x63, 0, status, 0x62, input, status, 0x60, 0x7F];
    }

    /// <summary>The names it answered with: which input, its name, and the MIDI channel that worked.</summary>
    public static IEnumerable<(byte Input, string Name, int Channel)> Names(byte[] heard) =>
        from m in SysEx(heard) where m.Length >= 12 && m.AsSpan().StartsWith(Header) && m[8] <= 11 && m[9] == 2
        select (m[10], Encoding.UTF8.GetString(m, 11, m.Length - 12).Trim('\0', ' '), (int)m[8]);

    public static string DLiveName(string? reported, string usual) => reported is { Length: >= 3 } && !reported.All(char.IsAsciiDigit) ? reported : usual;

    /// <summary>The MIDI channel on which it said whether this input is muted.</summary>
    public static int? MuteChannel(byte[] heard, byte input)
    {
        int status = 0, first = -1;
        bool inSysEx = false;
        var asked = new Dictionary<int, (int High, int Low)>();
        foreach (byte b in heard)
        {
            if (inSysEx) inSysEx = b != 0xF7;
            // These can come in the middle of anything.
            else if (b >= 0xF8) { }
            else if (b >= 0x80) (inSysEx, status, first) = (b == 0xF0, b < 0xF0 ? b : 0, -1);
            else if (status is >= 0xC0 and < 0xE0 or 0) { }
            else if (first < 0) first = b;
            else
            {
                int channel = status & 0x0F;
                if (status >> 4 == 0xB)
                {
                    if (first == 0x63) asked[channel] = (b, -1);
                    else if (first == 0x62 && asked.TryGetValue(channel, out var high)) asked[channel] = (high.High, b);
                    else if (first == 0x06 && asked.GetValueOrDefault(channel, (-1, -1)) == (0, input)) return channel;
                }
                first = -1;
            }
        }
        return null;
    }

    /// <summary>An older Qu says which one it is.</summary>
    public static string? QuName(byte[] heard) => SysEx(heard).FirstOrDefault(m => m.Length >= 10 && m.AsSpan().StartsWith(QuHeader)) is not { } reply ? null
        : reply[9..Math.Min(16, reply.Length - 1)].Select(b => b switch { 1 => "Qu-16", 2 => "Qu-24", 3 => "Qu-32", 4 => "Qu-Pac", 5 => "Qu-SB", _ => null }).FirstOrDefault(n => n is not null) ?? "Qu Console";

    private static IEnumerable<byte[]> SysEx(byte[] heard)
    {
        int start = -1;
        for (int i = 0; i < heard.Length; i++)
        {
            if (heard[i] == 0xF0) start = i;
            else if (heard[i] == 0xF7 && start >= 0)
            {
                yield return heard[start..(i + 1)];
                start = -1;
            }
        }
    }
}

internal static partial class YamahaScan
{
    public const int Port = 49280, OscPort = 49900;

    /// <summary>The name comes first, so it's there by the time the product is.</summary>
    public static readonly byte[] Probe = "devinfo devicename\ndevinfo productname\n"u8.ToArray();

    [GeneratedRegex("""^(OK|ERROR)\w*[ ]devinfo[ ](\w+)(?:[ ]+(?:"([^"]*)"|(\S+)))?""", RegexOptions.Multiline)]
    private static partial Regex Line();

    private static IEnumerable<Match> Lines(byte[] heard)
    {
        string text = Encoding.UTF8.GetString(heard);
        // The last line may still be on its way.
        return Line().Matches(text[..(text.LastIndexOf('\n') + 1)]);
    }

    public static bool HasAnswered(byte[] heard) => Lines(heard).Any(m => m.Groups[2].Value == "productname");

    public static FoundDevice? Read(byte[] heard, string from)
    {
        string Value(string key) => Lines(heard).Where(m => m.Groups[1].Value == "OK" && m.Groups[2].Value == key).Select(m => (m.Groups[3].Value + m.Groups[4].Value).Trim()).LastOrDefault() ?? "";
        string product = Value("productname"), name = Value("devicename");
        return Family(product) is not { } model ? null
            : new(DeviceProfile.Console, name.Length > 0 ? name : $"Yamaha {product}", new(from, model == "Yamaha_CL_QL" ? Port : OscPort)) { Model = model };
    }

    /// <summary>Null for what isn't a console Relay knows, such as a stage box or a TF.</summary>
    public static string? Family(string product)
    {
        string name = product.ToUpperInvariant().Replace(" ", "");
        return name.StartsWith("DM7") || name.StartsWith("DM5") ? "Yamaha_DM7"
            : name.StartsWith("RIVAGE") || name.StartsWith("PM") || name.StartsWith("CS-R") || name.StartsWith("DSP-R") ? "Yamaha_Rivage"
            : name.Length > 2 && char.IsAsciiDigit(name[2]) && (name.StartsWith("CL") || name.StartsWith("QL")) ? "Yamaha_CL_QL" : null;
    }
}

internal static class SennheiserScan
{
    public static readonly byte[] Probe = """{"device":{"identity":{"product":null},"name":null}}"""u8.ToArray();

    /// <summary>The product and name it gave.</summary>
    public static (string? Product, string? Name)? Read(byte[] data)
    {
        try
        {
            if (System.Text.Json.Nodes.JsonNode.Parse(data) is not System.Text.Json.Nodes.JsonObject root || root.Obj("device") is not { } device) return null;
            return (Clean(device.Obj("identity")?.Str("product")), Clean(device.Str("name")));
        }
        catch (System.Text.Json.JsonException) { return null; }

        static string? Clean(string? text) => string.IsNullOrWhiteSpace(text) ? null : text.Trim();
    }

    public static string? Model(string? text)
    {
        string t = (text ?? "").ToUpperInvariant();
        bool Has(params string[] all) => all.All(t.Contains);
        return Has("EW-DX", "EM 4") ? "EW-DX EM 4 Dante" : Has("EW-DX", "EM 2", "DANTE") ? "EW-DX EM 2 Dante" : Has("EW-DX", "EM 2") ? "EW-DX EM 2"
            : Has("EM 6000") || Has("DIGITAL 6000") ? "EM 6000" : Has("SPECTERA") ? SennheiserModels.Spectera
            : Has("EW IEM", "G4") ? "EW IEM G4" : Has("SR IEM", "G4") ? "SR IEM G4" : Has("XSW IEM") || Has("XS WIRELESS IEM") ? "XSW IEM"
            : Has("2000 IEM") || Has("SR 2000") || Has("EK 2000") ? "2000 IEM" : Has("EK 300", "IEM") ? "EK 300 IEM G3"
            : Has("G4", "100") ? "EW G4 100" : Has("G4", "300") ? "EW G4 300" : Has("G4", "500") ? "EW G4 500" : Has("G4") ? "EW G4 300" : Has("G3") ? "EW G3" : null;
    }
}
