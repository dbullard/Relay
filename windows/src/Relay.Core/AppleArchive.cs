using System.Buffers.Binary;
using System.Globalization;
using System.Text;
using System.Xml;
using System.Xml.Linq;

namespace Relay.Core;

/// <summary>
/// Reads and writes the archived Apple objects (NSKeyedArchiver) that Relay for Mac keeps fonts, colors and
/// paragraph styles in. It reads both kinds of property list, and writes the XML kind, which macOS opens too.
/// </summary>
public static class AppleArchive
{
    private readonly record struct Uid(int Index);

    /// <summary>The archived object as its fields by name, or null when it can't be read. Objects inside it are dictionaries too.</summary>
    public static Dictionary<string, object?>? Read(string base64)
    {
        try
        {
            byte[] bytes = Convert.FromBase64String(base64);
            var root = bytes.AsSpan().StartsWith("bplist00"u8) ? new Binary(bytes).Root() : ReadXml(bytes);
            if (root is not Dictionary<string, object?> file || file.GetValueOrDefault("$objects") is not List<object?> objects) return null;
            return file.GetValueOrDefault("$top") is Dictionary<string, object?> top && top.GetValueOrDefault("root") is Uid start
                ? Follow(start, objects, 0) as Dictionary<string, object?> : null;
        }
        catch (Exception e) when (e is FormatException or XmlException or ArgumentException or IndexOutOfRangeException or InvalidCastException or OverflowException)
        {
            return null;
        }
    }

    private static object? Follow(object? value, List<object?> objects, int depth)
    {
        // An object may hold itself, and nothing here is nested this deep.
        if (depth > 12) return null;
        return value switch
        {
            Uid u => u.Index == 0 || u.Index >= objects.Count ? null : Follow(objects[u.Index], objects, depth + 1),
            Dictionary<string, object?> d => d.Where(p => p.Key != "$class").ToDictionary(p => p.Key, p => Follow(p.Value, objects, depth + 1)),
            List<object?> l => l.ConvertAll(v => Follow(v, objects, depth + 1)),
            _ => value,
        };
    }

    /// <summary>Archives one object. A field can be a number, a true or false, text, bytes, or another <see cref="Item"/>.</summary>
    public static string Write(Item root)
    {
        var objects = new List<XElement?> { new("string", "$null") };
        XElement Reference(int index) => new("dict", new XElement("key", "CF$UID"), new XElement("integer", index));
        int Add(Item item)
        {
            int index = objects.Count;
            objects.Add(null);
            var fields = new XElement("dict");
            foreach (var (key, value) in item.Fields)
                fields.Add(new XElement("key", key), value switch
                {
                    Item inner => Reference(Add(inner)),
                    string s => Reference(AddPlain(new("string", s))),
                    byte[] b => new XElement("data", Convert.ToBase64String(b)),
                    bool b => new XElement(b ? "true" : "false"),
                    double d => new XElement("real", d.ToString("R", CultureInfo.InvariantCulture)),
                    int i => new XElement("integer", i),
                    _ => throw new ArgumentException($"{key} can't be archived."),
                });
            var classes = new XElement("array", new XElement("string", item.Class), new XElement("string", "NSObject"));
            int kind = AddPlain(new("dict", new XElement("key", "$classname"), new XElement("string", item.Class), new XElement("key", "$classes"), classes));
            fields.Add(new XElement("key", "$class"), Reference(kind));
            objects[index] = fields;
            return index;
        }
        int AddPlain(XElement plain)
        {
            objects.Add(plain);
            return objects.Count - 1;
        }
        int top = Add(root);
        var file = new XElement("plist", new XAttribute("version", "1.0"), new XElement("dict",
            new XElement("key", "$archiver"), new XElement("string", "NSKeyedArchiver"),
            new XElement("key", "$version"), new XElement("integer", 100000),
            new XElement("key", "$top"), new XElement("dict", new XElement("key", "root"), Reference(top)),
            new XElement("key", "$objects"), new XElement("array", objects)));
        return Convert.ToBase64String(Encoding.UTF8.GetBytes("<?xml version=\"1.0\" encoding=\"UTF-8\"?>" + file.ToString(SaveOptions.DisableFormatting)));
    }

    public sealed record Item(string Class, params (string Key, object Value)[] Fields);

    private static object? ReadXml(byte[] bytes)
    {
        var settings = new XmlReaderSettings { DtdProcessing = DtdProcessing.Ignore, XmlResolver = null };
        using var reader = XmlReader.Create(new MemoryStream(bytes), settings);
        return XDocument.Load(reader).Root?.Elements().FirstOrDefault() is { } first ? Value(first, 0) : null;

        static object? Value(XElement e, int depth)
        {
            if (depth > 32) return null;
            switch (e.Name.LocalName)
            {
                case "dict":
                    var parts = e.Elements().ToList();
                    var dict = new Dictionary<string, object?>();
                    for (int i = 0; i + 1 < parts.Count; i += 2) dict[parts[i].Value] = Value(parts[i + 1], depth + 1);
                    return dict.Count == 1 && dict.GetValueOrDefault("CF$UID") is double index ? new Uid(checked((int)index)) : dict;
                case "array": return e.Elements().Select(x => Value(x, depth + 1)).ToList();
                case "integer" or "real": return double.Parse(e.Value, CultureInfo.InvariantCulture);
                case "data": return Convert.FromBase64String(e.Value);
                case "true": return true;
                case "false": return false;
                default: return e.Value;
            }
        }
    }

    /// <summary>Apple's binary property list: values one after another, a table of where each begins, and a trailer about the table.</summary>
    private sealed class Binary(byte[] data)
    {
        private readonly int offsetSize = data[^26], refSize = data[^25];
        private readonly int count = checked((int)BinaryPrimitives.ReadInt64BigEndian(data.AsSpan(data.Length - 24)));
        private readonly int top = checked((int)BinaryPrimitives.ReadInt64BigEndian(data.AsSpan(data.Length - 16)));
        private readonly int table = checked((int)BinaryPrimitives.ReadInt64BigEndian(data.AsSpan(data.Length - 8)));

        public object? Root() => At(top, 0);

        private long Whole(int at, int size)
        {
            long value = 0;
            foreach (byte b in data.AsSpan(at, size)) value = value << 8 | b;
            return value;
        }

        private object? At(int index, int depth)
        {
            if (depth > 32 || index < 0 || index >= count) throw new FormatException();
            int at = checked((int)Whole(checked(table + index * offsetSize), offsetSize));
            int kind = data[at] >> 4, low = data[at] & 0xF;
            at++;
            int Length()
            {
                if (low != 0xF) return low;
                int size = 1 << (data[at] & 0xF);
                int length = checked((int)Whole(at + 1, size));
                at += 1 + size;
                return length;
            }
            object? Item(int i) => At((int)Whole(checked(at + i * refSize), refSize), depth + 1);
            switch (kind)
            {
                case 0: return low switch { 8 => false, 9 => true, _ => null };
                case 1: return (double)Whole(at, 1 << low);
                case 2: return low == 2 ? (double)BinaryPrimitives.ReadSingleBigEndian(data.AsSpan(at)) : BinaryPrimitives.ReadDoubleBigEndian(data.AsSpan(at));
                case 4: { int n = Length(); return data.AsSpan(at, n).ToArray(); }
                case 5: { int n = Length(); return Encoding.ASCII.GetString(data, at, n); }
                case 6: { int n = Length(); return Encoding.BigEndianUnicode.GetString(data, at, checked(n * 2)); }
                case 8: return new Uid(checked((int)Whole(at, low + 1)));
                case 0xA: { int n = Length(); return Enumerable.Range(0, n).Select(Item).ToList(); }
                case 0xD:
                {
                    int n = Length();
                    var dict = new Dictionary<string, object?>();
                    for (int i = 0; i < n; i++) dict[(string)Item(i)!] = Item(checked(n + i));
                    return dict;
                }
                default: return null;
            }
        }
    }
}
