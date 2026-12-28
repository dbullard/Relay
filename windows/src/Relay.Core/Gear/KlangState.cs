using System.Globalization;
using System.IO.Compression;
using System.Xml;
using System.Xml.Linq;
using Relay.Core.Automation;

namespace Relay.Core.Gear;

/// <summary>One input in one mix.</summary>
/// <param name="Color">ARGB, as the processor keeps it.</param>
public sealed record KlangChannel(int Input, string Name, uint? Color, bool IsVisible, double GainDb, bool IsMuted, bool IsSoloed);

/// <summary>What was read of one mix.</summary>
public sealed class KlangMix
{
    public double? OutputDb { get; internal set; }
    public SortedDictionary<int, KlangChannel> Channels { get; } = [];
    /// <summary>When all of it last arrived.</summary>
    public DateTimeOffset? ReadAt { get; internal set; }
    public int Muted => Channels.Values.Count(c => c.IsMuted);
}

/// <summary>One of the packets that a mix's settings come in, each with up to eight inputs. Only the first has the mix's name.</summary>
internal sealed record KlangState(string? MixName, double? OutputDb, bool IsLast, IReadOnlyList<KlangChannel> Channels)
{
    // Far more than a mix takes, so a broken packet can't fill the memory.
    private const int Most = 4 << 20;

    public static byte[] Inflate(byte[] packet)
    {
        try
        {
            using var zlib = new ZLibStream(new MemoryStream(packet), CompressionMode.Decompress);
            using var whole = new MemoryStream();
            var part = new byte[16384];
            for (int read; (read = zlib.Read(part)) > 0;)
            {
                if (whole.Length + read > Most) return [];
                whole.Write(part, 0, read);
            }
            return whole.ToArray();
        }
        catch (InvalidDataException) { return []; }
    }

    public static KlangState? Parse(string xml)
    {
        XElement? root;
        try { root = XDocument.Parse(xml.Trim('\uFEFF', '\0', ' ', '\r', '\n')).Root; }
        catch (XmlException) { return null; }
        // The last packet of all is about the remote, not the mix.
        if (root?.Name.LocalName != "BinauralMonitorSettings" || Find(root, "RemoteSettings").Any()) return null;
        var user = Find(root, "User").FirstOrDefault();
        return new(user?.Attribute("Name")?.Value, Number(user, "OutputLeveldB"), Find(root, "ChannelSettingsList").Any(l => l.Attribute("LastSeg")?.Value == "1"),
        [
            .. from c in Find(root, "ChannelSettings")
               let input = Number(c, "InputChannel")
               where input is not null
               select new KlangChannel((int)input, c.Attribute("Name")?.Value ?? "", uint.TryParse(c.Attribute("Color")?.Value, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out uint color) ? color : null,
                   c.Attribute("Visible")?.Value != "0", Number(c, "ChannelGaindB") ?? 0, c.Attribute("Mute")?.Value == "1", c.Attribute("Solo")?.Value == "1"),
        ]);
    }

    private static IEnumerable<XElement> Find(XElement root, string name) => root.DescendantsAndSelf().Where(e => e.Name.LocalName == name);
    private static double? Number(XElement? element, string name) => double.TryParse(element?.Attribute(name)?.Value, NumberStyles.Float, CultureInfo.InvariantCulture, out double n) && double.IsFinite(n) ? n : null;
}

public enum KlangWriteKind { Mute, Level, Output, Cue, Recall, Next, Previous }

/// <summary>
/// The changes Relay can make to a processor. Mutes, levels and the mix master were checked on a KLANG:vokal+ (KOS 6.1.3)
/// from the Mac app; snapshots never were.
/// </summary>
/// <param name="Value">A level in dB, or a snapshot's number.</param>
public sealed record KlangWrite(KlangWriteKind Kind, int Mix = 0, int Input = 0, bool On = false, double Value = 0)
{
    public const double Lowest = -90, Loudest = 10, MostNudge = 10;

    public static KlangWrite Mute(int mix, int input, bool on) => new(KlangWriteKind.Mute, mix, input, on);
    public static KlangWrite Level(int mix, int input, double db) => new(KlangWriteKind.Level, mix, input, Value: Math.Clamp(db, Lowest, Loudest));

    /// <summary>The mix master. Above 0 it would raise every input instead, which is hard to undo, so it never goes there.</summary>
    public static KlangWrite Output(int mix, double db) => new(KlangWriteKind.Output, mix, Value: Math.Clamp(db, Lowest, 0));
    /// <summary>0 is off.</summary>
    public static KlangWrite Cue(int mix) => new(KlangWriteKind.Cue, mix);
    /// <param name="number">Counted from 1, as KLANG:app shows them.</param>
    public static KlangWrite Recall(int number) => new(KlangWriteKind.Recall, Value: number);
    public static readonly KlangWrite NextSnapshot = new(KlangWriteKind.Next), PreviousSnapshot = new(KlangWriteKind.Previous);

    /// <summary>Whether reading the mix again can show that it landed.</summary>
    public bool IsCheckable => Kind is KlangWriteKind.Mute or KlangWriteKind.Level or KlangWriteKind.Output;

    public OscMessage ToMessage(string uid) => Kind switch
    {
        KlangWriteKind.Mute => new($"/Kf/ui/{Mix}/ch/{Input}/mute", [On, uid]),
        KlangWriteKind.Level => new($"/Kf/ui/{Mix}/ch/{Input}/gaindB", [(float)Value, uid]),
        KlangWriteKind.Output => new($"/Kf/ui/{Mix}/gaindB", [(float)Value, uid]),
        KlangWriteKind.Cue => new("/KLANGfabrik/control/AssignCueOut", [Mix, uid]),
        // Sent counting from 0, which the Mac app assumes too.
        KlangWriteKind.Recall => new("/KLANGfabrik/control/RecallSnapshotByIndex", [(int)Value - 1, uid]),
        KlangWriteKind.Next => new("/KLANGfabrik/control/RecallNextSnapshot", [uid]),
        _ => new("/KLANGfabrik/control/RecallPreviousSnapshot", [uid]),
    };

    /// <summary>Whether a mix, as read, shows it. Null when that can't tell.</summary>
    public bool? IsApplied(KlangMix mix) => Kind switch
    {
        KlangWriteKind.Mute => mix.Channels.GetValueOrDefault(Input) is { } c ? c.IsMuted == On : null,
        KlangWriteKind.Level => mix.Channels.GetValueOrDefault(Input) is { } c ? Math.Abs(c.GainDb - Value) < 0.05 : null,
        KlangWriteKind.Output => mix.OutputDb is { } level ? Math.Abs(level - Value) < 0.05 : null,
        _ => null,
    };

    /// <summary>"−12.5 dB"</summary>
    public static string Db(double value) => $"{Math.Round(value, 1).ToString("0.0", CultureInfo.InvariantCulture).Replace('-', '−')} dB";
}

public enum KlangChangeStatus
{
    /// <summary>Sent, and its mix is being read again.</summary>
    Sent,
    Confirmed, NotApplied, Unconfirmed,
    /// <summary>Sent, and nothing the processor says could show it.</summary>
    Delivered,
    NotSent,
}

/// <summary>A change Relay made, and whether the processor shows it.</summary>
public sealed class KlangChange(KlangWrite write, DateTimeOffset sentAt)
{
    private readonly TaskCompletionSource settled = new(TaskCreationOptions.RunContinuationsAsynchronously);

    public KlangWrite Write => write;
    public DateTimeOffset SentAt => sentAt;
    public KlangChangeStatus Status { get; private set; }
    public string? Detail { get; private set; }

    /// <summary>Ends when there's nothing more to learn about it.</summary>
    public Task Settled => settled.Task;

    /// <summary>When its mix was asked for again. A read that ends after this decides.</summary>
    internal DateTimeOffset? CheckedFrom { get; set; }

    internal void Settle(KlangChangeStatus status, string? detail = null)
    {
        (Status, Detail) = (status, detail);
        settled.TrySetResult();
    }
}

/// <summary>Which mix to follow: quickly through all of them until each was read once, then slowly.</summary>
public sealed class KlangRotation
{
    private static readonly TimeSpan ReadLimit = TimeSpan.FromSeconds(4), Stay = TimeSpan.FromSeconds(3), Rest = TimeSpan.FromSeconds(0.4);
    private DateTimeOffset switchedAt;
    private DateTimeOffset? readAt;

    public int? Followed { get; private set; }

    public void Reset() => (Followed, readAt) = (null, null);

    /// <summary>Follows a mix out of turn, or reads the followed one again.</summary>
    public void Follow(int mix, DateTimeOffset now) => (Followed, switchedAt, readAt) = (mix, now, null);

    /// <summary>The mix to go to now, or null to stay.</summary>
    public int? Next(IReadOnlyDictionary<int, KlangMix> mixes, int count, DateTimeOffset now)
    {
        if (count < 1) return null;
        bool IsRead(int mix) => mixes.GetValueOrDefault(mix)?.ReadAt is not null;
        var all = Enumerable.Range(1, count);
        if (Followed is { } followed)
        {
            if (mixes.GetValueOrDefault(followed)?.ReadAt >= switchedAt) readAt ??= now;
            if (count == 1) return null;
            if (all.All(IsRead) ? now - switchedAt < Stay : readAt is { } at ? now - at < Rest : now - switchedAt < ReadLimit) return null;
        }
        // The next one that wasn't read, or just the next.
        var order = all.Select(n => ((Followed ?? 0) + n - 1) % count + 1).ToList();
        int pick = order.FirstOrDefault(n => !IsRead(n), order[0]);
        if (pick == Followed) return null;
        Follow(pick, now);
        return pick;
    }

    /// <summary>False while the followed mix may still be arriving. Its packets don't say which mix they're for, so leaving then would put the rest in the wrong one.</summary>
    public bool CanSwitch(IReadOnlyDictionary<int, KlangMix> mixes, DateTimeOffset now) =>
        Followed is not { } followed || (mixes.GetValueOrDefault(followed)?.ReadAt is { } read && read >= switchedAt ? now - read >= Rest : now - switchedAt >= ReadLimit);
}
