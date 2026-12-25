using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using NAudio.CoreAudioApi;
using NAudio.Wave;
using Relay.Core.Audio;

namespace Relay.Desktop;

/// <summary>For computers whose inputs Relay can't open, such as a developer's Mac.</summary>
public sealed class NoAudio : IAudioCapture
{
    /// <summary>What this computer has.</summary>
    public static IAudioCapture OrReal() => OperatingSystem.IsWindows() ? new WindowsAudio() : new NoAudio();

    public IReadOnlyList<AudioDevice> Devices() => [];
    public IDisposable Open(string? deviceId, int channel, AudioSamples heard) => throw new AudioException("No audio inputs on this computer.");
}

/// <summary>Microphones and interfaces, through Windows' own audio system. Other apps can use them at the same time.</summary>
[SupportedOSPlatform("windows")]
public sealed class WindowsAudio : IAudioCapture
{
    private const int AccessDenied = unchecked((int)0x80070005), InUse = unchecked((int)0x8889000A);

    public IReadOnlyList<AudioDevice> Devices()
    {
        try
        {
            using var all = new MMDeviceEnumerator();
            return [.. all.EnumerateAudioEndPoints(DataFlow.Capture, DeviceState.Active).Select(d =>
            {
                using (d) return new AudioDevice(d.ID, d.FriendlyName);
            })];
        }
        catch (COMException) { return []; }
    }

    public IDisposable Open(string? deviceId, int channel, AudioSamples heard)
    {
        MMDevice? device = null;
        try
        {
            using var all = new MMDeviceEnumerator();
            device = deviceId is null ? all.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Console) : all.GetDevice(deviceId);
            return new Listening(device, channel, heard);
        }
        catch (Exception e) when (e is COMException or UnauthorizedAccessException or InvalidOperationException or ArgumentException or NotSupportedException)
        {
            device?.Dispose();
            throw new AudioException(e.HResult switch
            {
                AccessDenied => "Windows isn't letting Relay use the microphone. Turn it on in Windows Settings › Privacy › Microphone, for desktop apps.",
                InUse => "Another app is using this device by itself.",
                _ => deviceId is null ? "This computer has no default input." : "This device isn't connected.",
            });
        }
    }

    private sealed class Listening : IDisposable
    {
        private readonly MMDevice device;
        private readonly WasapiRecorder capture;
        private readonly AudioSamples heard;
        private readonly int channel;
        private WaveFormat? format;
        private float[] samples = [];

        public Listening(MMDevice device, int channel, AudioSamples heard)
        {
            (this.device, this.channel, this.heard) = (device, channel, heard);
            // Without Windows' noise suppression and gain control where the device allows it, since those change what's measured.
            try { capture = Start(true); }
            catch (Exception e) when (e is InvalidOperationException or NotSupportedException) { capture = Start(false); }
        }

        private WasapiRecorder Start(bool raw)
        {
            var builder = new WasapiRecorderBuilder().WithDevice(device).WithSharedMode().WithEventSync().WithBufferLength(40);
            var recorder = (raw ? builder.WithRawMode() : builder).Build();
            recorder.DataAvailable += Hear;
            try { recorder.StartRecording(); }
            catch
            {
                recorder.Dispose();
                throw;
            }
            format = recorder.WaveFormat;
            return recorder;
        }

        private void Hear(ReadOnlySpan<byte> data, AudioClientBufferFlags flags, long at, long clock)
        {
            if (format is not { } now) return;
            int count = PcmSamples.Read(data, now.BitsPerSample, IsFloat(now), now.Channels, channel, ref samples);
            if ((flags & AudioClientBufferFlags.Silent) != 0) samples.AsSpan(0, count).Clear();
            if (count > 0) heard(samples.AsSpan(0, count), now.SampleRate);
        }

        private static bool IsFloat(WaveFormat format) => format.Encoding == WaveFormatEncoding.IeeeFloat
            || format is WaveFormatExtensible { SubFormat: var kind } && kind == new Guid("00000003-0000-0010-8000-00aa00389b71");

        public void Dispose()
        {
            capture.DataAvailable -= Hear;
            try { capture.Dispose(); }
            catch (COMException) { }
            device.Dispose();
        }
    }
}
