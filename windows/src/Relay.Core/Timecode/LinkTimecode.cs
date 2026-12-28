using System.Buffers.Binary;
using System.Globalization;
using System.Security.Cryptography;

namespace Relay.Core.Timecode;

/// <summary>One message between two computers that share timecode.</summary>
public abstract record LinkTimecodeMessage
{
    /// <param name="Value">Null while the sharing computer hears no timecode.</param>
    /// <param name="At">When it was made, on the sharing computer's clock.</param>
    public sealed record Anchor(TimecodeAnchor? Value, ulong At = 0) : LinkTimecodeMessage;
    public sealed record Ping(ulong Sent) : LinkTimecodeMessage;
    public sealed record Pong(ulong Sent, ulong Heard, ulong Answered) : LinkTimecodeMessage;
    public sealed record Bye : LinkTimecodeMessage;
}

/// <summary>
/// How those messages look on the network: the same as LinkTimecodeProtocol.swift on the Mac, so change both
/// together. Each is signed with a key only the two computers have. The positions travel, not the clocks: each
/// follower works out how far its clock is from the other's.
/// </summary>
public static class LinkTimecodePacket
{
    public const int MostBytes = 256;
    private const int TagLength = 16, HeaderLength = 4 + 1 + 8 + 4;
    private static readonly TimecodeRate[] Rates = [TimecodeRate.Fps23976, TimecodeRate.Fps24, TimecodeRate.Fps25, TimecodeRate.Fps2997Ndf, TimecodeRate.Fps2997Df, TimecodeRate.Fps30];

    public static byte[] Key(byte[] pairingSecret, byte[] nonce) => HKDF.DeriveKey(HashAlgorithmName.SHA256, pairingSecret, 32, nonce, "relay-timecode-v1"u8.ToArray());

    public static byte[] Write(ulong session, uint sequence, LinkTimecodeMessage message, byte[] key)
    {
        Span<byte> bytes = stackalloc byte[64];
        "RTC1"u8.CopyTo(bytes);
        BinaryPrimitives.WriteUInt64BigEndian(bytes[5..], session);
        BinaryPrimitives.WriteUInt32BigEndian(bytes[13..], sequence);
        int length = HeaderLength;
        switch (message)
        {
            case LinkTimecodeMessage.Anchor anchor:
                bytes[4] = 1;
                bytes[length] = (byte)(anchor.Value is not { } value ? 3 : value.Running ? 1 : 2);
                bytes[length + 1] = (byte)(Array.IndexOf(Rates, anchor.Value?.Rate ?? TimecodeRate.Fps30) + 1);
                BinaryPrimitives.WriteDoubleBigEndian(bytes[(length + 2)..], anchor.Value?.Frames ?? 0);
                BinaryPrimitives.WriteUInt64BigEndian(bytes[(length + 10)..], (ulong?)anchor.Value?.At ?? anchor.At);
                length += 18;
                break;
            case LinkTimecodeMessage.Ping ping:
                bytes[4] = 2;
                BinaryPrimitives.WriteUInt64BigEndian(bytes[length..], ping.Sent);
                length += 8;
                break;
            case LinkTimecodeMessage.Pong pong:
                bytes[4] = 3;
                BinaryPrimitives.WriteUInt64BigEndian(bytes[length..], pong.Sent);
                BinaryPrimitives.WriteUInt64BigEndian(bytes[(length + 8)..], pong.Heard);
                BinaryPrimitives.WriteUInt64BigEndian(bytes[(length + 16)..], pong.Answered);
                length += 24;
                break;
            default:
                bytes[4] = 4;
                break;
        }
        HMACSHA256.HashData(key, bytes[..length]).AsSpan(0, TagLength).CopyTo(bytes[length..]);
        return bytes[..(length + TagLength)].ToArray();
    }

    /// <summary>Which session a packet says it's for, before anything about it is checked.</summary>
    public static ulong? Session(ReadOnlySpan<byte> bytes) =>
        bytes.Length is >= HeaderLength + TagLength and <= MostBytes && bytes[..4].SequenceEqual("RTC1"u8) ? BinaryPrimitives.ReadUInt64BigEndian(bytes[5..]) : null;

    /// <summary>Null for anything that isn't exactly right.</summary>
    public static (ulong Session, uint Sequence, LinkTimecodeMessage Message)? Read(ReadOnlySpan<byte> bytes, byte[] key)
    {
        if (Session(bytes) is not { } session) return null;
        var signed = bytes[..^TagLength];
        if (!CryptographicOperations.FixedTimeEquals(bytes[^TagLength..], HMACSHA256.HashData(key, signed).AsSpan(0, TagLength))) return null;
        uint sequence = BinaryPrimitives.ReadUInt32BigEndian(bytes[13..]);
        var body = signed[HeaderLength..];
        LinkTimecodeMessage? message = (bytes[4], body.Length) switch
        {
            (1, 18) => ReadAnchor(body),
            (2, 8) => new LinkTimecodeMessage.Ping(BinaryPrimitives.ReadUInt64BigEndian(body)),
            (3, 24) => new LinkTimecodeMessage.Pong(BinaryPrimitives.ReadUInt64BigEndian(body), BinaryPrimitives.ReadUInt64BigEndian(body[8..]), BinaryPrimitives.ReadUInt64BigEndian(body[16..])),
            (4, 0) => new LinkTimecodeMessage.Bye(),
            _ => null,
        };
        return message is null ? null : (session, sequence, message);
    }

    private static LinkTimecodeMessage.Anchor? ReadAnchor(ReadOnlySpan<byte> body)
    {
        double frames = BinaryPrimitives.ReadDoubleBigEndian(body[2..]);
        if (body[0] is < 1 or > 3 || body[1] < 1 || body[1] > Rates.Length || !double.IsFinite(frames)) return null;
        ulong at = BinaryPrimitives.ReadUInt64BigEndian(body[10..]);
        return new(body[0] == 3 ? null : new(body[0] == 1, Rates[body[1] - 1], frames, unchecked((long)at)), at);
    }
}

/// <summary>
/// The other computer's timecode, on this computer's clock. A port of LinkTimecodeClock.swift: the answer that took
/// the least time on the network says best how far apart the clocks are, and small corrections are spread over a
/// second so the digits never stutter.
/// </summary>
public sealed class LinkTimecodeClock
{
    private const int Window = 16;
    private const long LongestDelay = 1_000_000_000, FreewheelAfter = 1_500_000_000, LostAfter = 6_500_000_000;
    private const double SlewFor = 1e9, JumpFrames = 2;

    private readonly List<(long Offset, long Delay)> samples = [];
    private bool heard;
    private TimecodeAnchor? anchor;
    private long last, correctedAt;
    private long? ended;
    private double correction;

    /// <summary>How far the other clock is ahead, once it's known.</summary>
    public long? Offset => samples.Count == 0 ? null : samples.MinBy(s => s.Delay).Offset;

    public void Take(LinkTimecodeMessage message, long now)
    {
        if (message is LinkTimecodeMessage.Bye)
        {
            ended = now;
            return;
        }
        double? before = Shown(now);
        var was = anchor;
        switch (message)
        {
            case LinkTimecodeMessage.Anchor news:
                (heard, anchor, ended) = (true, news.Value, null);
                break;
            case LinkTimecodeMessage.Pong pong:
                Measure(unchecked((long)pong.Sent), unchecked((long)pong.Heard), unchecked((long)pong.Answered), now);
                break;
            default: return;
        }
        last = now;
        correction = before is { } shown && was is { Running: true } && anchor is { Running: true } && was.Rate == anchor.Rate && Raw(now) is { } after
            && Math.Abs(shown - after) <= JumpFrames ? shown - after : 0;
        correctedAt = now;
    }

    private void Measure(long sent, long heardThere, long answered, long now)
    {
        long trip = unchecked(now - sent), held = unchecked(answered - heardThere), delay = trip - held;
        if (trip < 0 || held < 0 || delay is < 0 or > LongestDelay) return;
        samples.Add((unchecked(heardThere - sent) / 2 + unchecked(answered - now) / 2, delay));
        if (samples.Count > Window) samples.RemoveAt(0);
    }

    private double? Raw(long now) => anchor is null || Offset is not { } offset ? null : anchor.FramesAt(unchecked(now + offset));

    private double? Shown(long now) => Raw(now) is not { } raw ? null
        : anchor is { Running: true } ? raw + correction * Math.Max(0, 1 - Math.Max(0, now - correctedAt) / SlewFor) : raw;

    public TimecodeReading Read(long now)
    {
        if (!heard || Offset is null) return new(TimecodeStatus.Starting);
        TimecodeReading At(TimecodeStatus status, long at) => new(status, anchor?.Rate, Shown(at) ?? 0);
        if (ended is { } end) return At(TimecodeStatus.Ended, end);
        long age = Math.Max(0, now - last);
        if (age >= LostAfter) return At(TimecodeStatus.Lost, last + LostAfter);
        if (anchor is null) return new(TimecodeStatus.NoSignal);
        return At(!anchor.Running ? TimecodeStatus.Stopped : age >= FreewheelAfter ? TimecodeStatus.Freewheel : TimecodeStatus.Locked, now);
    }
}

/// <summary>What a sharing computer answers when asked for its timecode.</summary>
/// <param name="Port">Where it listens for the pings, over UDP.</param>
public sealed record LinkTimecodeSession(ulong Id, byte[] Nonce, int Port)
{
    public System.Text.Json.Nodes.JsonObject ToJson() => new()
    {
        ["sessionID"] = Id.ToString(CultureInfo.InvariantCulture), ["nonce"] = Convert.ToBase64String(Nonce), ["port"] = Port,
    };

    public static LinkTimecodeSession? From(System.Text.Json.Nodes.JsonObject? json)
    {
        if (!ulong.TryParse(json?.Str("sessionID"), NumberStyles.None, CultureInfo.InvariantCulture, out ulong id) || json!.Int("port") is not (> 0 and <= 65535 and var port)) return null;
        try { return Convert.FromBase64String(json.Str("nonce") ?? "") is { Length: > 0 } nonce ? new(id, nonce, port) : null; }
        catch (FormatException) { return null; }
    }
}
