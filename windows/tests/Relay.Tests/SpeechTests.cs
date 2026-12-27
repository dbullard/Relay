using System.Collections.Concurrent;
using System.Formats.Tar;
using System.Security.Cryptography;
using System.Text.Json.Nodes;
using Avalonia.Headless.XUnit;
using ICSharpCode.SharpZipLib.BZip2;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;
using Relay.Core.Speech;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

/// <summary>Hears whatever a test says it does.</summary>
public sealed class FakeSpeech : ISpeechRecognizer
{
    public ConcurrentBag<Listening> Streams { get; } = [];
    public int Loaded, Unloaded;

    public sealed class Listening(FakeSpeech owner, string? language) : ISpeechStream
    {
        public string? Language => language;
        private string last = "";
        public ConcurrentQueue<(string Text, bool Paused)> Next { get; } = [];
        public ConcurrentQueue<float> Peaks { get; } = [];
        public bool IsOpen { get; private set; } = true;

        public (string Text, bool Paused) Hear(float[] samples, int rate)
        {
            Peaks.Enqueue(samples.Max(Math.Abs));
            if (!Next.TryDequeue(out var said)) return (last, false);
            last = said.Paused ? "" : said.Text;
            return said;
        }

        public void Dispose()
        {
            IsOpen = false;
            _ = owner;
        }
    }

    public ISpeechStream Open(string? language)
    {
        var stream = new Listening(this, language);
        Streams.Add(stream);
        return stream;
    }

    public void Dispose() => Unloaded++;

    /// <summary>A model small enough to make here.</summary>
    public static readonly byte[] Archive = Pack();

    public static IReadOnlyList<SpeechModel> Models { get; } =
    [
        new("good", "Best", "English.", new("https://models.test/good.tar.bz2"), Convert.ToHexStringLower(SHA256.HashData(Archive)), Archive.Length, "Test License", "https://models.test/good", false),
        new("other", "Small", "English, without punctuation.", new("https://models.test/other.tar.bz2"), new string('0', 64), Archive.Length, "Test License", "https://models.test/other", true),
        new("many", "Other languages", "Many languages.", new("https://models.test/many.tar.bz2"), Convert.ToHexStringLower(SHA256.HashData(Archive)), Archive.Length, "Test License", "https://models.test/many", false, true),
    ];

    private static byte[] Pack()
    {
        var packed = new MemoryStream();
        using (var zip = new BZip2OutputStream(packed) { IsStreamOwner = false })
        using (var tar = new TarWriter(zip))
            foreach (string name in (string[])["model/README.md", .. SpeechModel.Files.Select(f => "model/" + f), "../escape.txt"])
                tar.WriteEntry(new PaxTarEntry(TarEntryType.RegularFile, name) { DataStream = new MemoryStream(new byte[2000]) });
        return packed.ToArray();
    }

    public static void Install(string folder, string model = "good")
    {
        Directory.CreateDirectory(Path.Combine(folder, model));
        foreach (string file in SpeechModel.Files) File.WriteAllText(Path.Combine(folder, model, file), "");
    }
}

public sealed class SpeechTests : IDisposable
{
    private static readonly TranscriptLimits none = new(false, 0, 0, 0);
    private static readonly DateTimeOffset start = new(2026, 12, 25, 9, 0, 0, TimeSpan.Zero);
    private readonly string folder = Directory.CreateTempSubdirectory("relay-speech").FullName;

    public void Dispose() => Directory.Delete(folder, true);

    [Fact]
    public void Filters_words()
    {
        var mask = new ProfanitySettings("mask", false, "heck, dang it");
        Assert.Equal("Oh ••••, checked the hecks", new TranscriptFilter([], mask).Apply("Oh Heck, checked the hecks"));
        Assert.Equal("Welcome to Relay", new TranscriptFilter([("really", "Relay"), ("", "nothing")], mask).Apply("Welcome to really"));
        // A swap comes first, so a blocked word can be shown as a clean one.
        Assert.Equal("Oh my", new TranscriptFilter([("heck", "my")], mask).Apply("Oh heck"));
        Assert.DoesNotContain("dang", new TranscriptFilter([], mask with { Mode = "remove" }).Apply("Well dang it all"));
        Assert.Equal("Oh heck", new TranscriptFilter([], mask with { Mode = "off" }).Apply("Oh heck"));
        Assert.Equal(2, TranscriptPhrase.Find("Amen, and amen", "AMEN", true).Count);
        Assert.Empty(TranscriptPhrase.Find("Amendment", "amen", true));
        Assert.Single(TranscriptPhrase.Find("Amendment", "amen", false));
    }

    [Fact]
    public void Cuts_what_it_hears_into_lines()
    {
        var cutter = new LineCutter();
        Assert.Equal([("Good morning", false)], cutter.Take("Good morning", false));
        // Too short to be a line of its own.
        Assert.Equal([("Good morning. Welcome", false)], cutter.Take("Good morning. Welcome", false));
        Assert.Equal([("Good morning. Welcome to church.", true), ("Please", false)], cutter.Take("Good morning. Welcome to church. Please", false));
        Assert.Equal([("Please stand", true)], cutter.Take("Good morning. Welcome to church. Please stand", true));
        Assert.Equal([("And", false)], cutter.Take("And", false));

        string endless = string.Join(' ', Enumerable.Repeat("word", 60));
        var lines = new LineCutter().Take(endless, true);
        Assert.Equal(endless, string.Join(' ', lines.Select(l => l.Text)));
        Assert.All(lines, l => Assert.True(l.Text.Length <= 140 && l.IsFinal));

        // Chinese and Japanese have no spaces, and Arabic and Hindi end sentences with marks of their own.
        string sentence = new string('国', 30) + "。";
        Assert.Equal([(sentence, true), ("国", false)], new LineCutter().Take(sentence + "国", false));
        Assert.Equal([140, 140, 20], new LineCutter().Take(new string('国', 300), true).Select(l => l.Text.Length));
        foreach (char mark in "؟।") Assert.Equal(2, new LineCutter().Take(new string('a', 30) + mark + " b", false).Count);
    }

    [Fact]
    public void Keeps_a_transcript()
    {
        var transcript = new Transcript();
        var plain = new TranscriptFilter([], new ProfanitySettings("off", false, ""));
        void Hear(string text, bool isFinal, int minute, string source = "a", TranscriptLimits? limits = null) => transcript.Hear(source, source == "a" ? "Pastor" : "Band", text, isFinal, plain, start.AddMinutes(minute), limits ?? none);
        Hear("Good", false, 0);
        Hear("Hey", false, 0, "b");
        Hear("Good morning", true, 1);
        Assert.Equal(["Good morning", "Hey"], transcript.Lines.Select(l => l.Text));
        Assert.Equal(start, transcript.Lines[0].At);
        Assert.Equal((true, false), (transcript.Lines[0].IsFinal, transcript.Lines[1].IsFinal));
        Assert.Equal("Pastor: Good morning\nBand: Hey", transcript.Export(false, true));

        transcript.Rewrite(id => (id == "a" ? "Speaker" : null, new([("morning", "evening")], new ProfanitySettings("off", false, ""))));
        Assert.Equal(("Speaker", "Good evening", "Good morning"), (transcript.Lines[0].Source, transcript.Lines[0].Text, transcript.Lines[0].Raw));

        transcript.Clear();
        Hear("New", true, 2);
        Assert.True(transcript.CanUndoClear);
        transcript.UndoClear();
        Assert.Equal(["Good evening", "Hey", "New"], transcript.Lines.Select(l => l.Text));
        Assert.False(transcript.CanUndoClear);

        transcript.Trim(new(true, 0, 2, 0), start);
        Assert.Equal(2, transcript.Lines.Count);
        transcript.Trim(new(true, 0, 0, 4), start);
        Assert.Equal("New", Assert.Single(transcript.Lines).Text);
        transcript.Trim(new(true, 5, 0, 0), start.AddMinutes(8));
        Assert.Empty(transcript.Lines);
    }

    [Fact]
    public async Task Listens_on_its_own_thread_and_lets_go()
    {
        var stop = TestContext.Current.CancellationToken;
        var gear = new FakeGear();
        var audio = new FakeAudio(gear);
        var engine = new FakeSpeech();
        var heard = new ConcurrentQueue<(string, bool)>();
        var listener = new SpeechListener(audio, () => gear.Now, "usb", 2, () => engine) { Sensitivity = 0.4 };
        listener.Heard += (text, isFinal) => heard.Enqueue((text, isFinal));
        async Task Until(Func<bool> done)
        {
            for (int i = 0; i < 400 && !done(); i++) await Task.Delay(10, stop);
            Assert.True(done());
        }
        await Until(() => listener.IsReady && audio.Open.Count == 1);
        Assert.Equal(("usb", 2), audio.Open.First());
        var stream = Assert.Single(engine.Streams);
        foreach (var said in ((string, bool)[])[("Hello", false), ("Hello there", false), ("Hello there", true)]) stream.Next.Enqueue(said);
        audio.Tone(300, 0.02, 2);
        await Until(() => heard.Count == 3 && stream.Peaks.Count == 20);
        Assert.Equal([("Hello", false), ("Hello there", false), ("Hello there", true)], heard);
        // Quiet speech was brought up.
        Assert.True(stream.Peaks.Last() > 0.08, $"{stream.Peaks.Last()}");
        Assert.Equal(0.02, listener.Level, 0.005);

        listener.Dispose();
        await listener.Finished.WaitAsync(TimeSpan.FromSeconds(5), stop);
        Assert.False(stream.IsOpen);
        // The device closes on a thread of its own.
        await Until(() => audio.Open.Count == 0);

        using var broken = new SpeechListener(audio, () => gear.Now, null, 0, () => throw new SpeechException("No model."));
        await Until(() => broken.Failure == "No model.");
    }

    [AvaloniaFact]
    public async Task Downloads_a_model_and_checks_it()
    {
        var web = new FakeWeb();
        var speech = new Speech(new Connections(box: new PlainBox()), folder, web, (_, _) => new FakeSpeech(), FakeSpeech.Models);
        var (good, other) = (speech.Models[0], speech.Models[1]);
        Assert.False(speech.IsReady);
        await speech.Download(good);
        Assert.Equal("The speech model couldn't be downloaded. Check the internet connection and try again.", speech.Problem);

        web.Answers["GET models.test/"] = FakeSpeech.Archive;
        await speech.Download(good);
        Assert.Null(speech.Problem);
        Assert.True(speech.IsReady);
        Assert.Equal(SpeechModel.Files.Order(), Directory.GetFiles(Path.Combine(folder, "good")).Select(Path.GetFileName).Order());

        // Not what was asked for, cut short, or not an archive at all.
        await speech.Download(other);
        Assert.Equal("The download was damaged, so it wasn't kept. Try again.", speech.Problem);
        foreach (byte[] bad in (byte[][])[FakeSpeech.Archive[..^40], new byte[500], []])
        {
            web.Answers["GET models.test/"] = bad;
            await speech.Download(other);
            Assert.Equal("The download was damaged, so it wasn't kept. Try again.", speech.Problem);
        }
        Assert.Equal("good", Path.GetFileName(Assert.Single(Directory.GetDirectories(folder))));

        speech.Chosen = other;
        Assert.False(speech.IsReady);
        speech.Chosen = good;
        speech.Remove(good);
        Assert.False(speech.IsReady);
    }

    [Fact]
    public void Words_set_off_automations()
    {
        var bench = new AutomationBench();
        var module = ModuleModel.CreateTranscription();
        bench.Session.AddTile(module: module);
        string id = bench.Session.SelectedTile!.Modules[^1].Id, tab = bench.Session.Tab!.Id;
        string node = AutomationGraph.TileNodeId(tab, NodeCatalog.Transcription);
        Assert.Contains(node, bench.Session.Board!.Nodes.Keys);
        string pray = Json.NewId(), rely = Json.NewId();
        bench.Session.EditBoard("x", g => g.SettingsToEdit(g.Nodes[node])["rules"] = new JsonArray(
            new JsonObject { ["id"] = pray, ["phrase"] = "let us pray", ["matchMode"] = "contains", ["sourceIds"] = new JsonArray(), ["finalOnly"] = false, ["cooldownSeconds"] = 2.0, ["debounceSeconds"] = 0.0 },
            new JsonObject { ["id"] = rely, ["phrase"] = "relay", ["matchMode"] = "wholeWord", ["sourceIds"] = new JsonArray("mic"), ["finalOnly"] = true, ["cooldownSeconds"] = 0.0, ["debounceSeconds"] = 0.0 }));
        Assert.Equal(["let us pray", "relay"], bench.Session.Board!.Outputs(bench.Session.Board.Nodes[node]).Select(o => o.Label));
        bench.Link(node, bench.Osc("/lights"), Ports.Rule(node, pray));
        bench.Link(node, bench.Osc("/relay"), Ports.Rule(node, rely));
        Assert.Equal([("let us pray", false), ("relay", true)], bench.Runtime.WordsHeard(id));

        void Say(string line, string raw, bool isFinal = false, string source = "mic", string? shown = null, double after = 100)
        {
            bench.Advance(after);
            _ = bench.Runtime.Said(id, new(line, start, source, "Pastor", raw, shown ?? raw, isFinal));
        }
        Say("1", "Now let us");
        Assert.Empty(bench.Gear.Sent);
        Say("1", "Now let us pray");
        Assert.Single(bench.Gear.Sent);
        // The same words again as the line grows, even after the cooldown.
        Say("1", "Now let us pray together", after: 3000);
        Say("1", "Now let us pray together", true);
        Assert.Single(bench.Gear.Sent);
        Say("1", "Now let us pray together. Let us pray", true);
        Assert.Equal(2, bench.Gear.Sent.Count);
        Say("2", "Let us pray");
        Assert.Equal(2, bench.Gear.Sent.Count);
        Say("3", "Let us pray", after: 3000);
        Assert.Equal(3, bench.Gear.Sent.Count);

        // A corrected word counts. Another source, part of a word or an unfinished line doesn't.
        Say("4", "we rely on it", true, shown: "we Relay on it", source: "band");
        Say("4", "relays", true);
        Say("5", "relay", false);
        Assert.Equal(3, bench.Gear.Sent.Count);
        Say("5", "we rely on it", true, shown: "we Relay on it");
        Assert.Equal(4, bench.Gear.Sent.Count);

        // Another tab's rules are for that tab's tile.
        bench.Session.AddTab();
        bench.Session.AddTile(module: ModuleModel.CreateTranscription());
        Assert.Empty(bench.Runtime.WordsHeard(bench.Session.SelectedTile!.Modules[^1].Id));
    }

    [Fact]
    public void A_word_heard_on_one_computer_is_sent_once_by_the_one_that_runs_automations()
    {
        var runner = new AutomationBench();
        runner.Session.AddTile(module: ModuleModel.CreateTranscription());
        string id = runner.Session.SelectedTile!.Modules[^1].Id, node = AutomationGraph.TileNodeId(runner.Session.Tab!.Id, NodeCatalog.Transcription), rule = Json.NewId();
        runner.Session.EditBoard("x", g => g.SettingsToEdit(g.Nodes[node])["rules"] = new JsonArray(
            new JsonObject { ["id"] = rule, ["phrase"] = "amen", ["matchMode"] = "wholeWord", ["sourceIds"] = new JsonArray(), ["finalOnly"] = true, ["cooldownSeconds"] = 0.0, ["debounceSeconds"] = 0.0 }));
        runner.Link(node, runner.Osc("/amen"), Ports.Rule(node, rule));
        var holder = new AutomationBench(DashboardFile.Parse(runner.Session.File!.ToBytes()));
        var passed = new List<HeardTrigger>();
        holder.Runtime.RunnerHold = () => "Booth PC sends instead";
        holder.Runtime.HeardForAnother += passed.Add;

        void Say(AutomationBench on, string line) => _ = on.Runtime.Said(id, new(line, start, "MIC", "Pastor", "Amen.", "Amen.", true));
        Say(holder, "1");
        Assert.Empty(holder.Gear.Sent);
        var word = Assert.Single(passed);
        Assert.Equal((node, "word", "Amen.", rule, "amen", "MIC", "Pastor"), (word.NodeId, word.Kind, word.Text, word.RuleId, word.Phrase, word.SourceId, word.Source));
        var arrived = HeardTrigger.FromWord(word.ToJson("D"))!;
        Assert.True(runner.Runtime.TakeTrigger(arrived));
        Assert.Single(runner.Gear.Sent);

        // The runner's own microphone hears the same word a moment later, and the next time it hears it first.
        runner.Advance(2000);
        Say(runner, "a");
        Assert.Single(runner.Gear.Sent);
        runner.Advance(4000);
        Say(runner, "b");
        Assert.Equal(2, runner.Gear.Sent.Count);
        runner.Advance(2000);
        Assert.True(runner.Runtime.TakeTrigger(arrived));
        Assert.Equal(2, runner.Gear.Sent.Count);

        Assert.False(runner.Runtime.TakeTrigger(arrived with { RuleId = Json.NewId() }));
        holder.Sandbox.SetOn(true);
        holder.Advance(4000);
        Say(holder, "2");
        Assert.Single(passed);
    }
}
