using System.Buffers.Binary;
using System.Globalization;
using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Relay.Core.Automation;

/// <summary>What leaves this computer. Tests hand the runtime a stand-in, so they never reach real gear.</summary>
public interface IAutomationOutput
{
    /// <summary>False when the message couldn't be sent.</summary>
    Task<bool> SendOsc(string host, int port, byte[] message);

    /// <param name="destination">Null for the first destination.</param>
    bool SendMidi(byte[] message, int? destination);

    Task<(bool Sent, string Text)> SendHttp(HttpSend request);
}

public sealed record HttpSend(Uri Url, string Method, IReadOnlyList<(string Name, string Value)> Headers, string Body, double TimeoutSeconds);

/// <summary>An OSC message. Its arguments are int, float, string, bool, byte[], null, ulong (a time) or <see cref="Impulse"/>.</summary>
public sealed record OscMessage(string Address, IReadOnlyList<object?> Arguments)
{
    public sealed record Bang;
    public static readonly Bang Impulse = new();

    public byte[] ToBytes()
    {
        using var bytes = new MemoryStream();
        void Text(string text)
        {
            bytes.Write(Encoding.UTF8.GetBytes(text));
            do bytes.WriteByte(0); while (bytes.Length % 4 != 0);
        }
        void Number(uint value)
        {
            Span<byte> four = stackalloc byte[4];
            BinaryPrimitives.WriteUInt32BigEndian(four, value);
            bytes.Write(four);
        }
        Text(Address);
        Text("," + string.Concat(Arguments.Select(a => a switch
        {
            int => "i", float => "f", string => "s", true => "T", false => "F", byte[] => "b", ulong => "t", Bang => "I", _ => "N",
        })));
        foreach (object? argument in Arguments)
        {
            switch (argument)
            {
                case int i: Number((uint)i); break;
                case float f: Number(BitConverter.SingleToUInt32Bits(f)); break;
                case string s: Text(s); break;
                case ulong t: Number((uint)(t >> 32)); Number((uint)t); break;
                case byte[] blob:
                    Number((uint)blob.Length);
                    bytes.Write(blob);
                    while (bytes.Length % 4 != 0) bytes.WriteByte(0);
                    break;
            }
        }
        return bytes.ToArray();
    }

    /// <summary>The messages in a packet, which can be a bundle. Anything malformed is left out.</summary>
    public static IReadOnlyList<OscMessage> Parse(byte[] packet)
    {
        var found = new List<OscMessage>();
        Read(packet, found, 0);
        return found;
    }

    private static void Read(ReadOnlySpan<byte> data, List<OscMessage> found, int depth)
    {
        if (data.StartsWith("#bundle\0"u8))
        {
            if (depth > 8) return;
            data = data.Length >= 16 ? data[16..] : default;
            while (data.Length >= 4)
            {
                int size = BinaryPrimitives.ReadInt32BigEndian(data);
                if (size <= 0 || size > data.Length - 4) return;
                Read(data.Slice(4, size), found, depth + 1);
                data = data[(4 + size)..];
            }
            return;
        }
        if (Text(ref data) is not { } address || !address.StartsWith('/')) return;
        // Some senders leave out the type list when there are no arguments.
        string types = data.Length == 0 ? "," : Text(ref data) ?? "";
        if (!types.StartsWith(',')) return;
        var arguments = new List<object?>();
        foreach (char type in types.AsSpan(1))
        {
            int size = type switch { 'i' or 'f' or 'b' or 'c' or 'r' or 'm' => 4, 't' or 'h' or 'd' => 8, _ => 0 };
            if (data.Length < size) return;
            var value = data[..size];
            if (type is 's' or 'S')
            {
                if (Text(ref data) is not { } text) return;
                arguments.Add(text);
                continue;
            }
            data = data[size..];
            switch (type)
            {
                case 'i': arguments.Add(BinaryPrimitives.ReadInt32BigEndian(value)); break;
                case 'f': arguments.Add(BinaryPrimitives.ReadSingleBigEndian(value)); break;
                case 'd': arguments.Add((float)BinaryPrimitives.ReadDoubleBigEndian(value)); break;
                case 'h': arguments.Add((int)Math.Clamp(BinaryPrimitives.ReadInt64BigEndian(value), int.MinValue, int.MaxValue)); break;
                case 't': arguments.Add(BinaryPrimitives.ReadUInt64BigEndian(value)); break;
                case 'T': arguments.Add(true); break;
                case 'F': arguments.Add(false); break;
                case 'I': arguments.Add(Impulse); break;
                case 'b':
                    int length = BinaryPrimitives.ReadInt32BigEndian(value);
                    if (length < 0 || length > data.Length) return;
                    arguments.Add(data[..length].ToArray());
                    data = data[Math.Min(data.Length, length + 3 & ~3)..];
                    break;
                default: arguments.Add(null); break;
            }
        }
        found.Add(new(address, arguments));
    }

    private static string? Text(ref ReadOnlySpan<byte> data)
    {
        int end = data.IndexOf((byte)0);
        if (end < 0) return null;
        string text = Encoding.UTF8.GetString(data[..end]);
        data = data[Math.Min(data.Length, end + 4 & ~3)..];
        return text;
    }

    /// <summary>What an automation gets from the message: its first text, number and yes/no.</summary>
    public (string? Text, double? Number, bool? Boolean) Values()
    {
        string? text = null;
        double? number = null;
        bool? boolean = null;
        foreach (object? argument in Arguments)
        {
            switch (argument)
            {
                case string s:
                    text ??= s;
                    if (number is null && double.TryParse(s.Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out double parsed)) number = parsed;
                    break;
                case int or float:
                    double value = Convert.ToDouble(argument, CultureInfo.InvariantCulture);
                    text ??= SendText.Of(argument);
                    number ??= value;
                    boolean ??= value == 0 ? false : value == 1 ? true : null;
                    break;
                case bool b:
                    text ??= b ? "true" : "false";
                    boolean ??= b;
                    break;
            }
        }
        return (text, number, boolean);
    }
}

public static class Midi
{
    private static int Limit(int? value, int usual) => Math.Clamp(value ?? usual, 0, 127);

    /// <summary>The bytes for an action's or a button's settings. Empty when there's nothing to send.</summary>
    public static byte[] Bytes(JsonObject settings, string kindKey = "messageKind")
    {
        int channel = Math.Clamp((settings.Int("channel") ?? 1) - 1, 0, 15);
        byte Data(string key, int usual) => (byte)Limit(settings.Int(key), usual);
        return settings.Str(kindKey) switch
        {
            "noteOn" => [(byte)(0x90 | channel), Data("note", 60), Data("velocity", 100)],
            "noteOff" => [(byte)(0x80 | channel), Data("note", 60), Data("velocity", 100)],
            "programChange" => [(byte)(0xC0 | channel), Data("program", 0)],
            "controlChange" => [(byte)(0xB0 | channel), Data("control", 1), Data("value", 0)],
            "sysex" => SysEx(settings.Str("sysexHex") ?? ""),
            _ => [],
        };
    }

    private static byte[] SysEx(string hex)
    {
        if (Hex(hex) is not { Length: > 0 } bytes) return [];
        IEnumerable<byte> all = bytes;
        if (bytes[0] != 0xF0) all = all.Prepend((byte)0xF0);
        if (bytes[^1] != 0xF7) all = all.Append((byte)0xF7);
        var message = all.ToArray();
        // Inside a SysEx message every byte stays under 80; anything else would end it early.
        return message[1..^1].All(b => b < 0x80) ? message : [];
    }

    /// <summary>Bytes such as “F0 43 10”, with or without 0x and commas. Null when a part isn't one.</summary>
    public static byte[]? Hex(string text)
    {
        var parts = text.Replace("0x", " ", StringComparison.OrdinalIgnoreCase).Replace(',', ' ').Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        var bytes = new byte[parts.Length];
        for (int i = 0; i < parts.Length; i++)
            if (!byte.TryParse(parts[i], NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out bytes[i])) return null;
        return bytes;
    }
}

/// <summary>The words for what was, or would have been, sent. The same as in Relay for Mac.</summary>
public static class SendText
{
    public static string Of(object? argument) => argument switch
    {
        string s => $"“{s}”",
        float f => f.ToString("0.0######", CultureInfo.InvariantCulture),
        int i => i.ToString(CultureInfo.InvariantCulture),
        true => "true", false => "false",
        byte[] b => $"{b.Length} bytes",
        ulong t => t.ToString(CultureInfo.InvariantCulture),
        OscMessage.Bang => "impulse",
        _ => "null",
    };

    public static string Osc(OscMessage message, string host, int port) =>
        $"{string.Join(' ', message.Arguments.Select(Of).Prepend(message.Address))} to {host}:{port}";

    public static string Midi(byte[] m)
    {
        string hex = string.Join(' ', m.Select(b => b.ToString("X2", CultureInfo.InvariantCulture)));
        if (m.Length == 0) return "No MIDI message";
        int channel = (m[0] & 0x0F) + 1;
        return (m[0] & 0xF0, m.Length) switch
        {
            (0x90, 3) => $"Note On {m[1]}, velocity {m[2]}, channel {channel} ({hex})",
            (0x80, 3) => $"Note Off {m[1]}, velocity {m[2]}, channel {channel} ({hex})",
            (0xC0, 2) => $"Program Change {m[1]}, channel {channel} ({hex})",
            (0xB0, 3) => $"Control {m[1]} value {m[2]}, channel {channel} ({hex})",
            (0xF0, _) => $"SysEx ({hex})",
            _ => hex,
        };
    }

    // Shared Values

    private static readonly Regex tokens = new(@"#\{([^}]+)\}|#([A-Za-z0-9_]+)", RegexOptions.CultureInvariant);

    /// <summary>
    /// The first Shared Value a text asks for. Relay for Mac puts its value in place; this app has no Shared
    /// Values yet, so what needs one isn't sent rather than sent with a hole in it.
    /// </summary>
    public static string? SharedValue(params string?[] texts) =>
        texts.Select(t => tokens.Match(t ?? "")).FirstOrDefault(m => m.Success)?.Value;

    public static string NeedsSharedValue(string token) => $"This uses the Shared Value {token}. Shared Values aren’t on Windows yet.";
}

/// <summary>What an action or button would send, worked out and checked before anything goes out.</summary>
public abstract record PreparedSend
{
    public sealed record Osc(string Host, int Port, OscMessage Message) : PreparedSend;
    public sealed record MidiMessage(byte[] Bytes, int? Destination) : PreparedSend;
    public sealed record Http(HttpSend Request) : PreparedSend;
    public sealed record Refused(string Why) : PreparedSend;

    public string Text => this switch
    {
        Osc o => SendText.Osc(o.Message, o.Host, o.Port),
        MidiMessage m => SendText.Midi(m.Bytes),
        Http h => $"{h.Request.Method} {h.Request.Url.OriginalString}{(h.Request.Body.Length > 0 ? "\n" + h.Request.Body : "")}",
        Refused r => "Would fail. " + r.Why,
        _ => "",
    };

    /// <summary>Null for an action that isn't an outside send this app can do.</summary>
    public static PreparedSend? From(string actionKey, JsonObject settings) => actionKey switch
    {
        "action.oscSend" => FromOsc(settings),
        "action.midiSend" => FromMidi(Midi.Bytes(settings), settings.Int("destinationUniqueID")),
        "action.httpRequest" => FromHttp(settings),
        _ => null,
    };

    public static PreparedSend FromMidi(byte[] bytes, int? destination) =>
        bytes.Length > 0 ? new MidiMessage(bytes, destination) : new Refused("There's no MIDI message to send. Check the message settings.");

    public static PreparedSend FromOsc(string host, int port, string address, IReadOnlyList<object?> arguments)
    {
        (host, address) = (host.Trim(), address.Trim());
        if (host.Length == 0) return new Refused("Set a target host before sending.");
        if (port is < 1 or > 65535) return new Refused("Set a target port before sending.");
        if (address.Length == 0) return new Refused("Set an OSC address before sending.");
        if (!address.StartsWith('/')) return new Refused("The OSC message couldn't be sent. Check the address and target.");
        return new Osc(host, port, new(address, arguments));
    }

    private static PreparedSend FromOsc(JsonObject settings)
    {
        var values = (settings.Arr("arguments") ?? []).Select(a => Argument((a as JsonObject)?.Obj("value"))).ToList();
        var send = FromOsc(settings.Str("targetIP") ?? "", settings.Int("targetPort") ?? 0, settings.Str("address") ?? "", values.Select(v => v.Value).ToList());
        return send is Osc && values.Any(v => !v.Valid) ? new Refused("An argument value is invalid. Fix it before sending.") : send;
    }

    private static (bool Valid, object? Value) Argument(JsonObject? value)
    {
        switch (value?.Str("type"))
        {
            case "int32" when value.Num("int32") is { } i and >= int.MinValue and <= int.MaxValue: return (true, (int)i);
            case "float32" when value.Num("float32") is { } f: return (true, (float)f);
            case "string" when value.Str("string") is { } s: return (true, s);
            case "true": return (true, true);
            case "false": return (true, false);
            case "null": return (true, null);
            case "impulse": return (true, OscMessage.Impulse);
            case "timetag" when value["timetag"] is JsonValue t && t.TryGetValue(out ulong time): return (true, time);
            case "blobBase64" when value.Str("blobBase64") is { } text:
                var bytes = new byte[text.Length];
                return Convert.TryFromBase64String(text, bytes, out int count) ? (true, bytes[..count]) : (false, null);
            default: return (false, null);
        }
    }

    private static PreparedSend FromHttp(JsonObject settings)
    {
        string url = (settings.Str("urlString") ?? "").Trim(), headers = (settings.Str("headersJSON") ?? "").Trim(), body = (settings.Str("body") ?? "").Trim();
        if (url.Length == 0) return new Refused("Enter a URL before sending.");
        // An address can end in #section, which isn't a Shared Value; only the braced form is looked for there.
        string? token = url.Contains("#{", StringComparison.Ordinal) ? SendText.SharedValue(url[url.IndexOf("#{", StringComparison.Ordinal)..]) : null;
        if ((token ?? SendText.SharedValue(headers, body)) is { } needed) return new Refused(SendText.NeedsSharedValue(needed));
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) || uri.Scheme is not ("http" or "https")) return new Refused($"“{url}” isn't a valid URL.");
        var list = new List<(string, string)>();
        if (headers.Length > 0)
        {
            try
            {
                foreach (var (name, value) in JsonNode.Parse(headers) as JsonObject ?? throw new JsonException())
                    list.Add((name, value is JsonValue v && v.TryGetValue(out string? s) ? s : throw new JsonException()));
            }
            catch (Exception e) when (e is JsonException or ArgumentException)
            {
                return new Refused("The headers aren't valid JSON. Use {\"Name\": \"value\"}.");
            }
        }
        return new Http(new(uri, settings.Str("method") ?? "POST", list, body, Math.Clamp(settings.Num("timeoutSeconds") ?? 10, 1, 600)));
    }
}
