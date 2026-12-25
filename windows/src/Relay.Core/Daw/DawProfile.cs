using System.Text.Json.Nodes;

namespace Relay.Core.Daw;

public enum DawCommand { Rewind, Stop, Play, Record, FastForward }

public enum DawProtocol { Mmc, Mcu, Hui }

/// <summary>What Relay knows about one kind of DAW: how to talk to it and how to set it up.</summary>
/// <param name="Surface">The protocol its buttons and counter use. Null has neither, only MIDI timecode and MMC.</param>
/// <param name="AnswersPings">It only counts Relay as connected while Relay answers it.</param>
public sealed record DawProfile(string Id, string Title, string Protocol, DawProtocol? Surface, string Setup, string Counter, string Formats, string Notes, bool AnswersPings = false)
{
    /// <summary>These two are in every Relay. The others are in the Mac app's Preview.</summary>
    public static readonly DawProfile ProTools = new("proToolsHUI", "Pro Tools HUI", "HUI", DawProtocol.Hui,
        "In Pro Tools, enable the MIDI port under Setup › MIDI › MIDI Input Devices, then under Setup › Peripherals › MIDI Controllers set Type to HUI and choose the port for Receive From and Send To. Pro Tools on this PC needs a virtual MIDI cable, such as loopMIDI, one for each direction.",
        "Pro Tools main counter over HUI SysEx", "SMPTE, Bars|Beats, Feet+Frames, Minutes:Seconds, Samples, or other Pro Tools main counter modes",
        "The HUI display follows the Pro Tools main counter only. It does not expose the Pro Tools sub counter.", true);

    public static readonly DawProfile Generic = new("genericHUI", "Generic HUI", "HUI", DawProtocol.Hui, "Configure the DAW or device as a HUI control surface and assign Relay MIDI In and Out ports.",
        "HUI display", "Explicit timecode, bars/beats, feet+frames, samples, or raw fallback", "This is the most conservative HUI profile.");

    public static readonly IReadOnlyList<DawProfile> All =
    [
        ProTools,
        new("logicProHUI", "Logic Pro HUI", "HUI", DawProtocol.Hui, "Logic Pro > Control Surfaces > Setup > New > Install: select HUI, then assign MIDI In and MIDI Out.", "Logic HUI display",
            "SMPTE or Bars/Beats/Divisions/Ticks", "Dotted or pipe-separated musical counters are treated as bars/beats."),
        new("reaperHUI", "REAPER HUI", "HUI", DawProtocol.Hui, "Options > Preferences > Control/OSC/web: add HUI and assign MIDI In and MIDI Out.", "REAPER HUI display",
            "Varies by control surface setup; obvious timecode and musical counters are detected", "Relay preserves raw REAPER display text unless the format is obvious."),
        new("reaperMCU", "REAPER MCU", "Mackie Control Universal", DawProtocol.Mcu, "Options > Preferences > Control/OSC/web: add Mackie Control Universal and assign MIDI In and MIDI Out.", "REAPER MCU display",
            "REAPER Mackie Control counter display; obvious timecode and musical counters are detected",
            "Use this when REAPER is set to Mackie Universal. HUI Partial may accept buttons but usually does not send the counter Relay needs."),
        new("cubaseNuendoHUI", "Cubase/Nuendo HUI", "HUI compatibility", DawProtocol.Hui, "Studio Setup: add Mackie HUI and assign MIDI ports.", "Cubase/Nuendo HUI-compatible display",
            "DAW main counter formats; conservative parsing", "Relay prefers raw fallback over forced formatting for this profile."),
        new("digitalPerformerHUI", "Digital Performer HUI", "HUI compatibility", DawProtocol.Hui, "Control Surface Setup: add or select HUI and assign MIDI ports.", "Digital Performer HUI-compatible display",
            "DAW main counter formats; conservative parsing", "Relay preserves raw display unless the format is confidently detected."),
        Generic,
        new("genericMTCMMC", "Generic MTC/MMC", "MTC/MMC", null, "Configure the DAW or device to send MIDI Timecode and receive MIDI Machine Control on the selected ports.", "MIDI Timecode", "MTC timecode only",
            "Use this when the DAW does not provide a HUI display counter."),
    ];

    /// <summary>The names older versions saved are still read.</summary>
    public static DawProfile From(string? id) => All.FirstOrDefault(p => p.Id == id) ?? id switch
    {
        "logicPro" => From("logicProHUI"), "mackieControlUniversal" => From("reaperMCU"), "genericMMC" => From("genericMTCMMC"), _ => ProTools,
    };

    public DawProtocol Preferred => Surface ?? DawProtocol.Mmc;

    /// <summary>Its counter comes with its buttons. Without that there's only timecode.</summary>
    public bool HasCounter => Surface is not null;
}

/// <summary>A DAW Transport tile's settings.</summary>
/// <param name="Timecode">Shows MIDI timecode in place of the DAW's own counter.</param>
/// <param name="Both">Shows timecode under the DAW's counter.</param>
public sealed record DawTransportSettings(DawProfile Daw, string Name, int? Input, int? Output, bool Timecode, bool Both, bool ShowsTitle, bool ShowsCounter, bool ShowsButtons, bool ShowsDetails)
{
    public const string Key = "dawTransportConfig", OldKey = "proToolsTransportConfig";

    // What a Mac saves for its own "Relay HUI In" and "Relay HUI Out" ports. Windows can't make ports.
    public const int MacInput = 0x52484931, MacOutput = 0x52484F31;

    public static DawTransportSettings From(ModuleModel module)
    {
        var o = module.Json.Obj(Key) ?? module.Json.Obj(OldKey) ?? new JsonObject();
        var daw = DawProfile.From(o.Str("dawType"));
        // "clock" is a choice from older versions that shows the DAW's counter now.
        bool timecode = !daw.HasCounter || o.Str("displayMode") == "timecode";
        return new(daw, o.Str("connectionName")?.Trim() ?? "", o.Int("midiInputSourceID"), o.Int("midiOutputDestinationID"), timecode,
            !timecode && daw != DawProfile.ProTools && (o.Bool("appendMTCToDAWDisplay") ?? false),
            o.Bool("showHeader") ?? true, o.Bool("showTimer") ?? true, o.Bool("showTransportButtons") ?? true, o.Bool("showDebugUI") ?? false);
    }

    /// <summary>The settings to change. A tile from an old version moves to the name they have now.</summary>
    public static JsonObject Edit(ModuleModel module)
    {
        if (module.Json.Obj(Key) is null && module.Json.Obj(OldKey) is { } old)
        {
            module.Json.Remove(OldKey);
            module.Json[Key] = old;
        }
        return module.Config(Key);
    }
}

/// <summary>The bytes that press a DAW's transport buttons.</summary>
public static class DawMessages
{
    private const byte Zone = 0x0E;

    /// <summary>Pro Tools asks "are you there?" about once a second.</summary>
    public static readonly byte[] Ping = [0x90, 0, 0], PingReply = [0x90, 0, 0x7F];

    public static bool HasPing(ReadOnlySpan<byte> bytes) => bytes.IndexOf(Ping) >= 0;

    private static byte Port(DawCommand command) => command switch { DawCommand.Rewind => 1, DawCommand.FastForward => 2, DawCommand.Stop => 3, DawCommand.Play => 4, _ => 5 };

    /// <summary>What's really used. HUI needs the DAW to hear Relay's answers, so without the input it falls back to plain MMC.</summary>
    public static DawProtocol Protocol(DawProfile daw, bool hasInput, bool hasOutput) =>
        !hasOutput || daw.Preferred == DawProtocol.Hui && daw.AnswersPings && !hasInput ? DawProtocol.Mmc : daw.Preferred;

    /// <summary>One message at a time, since not every Windows driver takes two at once.</summary>
    public static byte[][] Press(DawCommand command, DawProtocol protocol) => protocol switch
    {
        DawProtocol.Hui => [[0xB0, 0x0F, Zone], [0xB0, 0x2F, (byte)(0x40 | Port(command))]],
        DawProtocol.Mcu => [[0x90, (byte)(0x5A + Port(command)), 0x7F]],
        _ => [[0xF0, 0x7F, 0x7F, 0x06, command switch { DawCommand.Stop => 1, DawCommand.Play => 2, DawCommand.FastForward => 4, DawCommand.Rewind => 5, _ => 6 }, 0xF7]],
    };

    /// <summary>Lets go of the button. MMC has nothing to let go of.</summary>
    public static byte[][] Release(DawCommand command, DawProtocol protocol) => protocol switch
    {
        DawProtocol.Hui => [[0xB0, 0x0F, Zone], [0xB0, 0x2F, Port(command)]], DawProtocol.Mcu => [[0x80, (byte)(0x5A + Port(command)), 0]], _ => [],
    };

    internal static DawCommand? CommandOf(int port) => port switch
    {
        1 => DawCommand.Rewind, 2 => DawCommand.FastForward, 3 => DawCommand.Stop, 4 => DawCommand.Play, 5 => DawCommand.Record, _ => null,
    };
}
