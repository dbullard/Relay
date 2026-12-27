using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Speech;

namespace Relay.Desktop;

public enum TranscriptionState { Off, NoModel, Loading, Listening, Failed }

/// <summary>One Live Transcription tile: what it has heard, and how it's doing.</summary>
public sealed class Transcription
{
    public Transcript Transcript { get; } = new();
    public TranscriptionState State { get; internal set; }
    public string? Problem { get; internal set; }
    public double Level { get; internal set; }
    internal string Applied { get; set; } = "";
}

/// <summary>
/// The open dashboard's Live Transcription tiles. They listen whichever tab is in view, in Live Mode and, when
/// they're set to, outside it. Everything here is on the UI thread.
/// </summary>
public sealed class Transcripts
{
    private readonly ModuleContext context;
    private readonly Dictionary<string, Transcription> tiles = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<(string Module, string Source), Running> running = [];
    private SpeechModel? model;
    private bool hasModules;

    private sealed record Running(SpeechListener Listener, string? DeviceId, int Channel, string? Language)
    {
        public bool IsStopped { get; set; }
    }

    public Transcripts(ModuleContext context)
    {
        this.context = context;
        context.Tick += Match;
    }

    /// <summary>A line was heard, in full or so far, by the module with this id.</summary>
    public event Action<string, TranscriptLine>? Heard;

    public Transcription this[string moduleId] => tiles.TryGetValue(moduleId, out var tile) ? tile : tiles[moduleId] = new();

    /// <summary>Starts and stops listening to match the dashboard. Ten times a second, so it's quick when there's nothing to do.</summary>
    public void Match()
    {
        var speech = context.Gear.Speech;
        var modules = context.File() is { } file ? TranscriptionSettings.Modules(file).ToList() : [];
        if (modules.Count == 0 && !hasModules) return;
        hasModules = modules.Count > 0;
        var inputs = context.Gear.Connections.TranscriptionInputs;
        bool ready = speech.IsReady;
        if (model != speech.Chosen || !ready)
        {
            foreach (var key in running.Keys.ToList()) Stop(key);
            // The old model is let go of first, so the two never share the memory.
            if (!speech.IsIdle) ready = false;
            else model = speech.Chosen;
        }

        var wanted = new HashSet<(string, string)>();
        int on = 0;
        foreach (var module in modules)
        {
            var settings = TranscriptionSettings.From(module);
            var tile = this[module.Id];
            Apply(tile, module, settings, inputs);
            tile.Transcript.Trim(settings.Limits, context.Gear.Network.Now());
            var sources = settings.Sources.Where(s => s.IsEnabled && ++on <= TranscriptionSettings.MostSources).Intersect(settings.Wanted(context.IsLive)).ToList();
            foreach (var source in sources)
            {
                var key = (module.Id.ToUpperInvariant(), source.Id.ToUpperInvariant());
                if (!ready || !wanted.Add(key)) continue;
                var input = source.Effective(inputs);
                var (device, channel) = source.Linked(inputs) is { } linked ? (linked.DeviceId, linked.Channel) : (source.DeviceId, source.Channel);
                if (running.TryGetValue(key, out var now) && (now.DeviceId != device || now.Channel != channel || now.Language != speech.Language)) Stop(key);
                if (!running.TryGetValue(key, out now)) running[key] = now = Start(module.Id, source.Id, device, channel);
                now.Listener.Sensitivity = input is { AutoGain: false } ? null : input?.Sensitivity ?? 0.4;
            }
            Report(tile, module.Id, sources, inputs, speech.IsReady);
        }
        foreach (var key in running.Keys.Where(k => !wanted.Contains(k)).ToList()) Stop(key);
        foreach (string id in tiles.Keys.Where(id => modules.All(m => !Json.SameId(m.Id, id))).ToList()) tiles.Remove(id);
    }

    /// <summary>Changed names, filters and limits reach the lines already there.</summary>
    private static void Apply(Transcription tile, ModuleModel module, TranscriptionSettings settings, IReadOnlyList<TranscriptionInput> inputs)
    {
        string applied = string.Join('\n', settings.Sources.Select(s => $"{s.Id}|{s.Name(inputs)}|{(s.Effective(inputs) is { } i ? i.Json["profanitySettings"]?.ToJsonString() + i.Json["wordFilters"]?.ToJsonString() : settings.Profanity.ToString())}"));
        if (applied != tile.Applied)
        {
            tile.Applied = applied;
            if (tile.Transcript.Lines.Count > 0)
                tile.Transcript.Rewrite(id => (settings.Sources.FirstOrDefault(s => Json.SameId(s.Id, id)) is var source && source is null ? null : source.Name(inputs), settings.Filter(source, inputs)));
        }
    }

    private void Report(Transcription tile, string moduleId, IReadOnlyList<TranscriptionSource> sources, IReadOnlyList<TranscriptionInput> inputs, bool installed)
    {
        var listening = sources.Select(s => (Source: s, On: running.GetValueOrDefault((moduleId.ToUpperInvariant(), s.Id.ToUpperInvariant())))).Where(s => s.On is not null).ToList();
        string Named(TranscriptionSource source, string problem) => sources.Count > 1 ? $"{source.Name(inputs)}: {problem}" : problem;
        var failed = listening.Where(l => l.On!.Listener.Failure is not null).ToList();
        tile.Problem = failed.Count > 0 ? string.Join('\n', failed.Select(l => Named(l.Source, l.On!.Listener.Failure!)))
            : listening.Any(l => l.On!.Listener.IsBehind) ? "This PC can't keep up, so some words are skipped. Turn off an input" + (context.Gear.Speech.Chosen.HearsMany ? "." : ", or choose the Small model in Settings › Audio Inputs.") : null;
        tile.Level = listening.Select(l => l.On!.Listener.Level).DefaultIfEmpty(0).Max();
        tile.State = sources.Count == 0 ? TranscriptionState.Off : !installed ? TranscriptionState.NoModel : listening.Count == 0 || listening.All(l => !l.On!.Listener.IsReady && l.On.Listener.Failure is null) ? TranscriptionState.Loading
            : failed.Count == listening.Count ? TranscriptionState.Failed : TranscriptionState.Listening;
    }

    private Running Start(string moduleId, string sourceId, string? device, int channel)
    {
        var listener = context.Gear.Speech.Listen(context.Gear.Audio, () => context.Gear.Network.Now(), device, channel);
        var on = new Running(listener, device, channel, context.Gear.Speech.Language);
        listener.Heard += (text, isFinal) => Dispatcher.UIThread.Post(() => { if (!on.IsStopped) Take(moduleId, sourceId, text, isFinal); });
        return on;
    }

    private void Take(string moduleId, string sourceId, string text, bool isFinal)
    {
        if (context.File() is not { } file || TranscriptionSettings.Modules(file).FirstOrDefault(m => Json.SameId(m.Id, moduleId)) is not { } module) return;
        var settings = TranscriptionSettings.From(module);
        var inputs = context.Gear.Connections.TranscriptionInputs;
        if (settings.Sources.FirstOrDefault(s => Json.SameId(s.Id, sourceId)) is not { } source) return;
        var line = this[moduleId].Transcript.Hear(source.Id, source.Name(inputs), text, isFinal, settings.Filter(source, inputs), context.Gear.Network.Now(), settings.Limits);
        if (line is not null) Heard?.Invoke(moduleId, line);
    }

    private void Stop((string Module, string Source) key)
    {
        if (!running.Remove(key, out var on)) return;
        on.IsStopped = true;
        on.Listener.Dispose();
        if (tiles.TryGetValue(key.Module, out var tile))
            foreach (string source in tile.Transcript.Lines.Where(l => !l.IsFinal && Json.SameId(l.SourceId, key.Source)).Select(l => l.SourceId).Distinct().ToList()) tile.Transcript.End(source);
    }

    /// <summary>Clears the transcripts on a tab. False when it has none.</summary>
    public bool Clear(TabModel? tab)
    {
        var modules = tab?.Tiles.SelectMany(t => t.Modules).Where(m => m.Type == "liveTranscription").ToList() ?? [];
        foreach (var module in modules) this[module.Id].Transcript.Clear();
        return modules.Count > 0;
    }

    /// <summary>For when the dashboard closes.</summary>
    public void Clear()
    {
        foreach (var key in running.Keys.ToList()) Stop(key);
        tiles.Clear();
    }
}
