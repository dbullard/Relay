using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Speech;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

/// <summary>The Live Transcription tile, its settings and its inputs, with a recognizer that hears what it's told to.</summary>
public sealed partial class WindowTests
{
    private string SpeechFolder => Path.Combine(folder, "Speech");

    private TranscriptionInput AddTranscriptionInput(string name, string? device = null, int channel = 0)
    {
        var input = TranscriptionInput.Create(name);
        (input.DeviceId, input.Channel) = (device, channel);
        Saved.Put(TranscriptionInput.Kind, input);
        return input;
    }

    /// <summary>Hears words on the only open input.</summary>
    private async Task Say(string text, bool paused = false)
    {
        speech.Streams.Single(s => s.IsOpen).Next.Enqueue((text, paused));
        audio.Tone(300, 0.1, 0.1);
        await Until(() => speech.Streams.Single(s => s.IsOpen).Next.IsEmpty);
        await Task.Delay(120);
        Settle();
    }

    [AvaloniaFact]
    public async Task Transcription_shows_what_is_said()
    {
        FakeSpeech.Install(SpeechFolder);
        window.New(1920, 1080);
        var pulpit = AddTranscriptionInput("Pulpit", "usb", 4);
        pulpit.Swaps = [("1", "rely", "Relay")];
        Saved.Put(TranscriptionInput.Kind, pulpit);
        AddTile("Captions", 40, 40, 900, 700, Kind(ModuleModel.CreateTranscription(), ("sources", new JsonArray(TranscriptionSource.Create(pulpit))), ("label", "Captions")));
        DrawTiles();
        string id = Session.Tab!.Tiles.Single().Modules[0].Id;
        await Until(() => audio.Open.Count == 1 && Shows("Listening"));
        Assert.Equal(("usb", 4), audio.Open.First());
        await Say("Good morning");
        Assert.True(Shows("In progress") && Shows("Good morning") && Shows("Pulpit"));
        await Say("Good morning everyone, and welcome. We rely", false);
        await Say("Good morning everyone, and welcome. We rely on it.", true);
        Assert.True(Shows("Good morning everyone, and welcome.") && Shows("We Relay on it."));
        Assert.False(Shows("In progress"));

        // A word an automation listens for is underlined, and sets it off.
        string node = AutomationGraph.TileNodeId(Session.Tab.Id, NodeCatalog.Transcription);
        string send = AddNode("action.oscSend", 700, 200, ("address", "/cue"));
        Session.EditBoard("x", g => g.SettingsToEdit(g.Nodes[node])["rules"] = new JsonArray(new JsonObject { ["id"] = "r", ["phrase"] = "welcome", ["finalOnly"] = false }));
        Link(node, send);
        window.Modules.Automations.Runtime.HoldsWhenNotLive = false;
        await Say("You are welcome here", true);
        await Until(() => output.Sent.Count == 1);
        Snapshot("transcription");

        // Changed words reach the lines already there.
        pulpit.Swaps = [("1", "rely", "RELAY")];
        Saved.Put(TranscriptionInput.Kind, pulpit);
        await Until(() => Shows("We RELAY on it."));

        Assert.Null(((IAutomationHost)window).Run("clearLiveTranscript"));
        await Until(() => window.Modules.Transcripts[id].Transcript.Lines.Count == 0 && !Shows("We RELAY on it."));

        // Its input goes away, and comes back.
        Session.SelectTile(Session.Tab.Tiles.Single().Id);
        Session.EditTile("x", t => t.Modules[0].Settings["listensOutsideLiveMode"] = false);
        await Until(() => audio.Open.Count == 0 && Shows("Live Mode Off"));
        Session.SetLive(true);
        await Until(() => audio.Open.Count == 1 && Shows("Listening"));
        Session.SetLive(false);
        Session.SelectTile(Session.Tab.Tiles.Single().Id);
        Session.EditTile("x", t => t.Modules[0].Settings["isEnabled"] = false);
        await Until(() => audio.Open.Count == 0 && Shows("Disabled"));
        Assert.Equal(1, speechLoads);
    }

    [AvaloniaFact]
    public async Task Transcription_asks_for_a_speech_model()
    {
        window.New(1920, 1080);
        Session.AddTile(module: ModuleModel.CreateTranscription());
        DrawTiles();
        await Until(() => Shows("Needs a speech model"));
        Assert.Empty(audio.Open);
        // All of the button fits in a new tile.
        var get = WithText("Get Speech Model…");
        var tile = window.GetVisualDescendants().OfType<TileView>().Single();
        Snapshot("transcription-new-tile");
        Assert.InRange(get.TranslatePoint(new(0, get.Bounds.Height), tile)!.Value.Y, 0, tile.Bounds.Height - 4);
        Click(WithText("Get Speech Model…"));
        Assert.True(Shows("Speech Model"));
        Snapshot("transcription-model");
        internet.Answers["GET models.test/"] = FakeSpeech.Archive;
        Click(WithText($"Download ({FakeSpeech.Models[0].Size})"));
        await Until(() => Shows("Downloaded"));
        await Until(() => audio.Open.Count == 1);
    }

    [AvaloniaFact]
    public async Task Transcription_hears_other_languages()
    {
        FakeSpeech.Install(SpeechFolder);
        FakeSpeech.Install(SpeechFolder, "many");
        window.New(1920, 1080);
        AddTranscriptionInput("Pulpit", "usb", 4);
        Session.AddTile(module: ModuleModel.CreateTranscription());
        DrawTiles();
        // While one hands over to the next, both can be open for a moment.
        FakeSpeech.Listening? Now() => speech.Streams.Where(s => s.IsOpen).ToList() is [var only] ? only : null;
        await Until(() => Now() is { Language: null });
        window.OpenSettings("Audio Inputs");
        Click(WithText("Transcription"));
        // The English models have nothing to choose.
        Assert.False(Shows("Language"));
        Click(Find<RadioButton>("Use the Other languages speech model"));
        await Until(() => Now() is { Language: "auto" });
        Choose("Transcription language", "Spanish (US)");
        await Until(() => Now() is { Language: "es-US" });
        Snapshot("transcription-languages");
        Click(Find<RadioButton>("Use the Best speech model"));
        await Until(() => Now() is { Language: null });
        Assert.Equal("es-US", Saved.Value("speechLanguage"));
    }

    [AvaloniaFact]
    public async Task Transcription_has_its_settings()
    {
        FakeSpeech.Install(SpeechFolder);
        window.New(1920, 1080);
        AddTranscriptionInput("Pulpit", "usb", 4);
        Session.AddTile(module: ModuleModel.CreateTranscription());
        JsonObject Now() => Session.SelectedTile!.Modules[^1].Settings;
        TranscriptionSettings Read() => TranscriptionSettings.From(Session.SelectedTile!.Modules[^1]);
        OpenSidebar();
        Assert.True(ShowsPart("Not linked to a transcription input"));
        Click(ScrolledTo(WithText("Create input from this source")));
        Assert.Equal(2, Saved.TranscriptionInputs.Count);
        Assert.NotNull(Read().Sources.Single().Linked(Saved.TranscriptionInputs));
        Click(ScrolledTo(WithText("Add input")));
        var menu = (MenuFlyout)WithText("Add input").Flyout!;
        menu.Items.OfType<MenuItem>().First(i => i.Header as string == "Pulpit").RaiseEvent(new(MenuItem.ClickEvent));
        menu.Hide();
        Assert.Equal(["Microphone", "Pulpit"], Read().Sources.Select(s => s.Name(Saved.TranscriptionInputs)));
        await Until(() => Shows("USB Interface · ch 5 · Auto-gain"));
        Assert.True(ShowsPart("Inputs on across this dashboard: 2 of 4."));
        Click(ScrolledTo(Find<ToggleButton>("Transcribe Microphone")));
        ScrolledTo(Find<TextBox>("Name in transcript for Pulpit"));
        Fill("Name in transcript for Pulpit", "Pastor");
        Assert.Equal("Pastor", Read().Sources[1].Name(Saved.TranscriptionInputs));
        Snapshot("transcription-settings");
        Click(ScrolledTo(Find<Button>("Remove Microphone from this tile")));
        Assert.Single(Read().Sources);
        Click(ScrolledTo(Find<ToggleButton>("Limit transcript history")));
        ScrolledTo(Find<TextBox>("Most lines"));
        Fill("Most lines", "50");
        Press(Key.Enter);
        Assert.Equal((true, 50), (Read().Limits.IsOn, Read().Limits.Lines));
        Click(ScrolledTo(Find<ToggleButton>("Listen outside Live mode")));
        Assert.True(Shows("Transcribes only in Live mode."));
        Assert.False(Now().Bool("listensOutsideLiveMode"));
    }

    [AvaloniaFact]
    public async Task Transcription_inputs_are_set_up_in_Settings()
    {
        FakeSpeech.Install(SpeechFolder);
        window.New(1920, 1080);
        window.OpenSettings("Audio Inputs");
        Click(WithText("Transcription"));
        Assert.True(Shows("No transcription inputs. Click + to add one."));
        Click(Find<Button>("Add Input"));
        await Until(() => audio.Open.Count == 1);
        TranscriptionInput Now() => Saved.TranscriptionInputs.Single();
        await Until(() => Find<ComboBox>("Device").ItemCount == 3);
        Choose("Device", "USB Interface");
        Choose("Channel", "2");
        await Until(() => audio.Open.Count == 1 && audio.Open.First() is ("usb", 1));
        audio.Tone(300, 0.1, 0.3);
        await Until(() => Shows("-20.0 dBFS peak"));
        Click(ScrolledTo(Find<ToggleButton>("Profanity filter")));
        Assert.Equal("mask", Now().Profanity.Mode);
        ScrolledTo(Find<TextBox>("Custom words"));
        Fill("Custom words", "heck");
        Press(Key.Enter);
        Click(ScrolledTo(WithText("Add Word Filter")));
        ScrolledTo(Find<TextBox>("Transcribed 1"));
        Fill("Transcribed 1", "rely");
        Press(Key.Enter);
        Fill("Replace with 1", "Relay");
        Press(Key.Enter);
        Assert.Equal(("heck", "rely", "Relay"), (Now().Profanity.Words, Now().Swaps[0].From, Now().Swaps[0].To));
        Snapshot("transcription-inputs");
        Click(ScrolledTo(Find<Button>("Remove filter 1")));
        Assert.Empty(Now().Swaps);
    }

    [AvaloniaFact]
    public void A_word_trigger_is_made_for_the_transcript()
    {
        OpenAutomation();
        var module = ModuleModel.CreateTranscription();
        Session.AddTile(module: module);
        Settle();
        string id = AutomationGraph.TileNodeId(Session.Tab!.Id, NodeCatalog.Transcription);
        Assert.NotNull(Card(id));
        Board.Fit();
        Settle();
        Click(WithText("Add Rule"));
        Fill("Rule 1 phrase", "let us pray");
        Press(Key.Enter);
        Click(WithText("Whole word"));
        var rule = (JsonObject)Graph.Settings(Graph.Nodes[id]).Arr("rules")![0]!;
        Assert.Equal(("let us pray", "wholeWord", false), (rule.Str("phrase"), rule.Str("matchMode"), rule.Bool("finalOnly")));
        string send = AddNode("action.oscSend", 700, 200);
        Link(id, send);
        Board.Fit();
        Snapshot("automation-words");
        Click(Find<Button>("Remove Rule 1"));
        Assert.Empty(Graph.Links);
    }
}
