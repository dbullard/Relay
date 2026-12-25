using System.Buffers.Binary;
using System.Text;

namespace Relay.Core.Automation;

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
}
