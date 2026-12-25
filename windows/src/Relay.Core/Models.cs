using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>
/// A tab, tile or module, read straight from the dashboard's JSON. Nothing is copied out, so fields this
/// app doesn't know are still there when the file is saved.
/// </summary>
public abstract class JsonModel(JsonObject json)
{
    public JsonObject Json { get; } = json;
    public string Id => Json.Str("id") ?? "";
}

public sealed class TabModel(JsonObject json) : JsonModel(json)
{
    public string Name
    {
        get => Json.Str("name") ?? "";
        set => Json["name"] = value;
    }

    public (double Width, double Height)? CanvasSize => Json.Pair("canvasSize") is { A: > 0, B: > 0 } p ? p : null;

    /// <summary>Shows another computer's tab as it was when the dashboard was saved. It can't be changed here.</summary>
    public bool IsMirror => !string.IsNullOrEmpty(Json.Str("lanMirrorShareId"));

    /// <summary>Set while computers edit this tab together.</summary>
    public string? SyncGroup => SharedTab.Group(Json);

    /// <summary>Joined from another computer, which runs the automations kept on the tab itself.</summary>
    public bool RunsElsewhere => SyncGroup is not null && !SharedTab.IsOwner(Json);

    public JsonArray TileArray
    {
        get
        {
            if (Json.Arr("tiles") is { } tiles) return tiles;
            var created = new JsonArray();
            Json["tiles"] = created;
            return created;
        }
    }

    public IEnumerable<TileModel> Tiles => TileArray.OfType<JsonObject>().Select(t => new TileModel(t));
    public TileModel? Tile(string? id) => Tiles.FirstOrDefault(t => Relay.Core.Json.SameId(t.Id, id));

    public static JsonObject Create(string name) => new()
    {
        ["id"] = Relay.Core.Json.NewId(),
        ["name"] = name,
        ["tiles"] = new JsonArray(),
        ["automationMode"] = "universal",
    };
}

public sealed class TileModel(JsonObject json) : JsonModel(json)
{
    public const double DefaultWidth = 260, DefaultHeight = 200, MinimumSize = 40;

    public string Name
    {
        get => Json.Str("name") ?? "";
        set => Json["name"] = value;
    }

    public double X => Json.Pair("offset")?.A ?? 0;
    public double Y => Json.Pair("offset")?.B ?? 0;
    public double Width => Json.Pair("size") is { A: > 0 } p ? p.A : DefaultWidth;
    public double Height => Json.Pair("size") is { B: > 0 } p ? p.B : DefaultHeight;

    public void Place(double x, double y, double width, double height)
    {
        Json["offset"] = Relay.Core.Json.Pair(x, y);
        // A tile with no saved size takes one from its modules on the Mac, so moving it doesn't give it one.
        if (width != Width || height != Height) Json["size"] = Relay.Core.Json.Pair(Math.Max(MinimumSize, width), Math.Max(MinimumSize, height));
    }

    public bool ShowsTitle { get => Json.Bool("showsTitle") ?? false; set => Json["showsTitle"] = value; }
    public bool IsHidden { get => Json.Bool("isHidden") ?? false; set => Json["isHidden"] = value; }
    public bool IsHorizontal => Json.Str("moduleLayout") == "horizontal";
    public string? Collapse => Json.Str("collapse") is "down" or "up" ? Json.Str("collapse") : null;

    public double CornerRadius
    {
        get => Math.Max(0, Json.Num("cornerRadius") ?? 12);
        set => Json["cornerRadius"] = value;
    }

    public double BackgroundOpacity => Math.Clamp(Json.Num("backgroundOpacity") ?? 1, 0, 1);

    public RelayColor BackgroundColor =>
        RelayColor.From(Json.Obj("backgroundCustomColor")) ?? RelayColor.ForBackgroundStyle(Json.Str("backgroundStyle"));

    /// <summary>A flat color replaces a gradient, as it does in the Mac inspector.</summary>
    public void SetBackground(RelayColor color)
    {
        Json["backgroundCustomColor"] = color.ToJson();
        Json.Remove("backgroundGradient");
    }

    public (RelayColor Start, RelayColor End, string Direction)? Gradient
    {
        get
        {
            var g = Json.Obj("backgroundGradient");
            if (RelayColor.From(g?.Obj("startColor")) is not { } start || RelayColor.From(g?.Obj("endColor")) is not { } end) return null;
            return (start, end, g!.Str("direction") ?? "down");
        }
    }

    public (RelayColor Color, double Width)? Border =>
        Json.Obj("border") is { } b && RelayColor.From(b.Obj("color")) is { } c && b.Num("width") is { } w
            ? (c, Math.Clamp(w, 1, 8)) : null;

    public (RelayColor Color, double Radius)? Glow
    {
        get
        {
            if (Json.Obj("glow") is not { } g || RelayColor.From(g.Obj("color")) is not { } c) return null;
            return g.Str("strength") switch
            {
                "soft" => (c.Faded(0.5), 6),
                "medium" => (c.Faded(0.75), 12),
                "strong" => (c, 20),
                _ => null,
            };
        }
    }

    /// <summary>The settings under a key such as "border", created when first changed.</summary>
    public JsonObject Group(string key)
    {
        if (Json.Obj(key) is { } group) return group;
        var created = new JsonObject();
        Json[key] = created;
        return created;
    }

    /// <summary>
    /// Changes how the name looks. Relay for Mac ignores a title style with any part missing, so the parts
    /// not set yet are written with their usual values.
    /// </summary>
    public void SetTitleStyle(string key, JsonNode value)
    {
        var style = Group("titleStyle");
        var usual = Relay.Core.TitleStyle.Standard;
        style["style"] ??= "text";
        style["fontSize"] ??= usual.FontSize;
        style["fontWeight"] ??= "bold";
        style["color"] ??= usual.Color.ToJson();
        style["alignment"] ??= "leading";
        style["capitalization"] ??= "normal";
        style["showsDivider"] ??= usual.ShowsDivider;
        style["barColor"] ??= usual.BarColor.ToJson();
        style[key] = value;
    }

    public TitleStyle TitleStyle => TitleStyle.From(Json.Obj("titleStyle"));

    public double TitleHeaderHeight =>
        Collapse is not null ? Math.Max(44, TitleStyle.HeaderHeight) : ShowsTitle ? TitleStyle.HeaderHeight : 0;

    /// <summary>Tiles saved before the padding was stored have always been drawn with 12.</summary>
    public double ContentPadding => Math.Clamp(Json.Num("contentPadding") ?? 12, 0, 100);
    public double ModuleSpacing => Math.Clamp(Json.Num("moduleSpacing") ?? 8, 0, 60);

    public double? TextFontSize => Json.Num("textFontSize") is > 0 and var s ? s : null;
    public int TextWeight(int fallback) => TextStyle.Weight(Json.Str("textFontWeight"), fallback);
    public RelayColor TextColor => RelayColor.From(Json.Obj("textColor")) ?? RelayColor.White;
    public string? TextCapitalization => Json.Str("textCapitalization");
    public Justify TextJustification => TextStyle.Justification(Json.Str("textJustification"));

    public IReadOnlyList<ModuleModel> Modules =>
        (Json.Arr("modules") ?? []).OfType<JsonObject>().Select(m => new ModuleModel(m)).OrderBy(m => m.Order).ToList();

    public ModuleModel? Module(string? id) => Modules.FirstOrDefault(m => Relay.Core.Json.SameId(m.Id, id));

    public static JsonObject Create(string name, double x, double y, double width, double height, JsonObject? module)
    {
        var tile = new JsonObject
        {
            ["id"] = Relay.Core.Json.NewId(),
            ["name"] = name,
            ["kind"] = new JsonObject { ["type"] = "empty" },
            ["modules"] = module is null ? new JsonArray() : new JsonArray(module),
            ["moduleLayout"] = "vertical",
            ["offset"] = Relay.Core.Json.Pair(x, y),
            ["size"] = Relay.Core.Json.Pair(width, height),
            ["backgroundStyle"] = "system",
            ["backgroundOpacity"] = 1.0,
            ["cornerRadius"] = 12.0,
            ["contentPadding"] = 0.0,
            ["showsTitle"] = false,
            ["isHidden"] = false,
        };
        return tile;
    }
}

/// <summary>Tiles kept together under a name and color, to select in one click.</summary>
public sealed class TileGroupModel(JsonObject json) : JsonModel(json)
{
    /// <summary>The Mac's blue, which a new group starts with.</summary>
    public static readonly RelayColor Blue = RelayColor.ForBackgroundStyle("blue");

    public string Name => Json.Str("name") ?? "";
    public RelayColor Color => RelayColor.From(Json.Obj("color")) ?? Blue;
    public IReadOnlyList<string> TileIds =>
        (Json.Arr("tileIds") ?? []).Select(n => n is JsonValue v && v.TryGetValue(out string? s) ? s : null).OfType<string>().ToList();

    public void Set(string name, RelayColor color, IEnumerable<string> tileIds)
    {
        Json["name"] = name;
        Json["color"] = color.ToJson();
        Json["tileIds"] = new JsonArray([.. tileIds.Select(id => (JsonNode)id)]);
    }

    public static JsonObject Create(string name, RelayColor color, IEnumerable<string> tileIds)
    {
        var group = new TileGroupModel(new JsonObject { ["id"] = Relay.Core.Json.NewId() });
        group.Set(name, color, tileIds);
        return group.Json;
    }
}

public sealed class ModuleModel(JsonObject json) : JsonModel(json)
{
    /// <summary>A module with no kind has always meant Time.</summary>
    public string Type => Json["kind"] is null ? "time" : Json.Obj("kind")?.Str("type") ?? "";
    public ModuleKindInfo Kind => ModuleKinds.Info(Type);
    public int Order => Json.Int("order") ?? 0;
    public double PaddingTop => Math.Clamp(Json.Num("paddingTop") ?? 0, 0, 200);
    public double PaddingBottom => Math.Clamp(Json.Num("paddingBottom") ?? 0, 0, 200);
    public double? FixedHeight => Json.Num("moduleHeightPoints") is > 0 and var h ? Math.Min(h, 4000) : null;

    /// <summary>The settings stored inside the kind, such as a person's name.</summary>
    public JsonObject Settings => Json.Obj("kind")?.Obj(Type) ?? new JsonObject();

    /// <summary>The settings stored beside the kind (Time keeps its own there), created when first changed.</summary>
    public JsonObject TimeConfig
    {
        get
        {
            if (Json.Obj("timeConfig") is { } config) return config;
            var created = new JsonObject();
            Json["timeConfig"] = created;
            return created;
        }
    }

    private static JsonObject Create(JsonObject kind) => new()
    {
        ["id"] = Relay.Core.Json.NewId(),
        ["kind"] = kind,
        ["order"] = 0,
        ["paddingTop"] = 0.0,
        ["paddingBottom"] = 0.0,
    };

    public static JsonObject CreateTime(string mode = "clock")
    {
        var module = Create(new JsonObject { ["type"] = "time" });
        module["timeConfig"] = new JsonObject
        {
            ["modeRaw"] = mode,
            ["countdownSeconds"] = 300,
            ["clockShowsDate"] = true,
            ["clockDateFormat"] = "EEE, MMM d",
            ["clockTimeFormat"] = "",
            ["showHeader"] = true,
            ["clockFillsTile"] = true,
        };
        return module;
    }

    public static JsonObject CreateText(string text = "New text module") => Create(new JsonObject
    {
        ["type"] = "text",
        ["text"] = new JsonObject
        {
            ["id"] = Relay.Core.Json.NewId(),
            ["content"] = text,
            ["showsHeaderBackground"] = true,
        },
    });

    public static JsonObject CreatePerson(string first = "Person", string last = "", string role = "Role") => Create(new JsonObject
    {
        ["type"] = "person",
        ["person"] = new JsonObject
        {
            ["name"] = $"{first} {last}".Trim(),
            ["firstName"] = first,
            ["lastName"] = last,
            ["role"] = role,
            ["initials"] = first.Length > 0 ? first[..1].ToUpperInvariant() : "",
            ["source"] = "custom",
            ["showPCOBadge"] = false,
        },
    });

    public static JsonObject CreateImage() => Create(new JsonObject
    {
        ["type"] = "image",
        ["image"] = new JsonObject { ["id"] = Relay.Core.Json.NewId(), ["contentMode"] = "fit" },
    });

    /// <summary>The rundown's settings, which the Mac keeps beside the kind too. Everything left out has its usual value.</summary>
    public RundownConfig Rundown => new(Json.Obj("pcoConfig"));

    public void EditRundown(Action<JsonObject, RundownConfig> change)
    {
        if (Json.Obj("pcoConfig") is not { } config) Json["pcoConfig"] = config = [];
        change(config, new(config));
    }

    public static JsonObject CreatePcoRundown()
    {
        var module = Create(new JsonObject { ["type"] = "pcoRundown" });
        module["pcoConfig"] = new JsonObject { ["showHeader"] = true, ["showServiceRundown"] = true, ["showTeamAssignments"] = false };
        return module;
    }

    public static JsonObject CreatePcoLive() => Create(new JsonObject
    {
        ["type"] = "pcoLive",
        ["pcoLive"] = new JsonObject
        {
            ["countdownMode"] = "fullItemLength",
            ["showsNext"] = true,
            ["showsServiceClock"] = true,
            ["showsController"] = true,
            ["showsItemDetail"] = false,
            ["warningSeconds"] = 30,
            ["updateIntervalSeconds"] = 5,
        },
    });

    /// <summary>Settings the Mac keeps beside the kind, created when first changed.</summary>
    public JsonObject Config(string key)
    {
        if (Json.Obj(key) is { } config) return config;
        // Relay for Mac can only read these with every setting there.
        var created = key switch { "shureConfig" => ShureDefaults(), "timecodeConfig" => TimecodeDefaults(), _ => new JsonObject() };
        Json[key] = created;
        return created;
    }

    public static JsonObject CreateProPresenter()
    {
        var module = Create(new JsonObject { ["type"] = "proPresenter" });
        module["proPresenterConfig"] = new JsonObject
        {
            ["id"] = module["id"]!.DeepClone(), ["dataMode"] = "slideCurrentNext", ["showPresentationName"] = true, ["showArrangementName"] = true,
            ["showSlideNumbers"] = false, ["showGroupName"] = false, ["showGroupColor"] = false, ["slideContentMode"] = "text", ["maxPreviewLines"] = 2,
            ["messageTarget"] = "stage", ["showHostAndPort"] = false,
        };
        return module;
    }

    public static JsonObject CreateResolume()
    {
        var module = Create(new JsonObject { ["type"] = "resolume", ["resolume"] = new JsonObject { ["displayMode"] = "finalOutput" } });
        module["resolumeConfig"] = new JsonObject
        {
            ["id"] = module["id"]!.DeepClone(), ["endpoint"] = new JsonObject { ["host"] = "127.0.0.1", ["port"] = 8080 }, ["pollIntervalSeconds"] = 1.5,
            ["showTitle"] = true, ["showThumbnails"] = true, ["thumbnailSize"] = 44.0, ["view"] = "allLayers", ["showsEmptyLayers"] = true, ["endWarningSeconds"] = 30,
        };
        return module;
    }

    public static JsonObject CreatePicker() => Create(new JsonObject
    {
        ["type"] = "rosterPicker",
        ["rosterPicker"] = new JsonObject
        {
            ["id"] = Relay.Core.Json.NewId(), ["cachedRosterColumns"] = new JsonArray(), ["cachedRosterRows"] = new JsonArray(), ["header"] = "Picker",
            ["showsHeaderBackground"] = true, ["showsColumnName"] = true, ["showsRowNumber"] = false,
        },
    });

    public static JsonObject CreateRosterTeam()
    {
        var module = Create(new JsonObject { ["type"] = "rosterTeamAssignments" });
        module["rosterTeamAssignmentsConfig"] = new JsonObject
        {
            ["sortMode"] = "rosterOrder", ["groupByTeam"] = false, ["showHeader"] = true,
            ["extras"] = new JsonObject { ["byRowID"] = new JsonObject(), ["showPersonAvatars"] = false },
        };
        return module;
    }

    public static JsonObject CreatePcoTeam()
    {
        var module = Create(new JsonObject { ["type"] = "pcoTeamAssignments" });
        module["pcoConfig"] = new JsonObject
        {
            ["showHeader"] = false, ["showServiceRundown"] = false, ["showTeamAssignments"] = true,
            ["teamExtras"] = new JsonObject
            {
                ["byKey"] = new JsonObject(), ["roleRulesByPosition"] = new JsonObject(), ["showPersonAvatars"] = true, ["personPhotoSource"] = "localFolder",
            },
        };
        return module;
    }

    public static JsonObject CreateWebpage() => Create(new JsonObject
    {
        ["type"] = "webpage",
        ["webpage"] = new JsonObject
        {
            ["id"] = Relay.Core.Json.NewId(), ["urlString"] = "", ["refreshIntervalSeconds"] = 0.0, ["sessionMode"] = "rememberLogin",
            ["renderMode"] = "automatic", ["allowInteractionInLiveMode"] = false,
        },
    });

    public static JsonObject CreateDocument() => Create(new JsonObject
    {
        ["type"] = "document",
        ["document"] = new JsonObject { ["id"] = Relay.Core.Json.NewId(), ["selectedPageIndex"] = 0 },
    });

    public static JsonObject CreateShure()
    {
        var module = Create(new JsonObject { ["type"] = "shureWireless" });
        module["shureConfig"] = ShureDefaults();
        return module;
    }

    private static JsonObject ShureDefaults() => new()
    {
        ["showDeviceName"] = true, ["showChannelName"] = true, ["showIPPort"] = false, ["showFrequency"] = true, ["showBattery"] = true, ["showRFStrength"] = true, ["showAudioMeter"] = true,
        ["demoEnabled"] = false, ["demoIsIem"] = false, ["demoMicName"] = "Pastor Mic", ["demoDeviceName"] = "Demo Rack", ["demoBatteryPercent"] = 82, ["demoFrequencyMHz"] = 552.125,
    };

    public static JsonObject CreateSennheiser()
    {
        var module = Create(new JsonObject { ["type"] = "sennheiserWireless" });
        module["sennheiserConfig"] = new JsonObject
        {
            ["channelIndex"] = 1, ["showDeviceName"] = true, ["showChannelName"] = true, ["showHost"] = false, ["showFrequency"] = true, ["showBattery"] = true, ["showRF"] = true, ["showAudio"] = true,
        };
        return module;
    }

    public static JsonObject CreateShureOverview()
    {
        var module = Create(new JsonObject { ["type"] = "shureOverview" });
        module["shureOverviewConfig"] = new JsonObject { ["deviceScope"] = "allShureDevices", ["audioActivityMode"] = 1, ["sortOrder"] = "severity", ["displayStyle"] = "list" };
        return module;
    }

    public static JsonObject CreateConsoleMeters() => Create(new JsonObject
    {
        ["type"] = "consoleMeters",
        ["consoleMeters"] = new JsonObject
        {
            ["firstChannel"] = 1, ["channelCount"] = 16, ["showChannelNames"] = true, ["style"] = "automatic", ["showDBValues"] = true, ["showPeakHold"] = true, ["showDynamics"] = true,
        },
    });

    public static JsonObject CreateKlangCue() => Create(new JsonObject
    {
        ["type"] = "klangCue",
        ["klangCue"] = new JsonObject { ["columns"] = 0, ["showsOffButton"] = true, ["tapCuedMixToTurnOff"] = true, ["worksWhileEditing"] = false },
    });

    public static JsonObject CreateTimecode()
    {
        var module = Create(new JsonObject { ["type"] = "timecode" });
        module["timecodeConfig"] = TimecodeDefaults();
        return module;
    }

    private static JsonObject TimecodeDefaults() => new() { ["timecodeMIDISourceID"] = -1, ["showHeader"] = true };

    public static JsonObject CreateMusicPlayer() => Create(new JsonObject
    {
        ["type"] = "musicPlayer",
        ["musicPlayer"] = new JsonObject
        {
            ["app"] = "spotify", ["showsArtwork"] = true, ["showsVolume"] = true, ["showsFadeOutButton"] = true, ["showsPlaylists"] = true, ["fadeOutSeconds"] = 5.0,
            ["worksWhileEditing"] = false,
        },
    });

    public static JsonObject CreateNdi() => Create(new JsonObject
    {
        ["type"] = "ndi",
        ["ndi"] = new JsonObject
        {
            ["sourceID"] = "", ["sourceName"] = "", ["interfaceSelection"] = new JsonObject { ["type"] = "globalPreferred" }, ["qualityTier"] = "preview", ["fpsCap"] = 15,
            ["audioEnabled"] = false, ["allowAutoFallback"] = true, ["preferLowLatency"] = true, ["showOverlay"] = true, ["isMuted"] = true, ["displayMode"] = "fit",
            ["lastKnownResolution"] = "",
        },
    });

    public static JsonObject CreateTranscription() => Create(new JsonObject
    {
        ["type"] = "liveTranscription",
        ["liveTranscription"] = new JsonObject
        {
            ["isEnabled"] = true, ["label"] = "Live Transcription", ["showsDiagnostics"] = false, ["sources"] = new JsonArray(Speech.TranscriptionSource.Create(0)),
            ["retention"] = new JsonObject { ["limitsEnabled"] = false, ["maxMinutes"] = 10, ["maxEntries"] = 400, ["maxCharacters"] = 8000 }, ["profanity"] = new Speech.ProfanitySettings().ToJson(),
            ["quality"] = "balanced", ["includeTimestampsInExport"] = true, ["includeSourceNamesInExport"] = true, ["usesRelativeTimestamps"] = false, ["listensOutsideLiveMode"] = true,
        },
    });

    public static JsonObject CreateYouTube() => Create(new JsonObject
    {
        ["type"] = "youtubeStreamMonitor",
        ["youtubeStreamMonitor"] = new JsonObject { ["id"] = Relay.Core.Json.NewId(), ["pollIntervalSeconds"] = 15.0, ["showHealthDetails"] = true },
    });

    public static JsonObject CreateDawTransport()
    {
        var module = Create(new JsonObject { ["type"] = "dawTransport" });
        module["dawTransportConfig"] = new JsonObject
        {
            ["dawType"] = "proToolsHUI", ["connectionName"] = "", ["commandMode"] = "hui", ["displayMode"] = "automatic", ["appendMTCToDAWDisplay"] = false,
            ["showHeader"] = true, ["showTimer"] = true, ["showTransportButtons"] = true, ["showDebugUI"] = false,
        };
        return module;
    }

    public static JsonObject CreateSplMeter() => Create(new JsonObject
    {
        ["type"] = "dbReader",
        ["dbReader"] = new JsonObject
        {
            ["isEnabled"] = true, ["showsTitle"] = true, ["weighting"] = "a", ["timeWeighting"] = "fast", ["averagingEnabled"] = false, ["averagingWindowSeconds"] = 60.0, ["showMainValue"] = true,
            ["showGraph"] = true, ["graphHeight"] = 120.0, ["showGraphUnits"] = true, ["publishHz"] = 10.0, ["isArmedByUser"] = false, ["historyWindowSeconds"] = 30.0, ["historyMaxSeconds"] = 600.0,
            ["exportIncludeRawDbFS"] = true, ["exportIncludePeak"] = true, ["limitColorEnabled"] = false, ["limitWarningDb"] = 90.0, ["limitAlertDb"] = 100.0, ["showsLimitText"] = true,
            ["showBarMeter"] = false, ["caUpperLimit"] = 12.0, ["caLowerLimit"] = 8.0,
        },
    });

    public static JsonObject CreateRta() => Create(new JsonObject
    {
        ["type"] = "rta",
        ["rta"] = new JsonObject
        {
            ["bandResolution"] = "thirdOct", ["displayMode"] = "bars", ["showPeakHold"] = true, ["peakHoldDecayDbPerSec"] = 20.0, ["timeSmoothing"] = "fast", ["dBRangeLow"] = -90.0, ["dBRangeHigh"] = 0.0,
            ["showFrequencyAxis"] = true, ["showDBAxis"] = true, ["opacity"] = 1.0, ["isEnabled"] = true, ["levelScale"] = "dbfs", ["weighting"] = "z",
        },
    });

    public static JsonObject CreateSpectrograph() => Create(new JsonObject
    {
        ["type"] = "spectrograph",
        ["spectrograph"] = new JsonObject
        {
            ["frequencyScale"] = "logarithmic", ["dBRangeLow"] = -90.0, ["dBRangeHigh"] = 0.0, ["scrollRate"] = 24.0, ["colorMap"] = new JsonObject { ["preset"] = "firePlasma", ["customStops"] = new JsonArray() },
            ["showFrequencyAxis"] = true, ["opacity"] = 1.0, ["isEnabled"] = true, ["linkToRTA"] = false, ["levelScale"] = "dbfs",
        },
    });

    public static JsonObject CreateButton() => Create(new JsonObject
    {
        ["type"] = "button",
        ["button"] = new JsonObject
        {
            ["id"] = Relay.Core.Json.NewId(), ["buttons"] = new JsonArray(ButtonModel.Create()),
            ["sharedStyle"] = new JsonObject { ["cornerRadius"] = 12.0, ["horizontalPadding"] = 12.0, ["verticalPadding"] = 10.0, ["buttonSpacing"] = 8.0 },
            ["layout"] = new JsonObject(),
        },
    });

    public static JsonObject CreateSeparator() => Create(new JsonObject
    {
        ["type"] = "separator",
        ["separator"] = new JsonObject { ["id"] = Relay.Core.Json.NewId(), ["thickness"] = 2.0, ["style"] = "solid" },
    });
}

/// <summary>A line on the canvas to line tiles up with.</summary>
public sealed class GuideModel(JsonObject json) : JsonModel(json)
{
    public bool IsVertical => Json.Str("orientation") == "vertical";
    public double Position => Json.Num("position") ?? 0;
    public RelayColor Tint => RelayColor.From(Json.Obj("tint")) ?? new(0.24, 0.56, 0.98);
}

/// <summary>A tile's look, apart from its size, layout and modules: what Copy Style carries.</summary>
public static class TileStyles
{
    private static readonly string[] Keys =
    [
        "backgroundStyle", "backgroundOpacity", "cornerRadius", "backgroundCustomColor", "backgroundGradient", "showsTitle",
        "contentPadding", "moduleSpacing", "textFontSize", "textFontWeight", "textColor", "textCapitalization",
        "textJustification", "textVerticalAlignment", "border", "glow", "titleStyle",
    ];

    public static JsonObject Read(JsonObject tile)
    {
        var style = new JsonObject();
        foreach (string key in Keys)
            if (tile[key] is { } value) style[key] = value.DeepClone();
        // Relay for Mac can't read a default style without these.
        style["backgroundStyle"] ??= "system";
        style["backgroundOpacity"] ??= 1.0;
        style["cornerRadius"] ??= 12.0;
        style["showsTitle"] ??= false;
        return style;
    }

    public static void Apply(JsonObject style, JsonObject tile)
    {
        foreach (string key in Keys)
        {
            if (style[key] is { } value) tile[key] = value.DeepClone();
            else tile.Remove(key);
        }
    }
}
