using System.Net.Sockets;
using System.Text;

namespace Relay.Core.Gear;

/// <summary>Reads the input names of a dLive or Avantis. It only asks.</summary>
public static class ConsoleNames
{
    private static readonly byte[] Start = [0xF0, 0, 0, 0x1A, 0x50, 0x10, 1, 0];

    /// <summary>Over TLS a dLive wants a password before it answers, which this doesn't do.</summary>
    public static bool CanRead(DeviceProfile device) => device.Kind == DeviceProfile.Console && device.Model?.Id is "AH_dLive" or "AH_Avantis" && device.Json.Bool("consoleUseTLS") != true;

    /// <summary>Asks for one name at a time, as the console answers. Ends early when it stops answering.</summary>
    public static async Task Read(DeviceProfile device, GearNetwork network, Action<int, string> heard, CancellationToken stop)
    {
        bool isDlive = device.Model?.Id == "AH_dLive", isSurface = isDlive && (device.Json.Str("consoleSubmodelIdentifier") ?? "").Contains("surface", StringComparison.OrdinalIgnoreCase);
        byte channel = (byte)((device.Json.Int("consoleBaseMidiChannel") ?? 0x0B) & 0x0F);
        try
        {
            using var limited = CancellationTokenSource.CreateLinkedTokenSource(stop);
            limited.CancelAfter(TimeSpan.FromSeconds(5));
            await using var line = await network.OpenTcp(device.Endpoint with { Port = isSurface ? 51328 : 51325 }, limited.Token);
            var held = new List<byte>();
            var buffer = new byte[1024];
            for (int input = 1, missed = 0; input <= (isDlive ? 128 : 96) && missed < 3; input++)
            {
                using var turn = CancellationTokenSource.CreateLinkedTokenSource(stop);
                turn.CancelAfter(TimeSpan.FromSeconds(1));
                try
                {
                    await line.WriteAsync((byte[])[.. Start, channel, 1, (byte)(input - 1), 0xF7], turn.Token);
                    while (Answer(held, channel, (byte)(input - 1)) is var name)
                    {
                        if (name is not null)
                        {
                            heard(input, name);
                            break;
                        }
                        int count = await line.ReadAsync(buffer, turn.Token);
                        if (count == 0) return;
                        held.AddRange(buffer.AsSpan(0, count));
                    }
                    missed = 0;
                }
                catch (OperationCanceledException) when (!stop.IsCancellationRequested) { missed++; }
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception e) when (e is IOException or SocketException or GearException) { }
    }

    /// <summary>Takes whole messages off the front until the one that answers. Faders and mutes that move meanwhile come in between.</summary>
    private static string? Answer(List<byte> held, byte channel, byte note)
    {
        while (held.IndexOf(0xF7) is var end and >= 0)
        {
            int start = held.LastIndexOf(0xF0, end);
            byte[] message = start < 0 ? [] : [.. held[start..end]];
            held.RemoveRange(0, end + 1);
            byte[] wanted = [.. Start, channel, 2, note];
            if (message.AsSpan().StartsWith(wanted)) return Encoding.UTF8.GetString(message, wanted.Length, message.Length - wanted.Length).Trim('\0', ' ');
        }
        return null;
    }
}
