using System.Collections.Concurrent;
using System.Globalization;
using System.Text;
using Relay.Core.Automation;

namespace Relay.Core.Gear;

/// <summary>One thing a mixing console is asked to do. Channels and scenes count from 1.</summary>
public abstract record ConsoleCommand
{
    public sealed record ChannelName(int Channel, string Name) : ConsoleCommand;

    /// <param name="Text">A scene's number, which a label can follow, such as "12 | Walk-in".</param>
    public sealed record Scene(string Text) : ConsoleCommand;
    public sealed record Mute(int Channel, bool On) : ConsoleCommand;

    /// <param name="Db">Decibels, down to -90 for off.</param>
    public sealed record Level(int Channel, double Db) : ConsoleCommand;

    /// <param name="Value">From -1, left, to 1, right.</param>
    public sealed record Pan(int Channel, double Value) : ConsoleCommand;
    public sealed record NewSnapshot(int Index) : ConsoleCommand;
    public sealed record SnapshotName(int Index, string Name) : ConsoleCommand;
    public sealed record NewCue(int Index, string Name) : ConsoleCommand;
    public sealed record NewSnippet(int Index, string Name) : ConsoleCommand;
    public sealed record SnippetName(int Index, string Name) : ConsoleCommand;
    public sealed record RawMidi(byte[] Bytes) : ConsoleCommand;

    /// <summary>A DiGiCo or VENUE message, with its one value.</summary>
    public sealed record Osc(string Address, object Value) : ConsoleCommand;

    /// <summary>What it does, in the words the Mac's Sandbox Mode uses.</summary>
    public string Describe() => this switch
    {
        ChannelName c => $"Channel {c.Channel} name “{c.Name}”", Scene c => $"Recall scene {c.Text}", Mute c => $"{(c.On ? "Mute" : "Unmute")} channel {c.Channel}",
        Level c => $"Channel {c.Channel} level {Number(c.Db)} dB", Pan c => $"Channel {c.Channel} pan {Number(c.Value)}", NewSnapshot c => $"Create snapshot {c.Index}",
        SnapshotName c => $"Snapshot {c.Index} name “{c.Name}”", NewCue c => $"Create cue {c.Index} “{c.Name}”", NewSnippet c => $"Create snippet {c.Index} “{c.Name}”",
        SnippetName c => $"Snippet {c.Index} name “{c.Name}”", RawMidi c => $"MIDI {string.Join(' ', c.Bytes.Select(b => b.ToString("X2")))}",
        Osc c => $"{c.Address} {(c.Value is bool on ? on ? "true" : "false" : Convert.ToString(c.Value, CultureInfo.InvariantCulture))}", _ => "",
    };

    private static string Number(double value) => value.ToString("0.##", CultureInfo.InvariantCulture);

    internal string Unsupported(string console) => $"{this switch
    {
        ChannelName => "Channel names", Scene => "Scene recall", Mute => "Channel mute", Level => "Channel level", Pan => "Channel pan", NewSnapshot => "Creating snapshots",
        SnapshotName => "Renaming snapshots", NewCue => "Creating cues", NewSnippet => "Creating snippets", SnippetName => "Renaming snippets", RawMidi => "MIDI messages",
        _ => console == "VENUE" ? "VENUE actions" : "DiGiCo actions",
    }} isn't supported on {console}";
}

/// <summary>How a batch went. Commands that couldn't be sent don't stop the ones after them.</summary>
public sealed class ConsoleResult
{
    private readonly List<string> failures = [];

    /// <summary>Null when everything was sent. Consoles don't confirm, so this can't say they did it.</summary>
    public string? Failure => failures.Count switch { 0 => null, 1 => failures[0], var n => $"{failures[0]} (and {n - 1} more)" };

    /// <summary>The fingerprint of a dLive's certificate, seen for the first time. Save it, and only that one is trusted from then on.</summary>
    public string? NewCertificate { get; internal set; }

    internal void Fail(string message) => failures.Add(message);
}

/// <summary>
/// Sends to mixing consoles, in the forms Relay for Mac's connectors use. It doesn't look at Live Mode, Hold or
/// Sandbox Mode: whoever calls it has to.
/// </summary>
public static class ConsoleCommands
{
    public const int X32Port = 10023, WingPort = 2223;
    private static readonly TimeSpan connectFor = TimeSpan.FromSeconds(3);

    // Two automations at once take turns with a console.
    private static readonly ConcurrentDictionary<string, SemaphoreSlim> turns = new(StringComparer.OrdinalIgnoreCase);

    /// <param name="password">A dLive's, for a TLS connection.</param>
    /// <param name="midi">Sends to a MIDI output on this computer, which is how a CL or QL is reached.</param>
    public static async Task<ConsoleResult> Send(DeviceProfile device, IReadOnlyList<ConsoleCommand> commands, GearNetwork network, CancellationToken stop,
        string? password = null, Func<byte[], int?, bool>? midi = null)
    {
        var result = new ConsoleResult();
        if (!device.IsEnabled)
        {
            result.Fail($"{device.Name} is disabled");
            return result;
        }
        var turn = turns.GetOrAdd(device.Id, _ => new(1));
        await turn.WaitAsync(stop);
        try
        {
            switch (device.Model?.Id)
            {
                case "DiGiCo": await Digico(device, commands, network, result, stop); break;
                case "Behringer_X32" or "Midas_M32": await X32(device, commands, network, result, stop); break;
                case "Behringer_Wing": await Wing(device, commands, network, result, stop); break;
                case "AH_dLive" or "AH_Avantis" or "AH_SQ": await AllenHeath(device, commands, network, result, password, stop); break;
                case "AH_Qu": await Qu(device, commands, network, result, stop); break;
                case "Yamaha_DM7" or "Yamaha_Rivage": await Yamaha(device, commands, network, result, stop); break;
                case "Yamaha_CL_QL": YamahaMidi(device, commands, result, midi); break;
                case "Avid_VenueS6L": await Venue(device, commands, network, result, stop); break;
                default: result.Fail($"Pick a model for {device.Name} in Settings › External Devices"); break;
            }
        }
        catch (GearException e) { result.Fail($"{device.Name}: {e.Message}"); }
        finally { turn.Release(); }
        return result;
    }

    // Numbers

    /// <summary>"12", "12.0" and "12 | Walk-in" are all 12. Null for anything else.</summary>
    public static int? SceneNumber(string text)
    {
        string[] parts = Token(text).Split('.', 2);
        return parts[0].Length is > 0 and <= 6 && parts[0].All(char.IsAsciiDigit) && (parts.Length == 1 || parts[1].Length > 0 && parts[1].All(c => c == '0')) ? int.Parse(parts[0], CultureInfo.InvariantCulture) : null;
    }

    private static string Token(string text)
    {
        text = text.Trim();
        int end = text.IndexOf('|') is >= 0 and var bar ? bar : text.IndexOf(':') is >= 0 and var colon ? colon : text.IndexOf(' ') is >= 0 and var space ? space : text.Length;
        return text[..end].Trim();
    }

    /// <summary>The fader position of an X32 for a level.</summary>
    public static float X32Fader(double db)
    {
        db = Math.Clamp(db, -90, 10);
        return (float)Math.Clamp(db >= -10 ? (db + 30) / 40 : db >= -30 ? (db + 50) / 80 : db >= -60 ? (db + 70) / 160 : (db + 90) / 480, 0, 1);
    }

    private static int Whole(double value) => (int)Math.Round(value, MidpointRounding.AwayFromZero);

    /// <summary>As much of a name as fits, without cutting a letter in two.</summary>
    private static string Fit(string name, int bytes)
    {
        var kept = new StringBuilder();
        int used = 0;
        foreach (var rune in name.EnumerateRunes())
        {
            if ((used += rune.Utf8SequenceLength) > bytes) break;
            kept.Append(rune.ToString());
        }
        return kept.ToString();
    }

    private static string First(string text, int letters) => new StringInfo(text) is { LengthInTextElements: var n } info && n > letters ? info.SubstringByTextElements(0, letters) : text;

    private static Task Osc(IGearDatagrams to, CancellationToken stop, string address, params object?[] values) => to.Send(new OscMessage(address, values).ToBytes(), stop);

    // DiGiCo

    private static async Task Digico(DeviceProfile device, IReadOnlyList<ConsoleCommand> commands, GearNetwork network, ConsoleResult result, CancellationToken stop)
    {
        using var to = await network.OpenUdp(device.Endpoint.Port > 0 ? device.Endpoint : device.Endpoint with { Port = 9000 }, 0, stop);
        // Snapshots sent any faster get lost.
        async Task Snapshot(string what, int index, object value)
        {
            await Osc(to, stop, $"/Snapshots/{what}/{Math.Max(0, index)}", value);
            await network.Wait(TimeSpan.FromMilliseconds(120), stop);
        }
        foreach (var command in commands)
        {
            switch (command)
            {
                case ConsoleCommand.ChannelName c: await Osc(to, stop, $"/Input_Channels/{Math.Max(1, c.Channel)}/Channel_Input/name", c.Name.Replace('"', '\'')); break;
                case ConsoleCommand.NewSnapshot c: await Snapshot("New_Snapshot", c.Index, 0); break;
                case ConsoleCommand.SnapshotName c: await Snapshot("Rename_Snapshot", c.Index, c.Name); break;
                case ConsoleCommand.Osc c: await Osc(to, stop, c.Address, c.Value); break;
                case ConsoleCommand.Scene c:
                    // Relay makes and names a snapshot here. DiGiCo's OSC can't recall one.
                    string text = c.Text.Trim();
                    string[] parts = text.Split(text.Contains('|') ? '|' : ':', 2);
                    if (!int.TryParse(parts[0].Trim(), out int index)) result.Fail($"Snapshot \"{text}\" has no snapshot number");
                    else
                    {
                        await Snapshot("New_Snapshot", index, 0);
                        await Snapshot("Rename_Snapshot", index, parts.Length > 1 ? parts[1].Trim() : $"Snapshot {index}");
                    }
                    break;
                default: result.Fail(command.Unsupported("DiGiCo")); break;
            }
        }
    }

    // X32 and M32

    private static async Task X32(DeviceProfile device, IReadOnlyList<ConsoleCommand> commands, GearNetwork network, ConsoleResult result, CancellationToken stop)
    {
        const string name = "X32/M32";
        using var to = await network.OpenUdp(device.Endpoint with { Port = X32Port }, 0, stop);
        await Osc(to, stop, "/xremote");
        bool Has(int channel)
        {
            if (channel is >= 1 and <= 32) return true;
            result.Fail($"Channel {channel} is out of range on {name} (1-32)");
            return false;
        }
        for (int i = 0; i < commands.Count; i++)
        {
            switch (commands[i])
            {
                case ConsoleCommand.ChannelName c when Has(c.Channel): await Osc(to, stop, $"/ch/{c.Channel:00}/config/name", First(c.Name, 12)); break;
                case ConsoleCommand.Mute c when Has(c.Channel): await Osc(to, stop, $"/ch/{c.Channel:00}/mix/on", c.On ? 0 : 1); break;
                case ConsoleCommand.Level c when Has(c.Channel): await Osc(to, stop, $"/ch/{c.Channel:00}/mix/fader", X32Fader(c.Db)); break;
                case ConsoleCommand.Pan c when Has(c.Channel): await Osc(to, stop, $"/ch/{c.Channel:00}/mix/pan", (float)((Math.Clamp(c.Value, -1, 1) + 1) / 2)); break;
                case ConsoleCommand.ChannelName or ConsoleCommand.Mute or ConsoleCommand.Level or ConsoleCommand.Pan: break;
                case ConsoleCommand.Scene c:
                    if (SceneNumber(c.Text) is { } scene) await Osc(to, stop, "/load", "scene", Math.Clamp(scene, 0, 99));
                    else result.Fail($"Scene number \"{c.Text.Trim()}\" isn't a whole number");
                    break;
                // Cue 1.0.1 is 101.
                case ConsoleCommand.NewCue c: await Osc(to, stop, "/add", "cue", 101 + Math.Max(0, c.Index), c.Name); break;
                case ConsoleCommand.NewSnippet c: await Osc(to, stop, "/add", "snippet", Math.Max(0, c.Index), c.Name); break;
                case ConsoleCommand.SnippetName c: await Osc(to, stop, $"/-show/showfile/snippet/{Math.Max(0, c.Index):000}/name", c.Name); break;
                case var other: result.Fail(other.Unsupported(name)); break;
            }
            // It forgets who's talking to it, and drops what comes too fast.
            if (i > 0 && i % 10 == 0) await Osc(to, stop, "/xremote");
            if (i < commands.Count - 1) await network.Wait(TimeSpan.FromMilliseconds(35), stop);
        }
    }

    // WING

    private static async Task Wing(DeviceProfile device, IReadOnlyList<ConsoleCommand> commands, GearNetwork network, ConsoleResult result, CancellationToken stop)
    {
        using var to = await network.OpenUdp(device.Endpoint with { Port = WingPort }, 0, stop);
        bool Has(int channel)
        {
            if (channel is >= 1 and <= 40) return true;
            result.Fail($"Channel {channel} is out of range on WING (1-40)");
            return false;
        }
        foreach (var command in commands)
        {
            switch (command)
            {
                case ConsoleCommand.ChannelName c when Has(c.Channel): await Osc(to, stop, $"/ch/{c.Channel}/name", Fit(c.Name, 16)); break;
                case ConsoleCommand.Mute c when Has(c.Channel): await Osc(to, stop, $"/ch/{c.Channel}/mute", c.On ? 1 : 0); break;
                case ConsoleCommand.Level c when Has(c.Channel): await Osc(to, stop, $"/ch/{c.Channel}/fdr", (float)Math.Clamp(c.Db, -144, 10)); break;
                case ConsoleCommand.Pan c when Has(c.Channel): await Osc(to, stop, $"/ch/{c.Channel}/pan", Whole(Math.Clamp(c.Value, -1, 1) * 100)); break;
                case ConsoleCommand.ChannelName or ConsoleCommand.Mute or ConsoleCommand.Level or ConsoleCommand.Pan: break;
                case ConsoleCommand.Scene c:
                    if (SceneNumber(c.Text) is not { } scene) result.Fail($"Scene number \"{c.Text.Trim()}\" isn't a whole number");
                    else if (scene is < 1 or > 16384) result.Fail($"Scene {scene} is out of range on WING (1-16384)");
                    else
                    {
                        await Osc(to, stop, "/$ctl/lib/$actionidx", scene);
                        await Osc(to, stop, "/$ctl/lib/$action", "GO");
                    }
                    break;
                default: result.Fail(command.Unsupported("WING")); break;
            }
        }
    }

    // Yamaha

    private static string? YamahaScene(string text) => decimal.TryParse(Token(text), NumberStyles.AllowDecimalPoint | NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out decimal n)
        ? Math.Round(n, 2).ToString("0.00", CultureInfo.InvariantCulture) : null;

    private static async Task Yamaha(DeviceProfile device, IReadOnlyList<ConsoleCommand> commands, GearNetwork network, ConsoleResult result, CancellationToken stop)
    {
        bool isRivage = device.Model!.Id == "Yamaha_Rivage";
        using var to = await network.OpenUdp(device.Endpoint.Port > 0 ? device.Endpoint : device.Endpoint with { Port = 49900 }, 0, stop);
        Task Set(string path, int channel, object value) => channel < 1 ? Task.CompletedTask : Osc(to, stop, $"/yosc:req/set/MIXER:Current/InCh/{path}/{channel}{(isRivage ? "/1" : "")}", value);
        foreach (var command in commands)
        {
            switch (command)
            {
                case ConsoleCommand.ChannelName c: if (First(c.Name.Trim(), 8) is { Length: > 0 } name) await Set("Label/Name", c.Channel, name); break;
                case ConsoleCommand.Mute c: await Set("Fader/On", c.Channel, c.On ? 0 : 1); break;
                case ConsoleCommand.Level c: await Set("Fader/Level", c.Channel, c.Db <= -90 ? -32768 : Math.Min(1000, Whole(c.Db * 100))); break;
                case ConsoleCommand.Pan c: await Set("ToSt/Pan", c.Channel, Whole(Math.Clamp(c.Value, -1, 1) * 63)); break;
                case ConsoleCommand.Scene c:
                    string most = isRivage ? "999.99" : "499.99";
                    if (Token(c.Text).Length == 0) result.Fail("Scene has no scene number");
                    else if (YamahaScene(c.Text) is not { } scene) result.Fail($"Scene \"{Token(c.Text)}\" isn't a scene number");
                    else if (decimal.Parse(scene, CultureInfo.InvariantCulture) is var n && (n < 1 || n > decimal.Parse(most, CultureInfo.InvariantCulture))) result.Fail($"Scene {scene} is out of range (1.00-{most})");
                    else await Osc(to, stop, "/yosc:req/ssrecallt_ex", isRivage ? "MIXER:Lib/Scene" : device.Json.Str("yamahaDm7SceneBank") ?? "scene_a", scene);
                    break;
                default: result.Fail(command.Unsupported(isRivage ? "RIVAGE PM" : "DM7")); break;
            }
        }
    }

    /// <summary>A CL or QL only takes Program Changes, over MIDI, which the Mac's settings match to scenes.</summary>
    private static void YamahaMidi(DeviceProfile device, IReadOnlyList<ConsoleCommand> commands, ConsoleResult result, Func<byte[], int?, bool>? midi)
    {
        foreach (var command in commands)
        {
            if (command is not ConsoleCommand.Scene c) result.Fail(command.Unsupported("CL/QL"));
            else if (Token(c.Text).Length == 0) result.Fail("Scene has no scene number");
            else if (YamahaScene(c.Text) is not { } scene) result.Fail($"Scene \"{Token(c.Text)}\" isn't a scene number");
            else if ((device.Json.Arr("yamahaProgramChangeMappings") ?? []).OfType<System.Text.Json.Nodes.JsonObject>().FirstOrDefault(m => YamahaScene(m.Str("sceneNumber") ?? "") == scene) is not { } mapping)
                result.Fail($"Scene {scene} has no Program Change mapping");
            else if (midi?.Invoke([0xC0, (byte)Math.Clamp(mapping.Int("program") ?? 0, 0, 127)], device.Json.Int("yamahaMidiOutputDestinationID")) != true) result.Fail($"Couldn’t send to {device.Name}: check the MIDI output");
        }
    }

    // Allen & Heath

    private static async Task<Stream> Connect(Endpoint endpoint, GearNetwork network, CancellationToken stop)
    {
        using var limited = CancellationTokenSource.CreateLinkedTokenSource(stop);
        limited.CancelAfter(connectFor);
        try { return await network.OpenTcp(endpoint, limited.Token); }
        catch (OperationCanceledException) when (!stop.IsCancellationRequested) { throw new GearException("The request timed out."); }
        catch (Exception e) when (e is System.Net.Sockets.SocketException or IOException) { throw new GearException(GearNetwork.Reason(e)); }
    }

    private static async Task Write(Stream to, byte[] data, CancellationToken stop)
    {
        try { await to.WriteAsync(data, stop); }
        catch (IOException e) { throw new GearException(GearNetwork.Reason(e)); }
    }

    private static async Task AllenHeath(DeviceProfile device, IReadOnlyList<ConsoleCommand> commands, GearNetwork network, ConsoleResult result, string? password, CancellationToken stop)
    {
        bool isDlive = device.Model!.Id == "AH_dLive", isSq = device.Model.Id == "AH_SQ";
        bool isSurface = isDlive && (device.Json.Str("consoleSubmodelIdentifier") ?? "").Contains("surface", StringComparison.OrdinalIgnoreCase), isSecure = isDlive && device.Json.Bool("consoleUseTLS") == true;
        string name = isSurface ? "dLive Surface" : isDlive ? "dLive MixRack" : isSq ? "SQ" : "Avantis";
        int port = isSurface ? isSecure ? 51329 : 51328 : isSecure ? 51327 : 51325, channels = isDlive ? 128 : isSq ? 64 : 96, scenes = isSq ? 300 : 500;
        int channel = (device.Json.Int("consoleBaseMidiChannel") ?? 0x0B) & 0x0F;
        Stream to;
        try
        {
            if (isSecure)
            {
                string? trusted = device.Json.Str("consoleTLSCertificateSHA256");
                (to, string seen) = await network.OpenTls(device.Endpoint with { Port = port }, trusted, stop);
                if (string.IsNullOrEmpty(trusted)) result.NewCertificate = seen;
            }
            else to = await Connect(device.Endpoint with { Port = port }, network, stop);
        }
        catch (GearException e)
        {
            result.Fail($"Couldn't connect to the {name}: {e.Message}");
            return;
        }
        await using (to)
        {
            if (isSecure)
            {
                await Write(to, Encoding.ASCII.GetBytes($"{device.Json.Int("consoleTLSUserProfile") ?? 1:X2},{password}"), stop);
                if (await SignIn(to, stop) is { } refused)
                {
                    result.NewCertificate = null;
                    result.Fail($"Couldn't connect to the {name}: {refused}");
                    return;
                }
            }
            foreach (var command in commands)
            {
                switch (command)
                {
                    // An SQ has no message for names, and ignores a dLive's.
                    case ConsoleCommand.ChannelName c when !isSq:
                        if (c.Channel < 1 || c.Channel > channels) result.Fail($"Channel {c.Channel} name wasn't sent: {(isDlive ? "dLive" : "Avantis")} input out of range (1..{channels})");
                        else await Write(to, [0xF0, 0, 0, 0x1A, 0x50, 0x10, 1, 0, (byte)channel, 3, (byte)(c.Channel - 1), .. Encoding.UTF8.GetBytes(First(c.Name, isDlive ? 16 : 8)), 0xF7], stop);
                        break;
                    case ConsoleCommand.Scene c:
                        if (SceneNumber(c.Text) is not { } scene) result.Fail($"Scene \"{c.Text.Trim()}\" has no scene number");
                        else if (scene < 1 || scene > scenes) result.Fail($"Scene {scene} wasn't recalled: Scene {scene} is out of range (1...{scenes})");
                        else await Write(to, SceneRecall(scene, channel), stop);
                        break;
                    default: result.Fail(command.Unsupported(name)); break;
                }
            }
        }
    }

    private static byte[] SceneRecall(int scene, int channel) => [(byte)(0xB0 | channel), 0, (byte)((scene - 1) / 128), (byte)(0xC0 | channel), (byte)((scene - 1) % 128)];

    private static async Task<string?> SignIn(Stream from, CancellationToken stop)
    {
        using var limited = CancellationTokenSource.CreateLinkedTokenSource(stop);
        limited.CancelAfter(connectFor);
        var heard = new StringBuilder();
        var buffer = new byte[256];
        try
        {
            while (true)
            {
                int n = await from.ReadAsync(buffer, limited.Token);
                if (n == 0) return "Connection closed before dLive TLS authentication completed";
                heard.Append(Encoding.ASCII.GetString(buffer, 0, n));
                if (heard.ToString().Contains("AuthOK", StringComparison.Ordinal)) return null;
                if (heard.ToString().Contains("AuthFail", StringComparison.OrdinalIgnoreCase)) return "dLive TLS authentication failed";
            }
        }
        catch (OperationCanceledException) when (!stop.IsCancellationRequested) { return "Timed out waiting for dLive TLS authentication confirmation"; }
        catch (IOException e) { return GearNetwork.Reason(e); }
    }

    private static async Task Qu(DeviceProfile device, IReadOnlyList<ConsoleCommand> commands, GearNetwork network, ConsoleResult result, CancellationToken stop)
    {
        Stream to;
        try { to = await Connect(device.Endpoint, network, stop); }
        catch (GearException e)
        {
            result.Fail($"Couldn't connect to the Qu: {e.Message}");
            return;
        }
        await using (to)
            foreach (var command in commands)
                switch (command)
                {
                    case ConsoleCommand.RawMidi c: await Write(to, c.Bytes, stop); break;
                    case ConsoleCommand.Scene c:
                        if (SceneNumber(c.Text) is not { } scene) result.Fail("Scene has no scene number");
                        else if (scene is < 1 or > 300) result.Fail($"Scene {scene} is out of range (1...300)");
                        else await Write(to, SceneRecall(scene, (device.Json.Int("consoleBaseMidiChannel") ?? 0) & 0x0F), stop);
                        break;
                    default: result.Fail(command.Unsupported("Qu")); break;
                }
    }

    // Avid VENUE

    /// <summary>An OSC packet as VENUE takes it over TCP: between two END bytes, or with its length in front.</summary>
    public static byte[] Framed(byte[] packet, bool isLength) => isLength
        ? [(byte)(packet.Length >> 24), (byte)(packet.Length >> 16), (byte)(packet.Length >> 8), (byte)packet.Length, .. packet]
        : [0xC0, .. packet.SelectMany(b => b switch { 0xC0 => new byte[] { 0xDB, 0xDC }, 0xDB => [0xDB, 0xDD], _ => [b] }), 0xC0];

    private static async Task Venue(DeviceProfile device, IReadOnlyList<ConsoleCommand> commands, GearNetwork network, ConsoleResult result, CancellationToken stop)
    {
        if (device.Endpoint.Host.Trim().Length == 0 || device.Endpoint.Port == 0)
        {
            result.Fail("VENUE host or port isn't set");
            return;
        }
        var packets = new List<byte[]>();
        foreach (var command in commands)
        {
            if (command is not ConsoleCommand.Osc c) result.Fail(command.Unsupported("VENUE"));
            else if (c.Address.Trim().Length == 0) result.Fail("VENUE action has no OSC address");
            else packets.Add(new OscMessage(c.Address.Trim(), [c.Value]).ToBytes());
        }
        if (packets.Count == 0) return;
        if (device.Json.Str("venueTransportMode") == "udp")
        {
            using var over = await network.OpenUdp(device.Endpoint, 0, stop);
            foreach (byte[] packet in packets) await over.Send(packet, stop);
            return;
        }
        Stream to;
        try { to = await Connect(device.Endpoint, network, stop); }
        catch (GearException)
        {
            result.Fail("Couldn't connect to the VENUE console over TCP");
            return;
        }
        await using (to)
            foreach (byte[] packet in packets) await Write(to, Framed(packet, device.Json.Str("venueOSCFraming") == "lengthPrefix"), stop);
    }
}
