using System.Buffers.Binary;
using System.Text;

namespace Relay.Core.Midi;

/// <summary>
/// MIDI inside network packets, as Apple's network MIDI and RFC 6295 lay it out. What's sent leaves out the
/// optional journal that repairs lost packets, and one that comes in is passed over.
/// </summary>
public static class RtpMidi
{
    private const int HeaderLength = 12, MostPerPacket = 1000;

    /// <summary>How long a message is, from its first byte. SysEx has no fixed length.</summary>
    public static int LengthOf(byte status) => status switch
    {
        >= 0xF8 or 0xF6 => 1, 0xF1 or 0xF3 => 2, 0xF2 => 3, >= 0xF0 => 1, >= 0xC0 and < 0xE0 => 2, _ => 3,
    };

    /// <summary>One complete message as what goes in one packet, or in several for a long SysEx.</summary>
    public static IEnumerable<byte[]> Split(byte[] message)
    {
        if (message.Length <= MostPerPacket || message[0] != 0xF0)
        {
            yield return message;
            yield break;
        }
        // Each part but the last ends in F0, and each but the first starts with F7.
        byte[] inside = message[1..^1];
        for (int at = 0; at < inside.Length; at += MostPerPacket)
        {
            var part = inside[at..Math.Min(inside.Length, at + MostPerPacket)];
            yield return [at == 0 ? (byte)0xF0 : (byte)0xF7, .. part, at + MostPerPacket >= inside.Length ? (byte)0xF7 : (byte)0xF0];
        }
    }

    /// <param name="time">In tenths of a millisecond.</param>
    public static byte[] Packet(byte[] commands, ushort sequence, uint time, uint sender)
    {
        bool isLong = commands.Length > 15;
        var packet = new byte[HeaderLength + (isLong ? 2 : 1) + commands.Length];
        (packet[0], packet[1]) = (0x80, 0x61);
        BinaryPrimitives.WriteUInt16BigEndian(packet.AsSpan(2), sequence);
        BinaryPrimitives.WriteUInt32BigEndian(packet.AsSpan(4), time);
        BinaryPrimitives.WriteUInt32BigEndian(packet.AsSpan(8), sender);
        packet[HeaderLength] = (byte)(isLong ? 0x80 | commands.Length >> 8 : commands.Length);
        if (isLong) packet[HeaderLength + 1] = (byte)commands.Length;
        commands.CopyTo(packet, packet.Length - commands.Length);
        return packet;
    }

    /// <summary>Takes the messages out of one computer's packets, in the order they were sent.</summary>
    public sealed class Reader
    {
        private const int LongestSysEx = 1 << 20;
        private List<byte>? sysEx;

        /// <summary>The number of the newest packet, or null before the first.</summary>
        public ushort? Sequence { get; private set; }

        public IReadOnlyList<byte[]> Read(ReadOnlySpan<byte> packet)
        {
            var messages = new List<byte[]>();
            if (packet.Length <= HeaderLength || packet[0] >> 6 != 2) return messages;
            ushort sequence = BinaryPrimitives.ReadUInt16BigEndian(packet[2..]);
            if (Sequence is { } last)
            {
                short ahead = (short)(sequence - last);
                // A repeat, or one that was overtaken on the way.
                if (ahead <= 0) return messages;
                if (ahead > 1) sysEx = null;
            }
            Sequence = sequence;
            int at = HeaderLength + 4 * (packet[0] & 0x0F);
            if (at >= packet.Length) return messages;
            byte flags = packet[at++];
            int length = flags & 0x0F;
            if ((flags & 0x80) != 0)
            {
                if (at >= packet.Length) return messages;
                length = length << 8 | packet[at++];
            }
            if (at + length > packet.Length) return messages;
            Commands(packet.Slice(at, length), (flags & 0x20) != 0, messages);
            return messages;
        }

        private void Commands(ReadOnlySpan<byte> list, bool startsWithTime, List<byte[]> messages)
        {
            int at = 0;
            byte running = 0;
            for (bool hasTime = startsWithTime; at < list.Length; hasTime = true)
            {
                if (hasTime)
                    for (int i = 0; i < 4 && at < list.Length; i++)
                        if (list[at++] < 0x80) break;
                if (at >= list.Length) return;
                byte status = list[at];
                if (status is 0xF0 or 0xF7)
                {
                    running = 0;
                    at = SysEx(list, at, messages);
                    continue;
                }
                if (status >= 0x80)
                {
                    at++;
                    if (status < 0xF8) running = status < 0xF0 ? status : (byte)0;
                }
                else if ((status = running) == 0) return;
                int more = LengthOf(status) - 1;
                if (at + more > list.Length) return;
                messages.Add([status, .. list.Slice(at, more)]);
                at += more;
            }
        }

        private int SysEx(ReadOnlySpan<byte> list, int at, List<byte[]> messages)
        {
            if (list[at++] == 0xF0) sysEx = [0xF0];
            for (; at < list.Length; at++)
            {
                byte b = list[at];
                if (b >= 0xF8) messages.Add([b]);
                else if (b < 0x80)
                {
                    if (sysEx?.Count < LongestSysEx) sysEx.Add(b);
                    else sysEx = null;
                }
                else
                {
                    // F0 means the rest comes in another packet, and F4 that it was called off.
                    if (b == 0xF7 && sysEx is not null) messages.Add([.. sysEx, 0xF7]);
                    if (b != 0xF0) sysEx = null;
                    return at + 1;
                }
            }
            sysEx = null;
            return at;
        }
    }
}

/// <summary>What Apple's network MIDI says to start, time and end a connection.</summary>
internal static class NetworkMidiCommand
{
    public const string Invite = "IN", Accept = "OK", Refuse = "NO", End = "BY", Clock = "CK", Heard = "RS";

    public static byte[] Session(string command, uint token, uint sender, string? name = null)
    {
        byte[] text = name is null ? [] : [.. Encoding.UTF8.GetBytes(name), 0];
        var packet = new byte[16 + text.Length];
        Start(packet, command);
        BinaryPrimitives.WriteUInt32BigEndian(packet.AsSpan(4), 2);
        BinaryPrimitives.WriteUInt32BigEndian(packet.AsSpan(8), token);
        BinaryPrimitives.WriteUInt32BigEndian(packet.AsSpan(12), sender);
        text.CopyTo(packet, 16);
        return packet;
    }

    /// <param name="step">0 asks for the time, 1 answers, and 2 tells the other computer what came of it.</param>
    public static byte[] Time(uint sender, byte step, ulong first, ulong second = 0, ulong third = 0)
    {
        var packet = new byte[36];
        Start(packet, Clock);
        BinaryPrimitives.WriteUInt32BigEndian(packet.AsSpan(4), sender);
        packet[8] = step;
        BinaryPrimitives.WriteUInt64BigEndian(packet.AsSpan(12), first);
        BinaryPrimitives.WriteUInt64BigEndian(packet.AsSpan(20), second);
        BinaryPrimitives.WriteUInt64BigEndian(packet.AsSpan(28), third);
        return packet;
    }

    /// <summary>Tells the other computer how far its packets got, so it can forget them.</summary>
    public static byte[] Received(uint sender, ushort sequence)
    {
        var packet = new byte[12];
        Start(packet, Heard);
        BinaryPrimitives.WriteUInt32BigEndian(packet.AsSpan(4), sender);
        BinaryPrimitives.WriteUInt16BigEndian(packet.AsSpan(8), sequence);
        return packet;
    }

    private static void Start(byte[] packet, string command) => (packet[0], packet[1], packet[2], packet[3]) = (0xFF, 0xFF, (byte)command[0], (byte)command[1]);

    /// <summary>Null when it's MIDI, or nothing this knows.</summary>
    public static string? Of(ReadOnlySpan<byte> packet) => packet.Length < 8 || packet[0] != 0xFF || packet[1] != 0xFF ? null : $"{(char)packet[2]}{(char)packet[3]}";

    public static uint Number(ReadOnlySpan<byte> packet, int at) => packet.Length >= at + 4 ? BinaryPrimitives.ReadUInt32BigEndian(packet[at..]) : 0;
    public static ulong Long(ReadOnlySpan<byte> packet, int at) => packet.Length >= at + 8 ? BinaryPrimitives.ReadUInt64BigEndian(packet[at..]) : 0;
}
