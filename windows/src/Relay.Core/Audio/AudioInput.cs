using System.Text.Json.Nodes;

namespace Relay.Core.Audio;

/// <summary>A microphone or interface channel this computer measures. Tiles hold its id, so a calibration covers every tile that uses it.</summary>
public sealed class AudioInput(JsonObject json) : JsonModel(json)
{
    /// <summary>Where <see cref="Gear.Connections"/> keeps these.</summary>
    public const string Kind = "audioInputs";
    public const int MostChannels = 32;

    public string Name { get => Json.Str("name") ?? "Input"; set => Json["name"] = value; }

    /// <summary>Null follows the computer's default input.</summary>
    public string? DeviceId
    {
        get => Json.Str("deviceUID");
        set { if (value is null) Json.Remove("deviceUID"); else Json["deviceUID"] = value; }
    }

    /// <summary>Counted from 0.</summary>
    public int Channel { get => Math.Clamp(Json.Int("channelIndex") ?? 0, 0, MostChannels - 1); set => Json["channelIndex"] = value; }

    /// <summary>Added to every level from this input, so it reads in dB SPL.</summary>
    public double Calibration { get => Json.Num("calibrationOffsetDb") ?? 0; set => Json["calibrationOffsetDb"] = Math.Clamp(value, -200, 200); }

    public RelayColor Color { get => RelayColor.From(Json.Obj("color")) ?? RelayColor.White; set => Json["color"] = value.ToJson(); }

    public static AudioInput Create(string name) => new(new()
    {
        ["id"] = Relay.Core.Json.NewId(), ["name"] = name, ["channelIndex"] = 0, ["calibrationOffsetDb"] = 0.0, ["color"] = RelayColor.White.ToJson(),
    });
}

public sealed record AudioDevice(string Id, string Name);

/// <summary>One channel's samples, from -1 to 1, and their rate. Comes in on the device's own thread.</summary>
public delegate void AudioSamples(ReadOnlySpan<float> samples, double rate);

/// <summary>The computer's audio inputs.</summary>
public interface IAudioCapture
{
    IReadOnlyList<AudioDevice> Devices();

    /// <summary>
    /// Listens to one channel until disposed. A device with fewer channels gives its last one. Throws
    /// <see cref="AudioException"/> when the device isn't there or won't open.
    /// </summary>
    IDisposable Open(string? deviceId, int channel, AudioSamples heard);
}

public sealed class AudioException(string message) : Exception(message);
