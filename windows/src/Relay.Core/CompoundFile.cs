using System.Buffers.Binary;
using System.Text;

namespace Relay.Core;

/// <summary>
/// The parts of a compound file, the small file system that Office used inside its files before 2007. Everything is
/// checked against the file's own size, so a damaged file ends in an error and not in a long wait.
/// </summary>
internal sealed class CompoundFile
{
    private const uint LastSector = 0xFFFFFFFA;
    private static readonly byte[] signature = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];

    private readonly byte[] file;
    private readonly int sector, small;
    private readonly uint cutoff;
    private readonly List<uint> next = [], nextSmall = [];
    private readonly byte[] smallParts;
    private readonly Dictionary<string, (uint Start, long Size)> parts = new(StringComparer.OrdinalIgnoreCase);

    public static bool Is(ReadOnlySpan<byte> file) => file.StartsWith(signature);

    /// <exception cref="InvalidDataException">It isn't one, or it's damaged.</exception>
    public CompoundFile(byte[] file)
    {
        this.file = file;
        if (!Is(file) || file.Length < 512) throw new InvalidDataException("Not a compound file.");
        int shift = BinaryPrimitives.ReadUInt16LittleEndian(file.AsSpan(0x1E)), smallShift = BinaryPrimitives.ReadUInt16LittleEndian(file.AsSpan(0x20));
        if (shift is not (9 or 12) || smallShift != 6) throw new InvalidDataException("Damaged.");
        (sector, small, cutoff) = (1 << shift, 1 << smallShift, Number(file, 0x38));

        // Which sectors say where each sector goes on: the first 109 are listed here, and the rest in a chain.
        var tables = Enumerable.Range(0, 109).Select(i => Number(file, 0x4C + i * 4)).ToList();
        uint more = Number(file, 0x44);
        for (int i = 0; more < LastSector && i <= file.Length / sector; i++)
        {
            var list = Sector(more);
            for (int at = 0; at < sector - 4; at += 4) tables.Add(Number(list, at));
            more = Number(list, sector - 4);
        }
        foreach (uint table in tables.Where(t => t < LastSector).Take(file.Length / sector + 1))
        {
            var list = Sector(table);
            for (int at = 0; at < sector; at += 4) next.Add(Number(list, at));
        }

        byte[] folder = Chain(Number(file, 0x30), long.MaxValue), smallTable = Chain(Number(file, 0x3C), long.MaxValue);
        for (int at = 0; at + 4 <= smallTable.Length; at += 4) nextSmall.Add(Number(smallTable, at));
        (uint Start, long Size) root = (LastSector, 0);
        for (int at = 0; at + 128 <= folder.Length; at += 128)
        {
            int kind = folder[at + 0x42], length = BinaryPrimitives.ReadUInt16LittleEndian(folder.AsSpan(at + 0x40));
            var place = (Number(folder, at + 0x74), (long)Number(folder, at + 0x78));
            if (kind == 5) root = place;
            else if (kind == 2 && length is >= 2 and <= 64) parts.TryAdd(Encoding.Unicode.GetString(folder, at, length - 2), place);
        }
        smallParts = Chain(root.Start, root.Size);
    }

    /// <summary>What's in one part, or null when there's no part of that name.</summary>
    public byte[]? Part(string name)
    {
        if (!parts.TryGetValue(name, out var part)) return null;
        return part.Size < cutoff ? Chain(part.Start, part.Size, nextSmall, small, i => smallParts.AsSpan(Within(i, small, smallParts.Length), small)) : Chain(part.Start, part.Size);
    }

    private static uint Number(ReadOnlySpan<byte> from, int at) => BinaryPrimitives.ReadUInt32LittleEndian(from[at..]);

    private static int Within(long index, int size, int length) => (index + 1) * size <= length ? (int)(index * size) : throw new InvalidDataException("Damaged.");

    private ReadOnlySpan<byte> Sector(uint index)
    {
        // The last sector may be cut short.
        long at = (index + 1L) * sector;
        if (at >= file.Length) throw new InvalidDataException("Damaged.");
        if (at + sector <= file.Length) return file.AsSpan((int)at, sector);
        var padded = new byte[sector];
        file.AsSpan((int)at).CopyTo(padded);
        return padded;
    }

    private byte[] Chain(uint start, long size) => Chain(start, size, next, sector, Sector);

    private delegate ReadOnlySpan<byte> Piece(uint index);

    private byte[] Chain(uint start, long size, List<uint> next, int step, Piece piece)
    {
        var all = new MemoryStream();
        for (uint at = start; at < LastSector && all.Length < size; at = next[(int)at])
        {
            if (at >= next.Count || all.Length > file.Length) throw new InvalidDataException("Damaged.");
            all.Write(piece(at));
        }
        if (all.Length > size) all.SetLength(size);
        return all.ToArray();
    }
}
