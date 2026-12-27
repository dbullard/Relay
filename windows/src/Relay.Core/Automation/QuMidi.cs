using System.Text.Json.Nodes;

namespace Relay.Core.Automation;

/// <summary>
/// The MIDI for a Qu console's actions, from Allen &amp; Heath's Qu-5/6/7 MIDI Protocol, with the parameter numbers Relay
/// for Mac uses. Qu-16, 24 and 32 speak another one.
/// </summary>
public static class QuMidi
{
    public const int Scenes = 300, Centre = 8191;

    public static readonly (string Value, string Name)[] Sources =
        [("input", "Input"), ("st1", "ST1"), ("st2", "ST2"), ("usb", "USB"), ("fxReturn", "FX Return"), ("group", "Group"), ("mix", "Mix"), ("lr", "LR"), ("dca", "DCA"), ("muteGroup", "Mute Group")];
    public static readonly (string Value, string Name)[] Destinations = [("lr", "Main"), ("mix", "Mix"), ("fxSend", "FX Send")];
    public static readonly (string Value, string Name)[] MuteModes = [("on", "On"), ("off", "Off"), ("toggle", "Toggle")];
    public static readonly (string Value, string Name)[] SceneModes = [("custom", "Custom"), ("next", "Next"), ("previous", "Previous")];
    public static readonly (string Value, string Name)[] Menu = [("level", "Level"), ("pan", "Pan"), ("mute", "Mute"), ("softKey", "Soft Key"), ("sceneRecall", "Scene Recall"), ("raw", "Advanced (Raw)")];

    public static JsonObject Create() => new()
    {
        ["id"] = Json.NewId(), ["kind"] = "sceneRecall", ["isEnabled"] = true, ["midiChannel"] = 1, ["sceneRecallMode"] = "custom", ["softKey"] = 1, ["sourceKind"] = "input", ["sourceIndex"] = 1,
        ["destinationKind"] = "lr", ["destinationIndex"] = 1, ["value"] = 0, ["boolValue"] = true, ["muteMode"] = "on", ["useManualParameter"] = false, ["manualMSB"] = 0, ["manualLSB"] = 0,
    };

    public static bool IsRaw(JsonObject a) => a.Bool("useManualParameter") == true;
    public static string MenuOf(JsonObject a) => IsRaw(a) ? "raw" : a.Str("kind") switch { "softKey" => "softKey", "sceneRecall" => "sceneRecall", "channelMute" or "groupMute" or "mixAssign" => "mute", "channelPan" => "pan", _ => "level" };
    public static int MostSources(string? kind) => kind switch { "input" => 32, "fxReturn" => 6, "group" or "mix" => 12, "dca" or "muteGroup" => 8, _ => 1 };
    public static int MostDestinations(string? kind) => kind switch { "mix" => 12, "fxSend" => 4, _ => 1 };

    public static int? Scene(JsonObject a) => a.Int("bank") is { } bank && a.Int("program") is { } program ? (bank - 1) * 128 + program : null;
    public static void SetScene(JsonObject a, int? scene)
    {
        a.Remove("bank");
        a.Remove("program");
        if (scene is { } n) (a["bank"], a["program"]) = ((Math.Clamp(n, 1, Scenes) - 1) / 128 + 1, (Math.Clamp(n, 1, Scenes) - 1) % 128 + 1);
    }

    public static int PanValue(int percent) => Math.Clamp(percent, -100, 100) is <= 0 and var p ? (100 + p) * Centre / 100 : Centre + Math.Clamp(percent, 0, 100) * 8192 / 100;
    public static int PanPercent(int value) => Math.Clamp(value, 0, 16383) is var v && v <= Centre ? Whole(v * 100.0 / Centre) - 100 : Whole((v - Centre) * 100.0 / 8192);

    // The audio taper table: dB, then the two bytes of its value.
    private static readonly (double Db, int Value)[] taper = [.. new (double, int, int)[]
    {
        (-80, 0x02, 0x40), (-75, 0x03, 0x40), (-70, 0x04, 0), (-65, 0x05, 0), (-60, 0x06, 0), (-55, 0x07, 0), (-50, 0x08, 0), (-45, 0x0C, 0), (-40, 0x0F, 0x40), (-38, 0x12, 0x40), (-36, 0x15, 0x40),
        (-35, 0x17, 0), (-34, 0x19, 0), (-33, 0x1A, 0x40), (-32, 0x1C, 0), (-31, 0x1D, 0x40), (-30, 0x1F, 0), (-29, 0x20, 0x40), (-28, 0x22, 0), (-27, 0x23, 0x40), (-26, 0x25, 0), (-25, 0x26, 0x40),
        (-24, 0x28, 0x40), (-23, 0x2A, 0), (-22, 0x2B, 0x40), (-21, 0x2D, 0), (-20, 0x2E, 0x40), (-19, 0x30, 0x40), (-18, 0x31, 0x40), (-17, 0x33, 0x40), (-16, 0x34, 0x40), (-15, 0x36, 0x40),
        (-14, 0x38, 0x40), (-13, 0x39, 0x40), (-12, 0x3B, 0x40), (-11, 0x3C, 0x40), (-10, 0x3E, 0x40), (-9, 0x41, 0x40), (-8, 0x44, 0x40), (-7, 0x48, 0), (-6, 0x4B, 0), (-5, 0x4E, 0x40), (-4, 0x52, 0x40),
        (-3, 0x56, 0x40), (-2, 0x5A, 0), (-1, 0x5E, 0), (0, 0x62, 0), (1, 0x65, 0x40), (2, 0x69, 0), (3, 0x6C, 0x40), (4, 0x70, 0x40), (5, 0x73, 0), (6, 0x75, 0x40), (7, 0x78, 0), (8, 0x7A, 0x40),
        (9, 0x7D, 0), (10, 0x7F, 0x40),
    }.Select(p => (p.Item1, (p.Item2 << 7) + p.Item3))];

    public static int FromDb(double db)
    {
        if (db <= -80) return 0;
        if (db >= 10) return taper[^1].Value;
        int i = Array.FindIndex(taper, p => p.Db >= db);
        var (low, high) = (taper[Math.Max(0, i - 1)], taper[i]);
        return high.Db == db ? high.Value : Whole(low.Value + (high.Value - low.Value) * (db - low.Db) / (high.Db - low.Db));
    }

    public static double ToDb(int value)
    {
        if (value <= taper[0].Value) return -80;
        if (value >= taper[^1].Value) return 10;
        int i = Array.FindIndex(taper, p => p.Value >= value);
        var (low, high) = (taper[i - 1], taper[i]);
        return low.Db + (high.Db - low.Db) * (value - low.Value) / (high.Value - low.Value);
    }

    private static int Whole(double value) => (int)Math.Round(value, MidpointRounding.AwayFromZero);

    private static string NameOf((string Value, string Name)[] names, string? value) => names.FirstOrDefault(n => n.Value == value).Name ?? names[0].Name;
    public static string Source(JsonObject a) => NameOf(Sources, a.Str("sourceKind")) + (a.Str("sourceKind") is "st1" or "st2" or "usb" or "lr" ? "" : $" {a.Int("sourceIndex") ?? 1}");
    public static string Destination(JsonObject a) => NameOf(Destinations, a.Str("destinationKind")) + (a.Str("destinationKind") is "lr" or null ? "" : $" {a.Int("destinationIndex") ?? 1}");
    public static string PanName(int percent) => percent == 0 ? "C" : percent < 0 ? $"L{-percent}" : $"R{percent}";
    public static string DbName(int value) => ToDb(value) is > -80 and var db ? db.ToString("0.0", System.Globalization.CultureInfo.CurrentCulture) : "-inf";

    public static string Summary(JsonObject a) => IsRaw(a) ? $"MSB {a.Int("manualMSB") ?? 0} · LSB {a.Int("manualLSB") ?? 0} · {a.Int("value") ?? 0}" : a.Str("kind") switch
    {
        "sceneRecall" => a.Str("sceneRecallMode") is "next" or "previous" ? NameOf(SceneModes, a.Str("sceneRecallMode")) : $"Scene {Scene(a) ?? 1}", "softKey" => $"#{a.Int("softKey") ?? 1}",
        "channelMute" or "groupMute" => $"{Source(a)} · {NameOf(MuteModes, a.Str("muteMode"))}", "mixAssign" => $"{Source(a)} → {Destination(a)} · {(a.Bool("boolValue") == false ? "Off" : "On")}",
        "channelPan" => $"{Source(a)} → {Destination(a)} · {PanName(PanPercent(a.Int("value") ?? 0))}", _ => $"{Source(a)} → {Destination(a)} · {DbName(a.Int("value") ?? 0)} dB",
    };

    /// <summary>Why it can't be sent as it's set up, or null.</summary>
    public static string? Problem(JsonObject a)
    {
        if (IsRaw(a)) return null;
        switch (a.Str("kind"))
        {
            case "softKey": return null;
            case "sceneRecall":
                return a.Str("sceneRecallMode") is "next" or "previous" || (Math.Max(1, a.Int("bank") ?? 1) - 1) * 128 + Math.Max(1, a.Int("program") ?? 1) is >= 1 and <= Scenes ? null : $"Qu scenes run from 1 to {Scenes}.";
            case "mixAssign": return "Mix Assign has no built-in mapping. Use Advanced (Raw) instead.";
        }
        if (Parameter(a) is not null) return null;
        return a.Str("kind") switch { "channelMute" or "groupMute" => $"The Qu has no mute for {Source(a)}.", "channelPan" => $"The Qu has no pan from {Source(a)} to {Destination(a)}.", _ => $"The Qu has no send from {Source(a)} to {Destination(a)}." };
    }

    /// <param name="channel">The MIDI channel, from 1.</param>
    public static byte[]? Bytes(JsonObject a, int channel)
    {
        int n = Math.Clamp(channel, 1, 16) - 1;
        byte[] Control(int number, int value) => [(byte)(0xB0 | n), (byte)number, (byte)Math.Clamp(value, 0, 127)];
        string? kind = a.Str("kind");
        if (kind == "softKey")
        {
            byte note = (byte)(0x30 + Math.Clamp(a.Int("softKey") ?? 1, 1, 16) - 1);
            return [(byte)(0x90 | n), note, 0x7F, (byte)(0x80 | n), note, 0];
        }
        if (kind == "sceneRecall")
        {
            int bank = Math.Max(1, a.Int("bank") ?? 1), program = Math.Max(1, a.Int("program") ?? 1);
            program = a.Str("sceneRecallMode") switch { "next" => Math.Min(128, program + 1), "previous" => Math.Max(1, program - 1), _ => program };
            return bank > 3 || program > 128 || (bank - 1) * 128 + program > Scenes ? null : [.. Control(0, bank - 1), (byte)(0xC0 | n), (byte)(program - 1)];
        }
        if (Parameter(a) is not var (msb, lsb)) return null;
        byte[] start = [.. Control(0x63, msb), .. Control(0x62, lsb)];
        int value = kind switch
        {
            "channelMute" or "groupMute" => a.Str("muteMode") switch { "off" => 0, "toggle" => -1, _ => 1 }, "mixAssign" => a.Bool("boolValue") == false ? 0 : 1, _ => Math.Clamp(a.Int("value") ?? 0, 0, 16383),
        };
        return value < 0 ? [.. start, .. Control(0x60, 0)] : [.. start, .. Control(0x06, value >> 7), .. Control(0x26, value & 0x7F)];
    }

    private static (int Msb, int Lsb)? Parameter(JsonObject a)
    {
        if (IsRaw(a)) return (Math.Clamp(a.Int("manualMSB") ?? 0, 0, 127), Math.Clamp(a.Int("manualLSB") ?? 0, 0, 127));
        string source = a.Str("sourceKind") ?? "input", to = a.Str("destinationKind") ?? "lr";
        int i = a.Int("sourceIndex") ?? 1, d = a.Int("destinationIndex") ?? 1;
        if (i < 1 || i > MostSources(source) && source is not ("st1" or "st2" or "usb" or "lr")) return null;
        switch (a.Str("kind"))
        {
            case "mixAssign": return null;
            case "channelMute" or "groupMute":
                return source switch
                {
                    "input" => (0, i - 1), "st1" => (0, 0x20), "st2" => (0, 0x22), "usb" => (0, 0x24), "fxReturn" => (0, 0x3C + i - 1), "lr" => (0, 0x44), "mix" => (0, 0x45 + i - 1),
                    "dca" => (2, i - 1), "muteGroup" => (4, i - 1), _ => null,
                };
            case "channelPan":
                if (to == "fxSend") return null;
                if (to == "mix")
                {
                    if (d is < 1 or > 12) return null;
                    // Aux 1 to 6 pan as pairs, by the odd one. A group has no send to its own mix.
                    if (d <= 6 && d % 2 == 0) d--;
                    if (source == "group" && (i == d || d <= 6 && i == d + 1)) return null;
                }
                return Channel(source, i) is { } from && Send(from, to, d) is var (msb, lsb) ? (msb + 0x10, lsb) : null;
            default:
                // A mix or LR as the source is that bus's own fader.
                if (source == "lr") return (0x4F, 0);
                if (source == "mix") return to == "fxSend" ? null : (0x4F, i);
                if (source == "group" && to == "mix" && i == d) return null;
                return Channel(source, i) is { } channel ? Send(channel, to, d) : null;
        }
    }

    private static int? Channel(string source, int i) => source switch
    {
        "input" => i - 1, "st1" => 0x20, "st2" => 0x22, "usb" => 0x24, "group" => 0x30 + i - 1, "fxReturn" => 0x3C + i - 1, _ => null,
    };

    private static (int, int)? Send(int channel, string to, int n)
    {
        if (to == "lr") return (0x40, channel);
        if (n < 1 || n > MostDestinations(to)) return null;
        int raw = to == "mix" ? 0x44 + channel * 12 + n - 1 : 0x14 + channel * 4 + n - 1;
        return ((to == "mix" ? 0x40 : 0x4C) + raw / 128, raw % 128);
    }
}
