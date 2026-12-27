using System.Buffers;
using System.Formats.Tar;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using Avalonia.Threading;
using ICSharpCode.SharpZipLib;
using ICSharpCode.SharpZipLib.BZip2;
using Relay.Core.Gear;
using Relay.Core.Speech;
using SherpaOnnx;

namespace Relay.Desktop;

/// <summary>A speech model that can be downloaded. They're too big to come with Relay, and have licenses of their own.</summary>
/// <param name="IsPlain">It hears neither capitals nor punctuation.</param>
/// <param name="HearsMany">It hears every language in <see cref="Languages"/>, rather than English alone.</param>
public sealed record SpeechModel(string Id, string Title, string About, Uri Address, string Sha256, long Bytes, string License, string Page, bool IsPlain, bool HearsMany = false)
{
    private const string Releases = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/";
    public static readonly IReadOnlyList<string> Files = ["encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"];

    public static readonly IReadOnlyList<SpeechModel> All =
    [
        new("nemotron-560ms-2026-04", "Best", "English, with capitals and punctuation. Uses about 1 GB of memory and 650 MB of disk space.",
            new(Releases + "sherpa-onnx-nemotron-speech-streaming-en-0.6b-560ms-int8-2026-04-25.tar.bz2"), "78e2b79fcf7271553a74402a76b771b09ea40117a39566a79f52235b23db6358", 463_945_051,
            "NVIDIA Open Model License", "https://huggingface.co/nvidia/nemotron-speech-streaming-en-0.6b", false),
        new("fastconformer-480ms-2025-07", "Small", "English, without punctuation. Uses about 300 MB of memory and 140 MB of disk space, and is easier on an older PC.",
            new(Releases + "sherpa-onnx-nemo-streaming-fast-conformer-transducer-en-480ms-int8.tar.bz2"), "da93061cbf7b708b6b65976f70b29f519be29df750d8cdcabf98c65645930f13", 105_913_204,
            "CC BY 4.0", "https://huggingface.co/nvidia/stt_en_fastconformer_hybrid_large_streaming_multi", true),
        new("nemotron-3.5-560ms-2026-06", "Other languages", "Spanish, French, German, Portuguese, Korean and many more, with capitals and punctuation. English works too, but Best is better at it. Uses about 1.1 GB of memory and 690 MB of disk space.",
            new(Releases + "sherpa-onnx-nemotron-3.5-asr-streaming-0.6b-560ms-int8-2026-06-11.tar.bz2"), "c6bf5e0df765f9d5b43bc9e0536d4b4b3e7d40bdf5ecf13e45f134c51c05ae3a", 475_271_763,
            "OpenMDW License 1.1", "https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b", false, true),
    ];

    /// <summary>Listens for whichever language is spoken.</summary>
    public const string AnyLanguage = "auto";

    /// <summary>
    /// What a model that hears many can be told to listen for. The model knows eight more, which NVIDIA says need
    /// training before they're of use.
    /// </summary>
    public static readonly IReadOnlyList<(string Value, string Name)> Languages =
    [
        (AnyLanguage, "Automatic"), ("ar-AR", "Arabic"), ("bg-BG", "Bulgarian"), ("zh-CN", "Chinese (Mandarin)"), ("hr-HR", "Croatian"), ("cs-CZ", "Czech"), ("da-DK", "Danish"), ("nl-NL", "Dutch"),
        ("en-GB", "English (UK)"), ("en-US", "English (US)"), ("et-EE", "Estonian"), ("fi-FI", "Finnish"), ("fr-CA", "French (Canada)"), ("fr-FR", "French (France)"), ("de-DE", "German"), ("hi-IN", "Hindi"),
        ("hu-HU", "Hungarian"), ("it-IT", "Italian"), ("ja-JP", "Japanese"), ("ko-KR", "Korean"), ("nb-NO", "Norwegian"), ("pl-PL", "Polish"), ("pt-BR", "Portuguese (Brazil)"), ("pt-PT", "Portuguese (Portugal)"),
        ("ro-RO", "Romanian"), ("ru-RU", "Russian"), ("sk-SK", "Slovak"), ("es-ES", "Spanish (Spain)"), ("es-US", "Spanish (US)"), ("sv-SE", "Swedish"), ("tr-TR", "Turkish"), ("uk-UA", "Ukrainian"), ("vi-VN", "Vietnamese"),
    ];

    public string Size => $"{Bytes / 1_000_000} MB";
}

/// <summary>
/// The speech model on this computer: downloading it, and keeping it in memory while something listens. The
/// sound never leaves the computer.
/// </summary>
public sealed class Speech
{
    private const string ChosenKey = "speechModel", LanguageKey = "speechLanguage";
    private static readonly TimeSpan stall = TimeSpan.FromSeconds(60);

    private readonly Connections saved;
    private readonly string folder;
    private readonly HttpClient http;
    private readonly Func<SpeechModel, string, ISpeechRecognizer> open;
    private readonly Lock gate = new();
    private readonly DispatcherTimer unload = new() { Interval = TimeSpan.FromSeconds(30) };
    private CancellationTokenSource? downloading;
    private (SpeechModel Model, ISpeechRecognizer Recognizer)? loaded;
    private int users;

    /// <summary>A model was chosen, downloaded or removed.</summary>
    public event Action? Changed;

    /// <param name="open">Loads a model from its folder. Tests put a stand-in here.</param>
    public Speech(Connections saved, string folder, HttpMessageHandler? handler = null, Func<SpeechModel, string, ISpeechRecognizer>? open = null, IReadOnlyList<SpeechModel>? models = null)
    {
        (this.saved, this.folder, Models) = (saved, folder, models ?? SpeechModel.All);
        http = new(handler ?? new SocketsHttpHandler { ConnectTimeout = TimeSpan.FromSeconds(20) }) { Timeout = Timeout.InfiniteTimeSpan };
        this.open = open ?? ((model, from) => new SherpaRecognizer(model, from));
        unload.Tick += (_, _) => Unload();
    }

    public IReadOnlyList<SpeechModel> Models { get; }

    public SpeechModel Chosen
    {
        get => Models.FirstOrDefault(m => m.Id == saved.Value(ChosenKey)) ?? Models[0];
        set
        {
            saved.SetValue(ChosenKey, value.Id);
            Changed?.Invoke();
        }
    }

    /// <summary>The language to listen for, or null when the chosen model only hears one.</summary>
    public string? Language
    {
        get => !Chosen.HearsMany ? null : saved.Value(LanguageKey) is { } code && SpeechModel.Languages.Any(l => l.Value == code) ? code : SpeechModel.AnyLanguage;
        set
        {
            saved.SetValue(LanguageKey, value);
            Changed?.Invoke();
        }
    }

    private string Folder(SpeechModel model) => Path.Combine(folder, model.Id);
    public bool IsInstalled(SpeechModel model) => SpeechModel.Files.All(f => File.Exists(Path.Combine(Folder(model), f)));
    public bool IsReady => IsInstalled(Chosen);

    // Downloading

    /// <summary>The one being downloaded, and how much of it is here, from 0 to 1.</summary>
    public (SpeechModel Model, double Part)? Progress { get; private set; }
    public string? Problem { get; private set; }

    public void CancelDownload() => downloading?.Cancel();

    public async Task Download(SpeechModel model)
    {
        if (downloading is not null) return;
        using var stop = downloading = new();
        (Progress, Problem) = ((model, 0), null);
        Changed?.Invoke();
        // Unpacked beside its place, and moved there once it's all been checked.
        string temporary = Folder(model) + ".part";
        try
        {
            await Task.Run(() => Fetch(model, temporary, part => Dispatcher.UIThread.Post(() => { if (Progress is not null) Progress = (model, part); }), stop.Token));
        }
        catch (OperationCanceledException) when (stop.IsCancellationRequested) { }
        catch (OperationCanceledException) { Problem = "The download stopped. Check the internet connection and try again."; }
        catch (HttpRequestException) { Problem = "The speech model couldn't be downloaded. Check the internet connection and try again."; }
        catch (Exception e) when (e is InvalidDataException or SharpZipBaseException or FormatException or EndOfStreamException) { Problem = "The download was damaged, so it wasn't kept. Try again."; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Problem = $"The speech model couldn't be saved: {e.Message}"; }
        Delete(temporary);
        (downloading, Progress) = (null, null);
        Changed?.Invoke();
    }

    private async Task Fetch(SpeechModel model, string temporary, Action<double> progress, CancellationToken stop)
    {
        Delete(temporary);
        Directory.CreateDirectory(temporary);
        using var response = await http.GetAsync(model.Address, HttpCompletionOption.ResponseHeadersRead, stop);
        response.EnsureSuccessStatusCode();
        await using var body = await response.Content.ReadAsStreamAsync(stop);
        using var hashed = new Hashed(body, model.Bytes, progress, stop);
        await using (var unpacked = new BZip2InputStream(hashed) { IsStreamOwner = false })
        await using (var tar = new TarReader(unpacked))
            while (tar.GetNextEntry() is { } entry)
                // Only the files that are used, by their own names.
                if (entry.DataStream is { } data && SpeechModel.Files.FirstOrDefault(f => f == Path.GetFileName(entry.Name)) is { } name)
                    await using (var file = File.Create(Path.Combine(temporary, name))) await data.CopyToAsync(file, stop);
        if (hashed.Finish() != model.Sha256 || SpeechModel.Files.Any(f => !File.Exists(Path.Combine(temporary, f)))) throw new InvalidDataException();
        Delete(Folder(model));
        Directory.Move(temporary, Folder(model));
    }

    public void Remove(SpeechModel model)
    {
        try { if (Directory.Exists(Folder(model))) Directory.Delete(Folder(model), true); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Problem = "The speech model is in use. Turn off Live Transcription and try again."; }
        Changed?.Invoke();
    }

    private static void Delete(string path)
    {
        try { if (Directory.Exists(path)) Directory.Delete(path, true); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>Checks a download as it's read, so it never has to be kept whole.</summary>
    private sealed class Hashed(Stream from, long expected, Action<double> progress, CancellationToken stop) : Stream
    {
        private readonly IncrementalHash hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        private long read;
        private int told;

        public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));

        public override int Read(Span<byte> buffer)
        {
            // A connection that hangs would otherwise wait for good.
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(stop);
            limit.CancelAfter(stall);
            byte[] rented = ArrayPool<byte>.Shared.Rent(buffer.Length);
            try
            {
                int count = from.ReadAsync(rented.AsMemory(0, buffer.Length), limit.Token).AsTask().GetAwaiter().GetResult();
                rented.AsSpan(0, count).CopyTo(buffer);
                hash.AppendData(rented, 0, count);
                read += count;
                if (read > expected) throw new InvalidDataException();
                if ((int)(read * 100 / expected) is var percent && percent != told) progress((told = percent) / 100.0);
                return count;
            }
            finally { ArrayPool<byte>.Shared.Return(rented); }
        }

        /// <summary>Reads what's left and answers with the hash of it all.</summary>
        public string Finish()
        {
            var rest = new byte[64 * 1024];
            while (Read(rest.AsSpan()) > 0) { }
            return Convert.ToHexStringLower(hash.GetHashAndReset());
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) hash.Dispose();
            base.Dispose(disposing);
        }

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => read; set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    // Listening

    /// <summary>Starts to listen with the chosen model. It loads on the listener's own thread, once for everyone.</summary>
    public SpeechListener Listen(Relay.Core.Audio.IAudioCapture audio, Func<DateTimeOffset> now, string? deviceId, int channel)
    {
        var (model, language) = (Chosen, Language);
        unload.Stop();
        lock (gate) users++;
        var listener = new SpeechListener(audio, now, deviceId, channel, () => Load(model), language);
        listener.Finished.ContinueWith(_ => Dispatcher.UIThread.Post(() =>
        {
            lock (gate) users--;
            // It takes seconds to load, so it stays a while in case listening goes on.
            unload.Stop();
            unload.Start();
        }), TaskScheduler.Default);
        return listener;
    }

    private ISpeechRecognizer Load(SpeechModel model)
    {
        lock (gate)
        {
            if (loaded is { } ready && ready.Model == model) return ready.Recognizer;
            // Only a change of model gets here with one loaded, after everyone let go of it.
            loaded?.Recognizer.Dispose();
            loaded = null;
            var recognizer = open(model, Folder(model));
            loaded = (model, recognizer);
            return recognizer;
        }
    }

    /// <summary>Nobody has it, so its memory can go.</summary>
    private void Unload()
    {
        unload.Stop();
        lock (gate)
        {
            if (users > 0) return;
            loaded?.Recognizer.Dispose();
            loaded = null;
        }
    }

    /// <summary>Whether the last listeners have let go, which a change of model waits for.</summary>
    public bool IsIdle { get { lock (gate) return users == 0; } }
}

/// <summary>sherpa-onnx, on this computer's processor.</summary>
internal sealed partial class SherpaRecognizer : ISpeechRecognizer
{
    private const int Rate = 16000;
    private readonly OnlineRecognizer recognizer;
    private readonly bool isPlain;

    public SherpaRecognizer(SpeechModel model, string folder)
    {
        isPlain = model.IsPlain;
        string File(int index) => Path.Combine(folder, SpeechModel.Files[index]);
        var config = new OnlineRecognizerConfig();
        (config.FeatConfig.SampleRate, config.FeatConfig.FeatureDim) = (Rate, 80);
        (config.ModelConfig.Transducer.Encoder, config.ModelConfig.Transducer.Decoder, config.ModelConfig.Transducer.Joiner, config.ModelConfig.Tokens) = (File(0), File(1), File(2), File(3));
        (config.ModelConfig.Provider, config.ModelConfig.NumThreads, config.DecodingMethod) = ("cpu", Math.Clamp(Environment.ProcessorCount / 2, 1, 4), "greedy_search");
        // A pause ends a line. The last rule only keeps someone who never pauses from going on forever.
        (config.EnableEndpoint, config.Rule1MinTrailingSilence, config.Rule2MinTrailingSilence, config.Rule3MinUtteranceLength) = (1, 2.4f, 0.8f, 300);
        // The library ends the whole program when a file is missing.
        if (SpeechModel.Files.Any(f => !System.IO.File.Exists(Path.Combine(folder, f)))) throw new SpeechException("The speech model is missing. Download it again in Settings › Audio Inputs.");
        try { recognizer = new(config); }
        catch (Exception e) when (e is DllNotFoundException or BadImageFormatException or EntryPointNotFoundException) { throw new SpeechException("Speech recognition doesn't run on this computer."); }
    }

    public ISpeechStream Open(string? language) => new Listening(this, language);
    public void Dispose() => recognizer.Dispose();

    [GeneratedRegex(@"\bi\b")]
    private static partial Regex Myself();

    /// <summary>A model that hears many languages leaves a gap where it named one.</summary>
    [GeneratedRegex(@"\s{2,}")]
    private static partial Regex Spaces();

    private sealed class Listening : ISpeechStream
    {
        private readonly SherpaRecognizer owner;
        private readonly OnlineStream stream;

        public Listening(SherpaRecognizer owner, string? language)
        {
            (this.owner, stream) = (owner, owner.recognizer.CreateStream());
            if (language is not null) stream.SetOption("language", language);
        }

        public (string Text, bool Paused) Hear(float[] samples, int rate)
        {
            stream.AcceptWaveform(rate, samples);
            // One at a time: it already uses several cores.
            lock (owner) while (owner.recognizer.IsReady(stream)) owner.recognizer.Decode(stream);
            string text = Spaces().Replace(owner.recognizer.GetResult(stream).Text, " ").Trim();
            bool paused = owner.recognizer.IsEndpoint(stream);
            if (paused) owner.recognizer.Reset(stream);
            if (owner.isPlain && text.Length > 0) text = char.ToUpperInvariant(text[0]) + Myself().Replace(text[1..], "I");
            return (text, paused);
        }

        public void Dispose() => stream.Dispose();
    }
}
