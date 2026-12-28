using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

public sealed partial class NodeForm
{
    private void EditLight(string key, Action<JsonObject, JsonObject> change, SessionChange kind = Rebuild) => Change(key, s =>
    {
        if (s.Obj("action") is not { } action) s["action"] = action = new() { ["kind"] = "turnOn" };
        change(s, action);
    }, kind);

    private void ToggleOpen(string part)
    {
        if (!view.OpenRows.Remove(node.Id + part)) view.OpenRows.Add(node.Id + part);
        view.RebuildCard(node.Id);
    }

    private StackPanel SmartLight()
    {
        var all = view.Modules.Gear.Connections.Lights.Where(p => p.IsEnabled).ToList();
        if (all.Count == 0) return Rows(NodeCard.Note(Icons.Warning, "Add a Smart Light profile in Settings › Smart Lights before using this node.", NodeCard.Orange));
        var action = LightAction.From(settings);
        var profile = all.FirstOrDefault(p => Json.SameId(p.Id, action.ProfileId));
        List<(string, string)> connections = [("", "Select connection"), .. all.Select(p => (p.Id, p.ShownName))];
        if (action.ProfileId is { } saved && profile is null) connections.Add((saved, "Not on this computer"));
        var connection = Wide("Connection", Pick("Connection", [.. connections], profile?.Id ?? action.ProfileId ?? "", v => EditLight("profile", (s, a) =>
        {
            if (v.Length == 0) s.Remove("profileID");
            else s["profileID"] = v;
            if (all.FirstOrDefault(p => p.Id == v) is not { } chosen) return;
            s["providerType"] = chosen.Provider;
            // Lights of another connection aren't here.
            var ids = LightAction.LightsOf(s).Where(id => chosen.Lights.Any(l => l.Id == id)).ToList();
            if (ids.Count == 0 && chosen.Lights is [var first, ..]) ids = [first.Id];
            SetLights(s, ids);
        })));
        if (profile is null) return Rows(connection);

        var lights = profile.Lights;
        var scenes = profile.Scenes;
        // A scene picked from the list stands on its own. One typed or picked under Activate Scene goes with the lights.
        bool playsScene = action.Kind == "activateScene" && action.Scene is { Length: > 0 } && scenes.Any(s => s.Scene.Id == action.Scene);
        var chosenLights = lights.Where(l => action.Lights.Contains(l.Id)).ToList();
        var rows = Rows(connection);
        var refresh = OnBlack.Plain("Refresh Devices", () => { });
        var status = Note("");
        status.IsVisible = false;
        refresh.Click += async (_, _) =>
        {
            refresh.IsEnabled = false;
            string said;
            try
            {
                var found = await view.Modules.Gear.Lights.List(profile);
                if (view.Modules.Gear.Lights.Profile(profile.Id) is { } now)
                {
                    now.Lights = found;
                    view.Modules.Gear.Connections.Put(LightProfile.Kind, now);
                }
                said = $"Discovered {found.Count} device{(found.Count == 1 ? "" : "s")}.";
                view.RebuildCard(node.Id);
            }
            catch (GearException e) { said = e.Message; }
            (status.Text, status.IsVisible, refresh.IsEnabled) = (said, true, true);
        };
        rows.Children.Add(OnBlack.Split(OnBlack.Text(profile.ProviderName, 11.5, 400, OnBlack.Secondary), refresh));
        rows.Children.Add(status);

        // What it controls
        string target = playsScene ? scenes.First(s => s.Scene.Id == action.Scene).Scene.Name : action.Lights.Count == 0 ? "No target selected"
            : chosenLights.Count == 0 ? $"{action.Lights.Count} device{(action.Lights.Count == 1 ? "" : "s")}" : chosenLights.Count == 1 ? chosenLights[0].Name : $"{chosenLights[0].Name} +{chosenLights.Count - 1} more";
        // Open to begin with while nothing's chosen.
        bool isOpen = view.OpenRows.Contains(node.Id + "targets") != (action.Lights.Count == 0);
        var name = OnBlack.Text(target, 12.5, 600);
        (name.TextTrimming, name.MaxWidth) = (TextTrimming.CharacterEllipsis, 300);
        var summary = OnBlack.Button(OnBlack.Split(OnBlack.Row(7, OnBlack.Icon(playsScene ? Icons.Sparkles : NodeIcons.Bulb, 13, OnBlack.Secondary), name), OnBlack.Icon(isOpen ? Icons.ChevronDown : Icons.ChevronRight, 12, OnBlack.Secondary)),
            () => ToggleOpen("targets"), null, 8, OnBlack.Fill);
        (summary.HorizontalAlignment, summary.HorizontalContentAlignment, summary.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, new(10, 7));
        AutomationProperties.SetName(summary, "Devices and scenes");
        rows.Children.Add(summary);
        if (isOpen) rows.Children.Add(Targets(profile, action, playsScene));

        if (!playsScene)
        {
            // Only what every chosen light can do.
            bool Can(string what) => chosenLights.Count == 0 || chosenLights.All(l => l.Can.Contains(what));
            var kinds = LightAction.Kinds.Where(k => k.Value switch
            {
                "toggle" => Can(LightDevice.Toggles) || Can(LightDevice.Reads), "setBrightness" => Can(LightDevice.Level), "setColor" => Can(LightDevice.Colors),
                "setColorTemperature" => Can(LightDevice.Warmth), "queryState" => action.Kind == "queryState", _ => true,
            } || k.Value == action.Kind).ToArray();
            rows.Children.Add(Wide("Action", Pick("Action", kinds, action.Kind, v => EditLight("kind", (_, a) =>
            {
                a["kind"] = v;
                // The slider starts somewhere, and that's what is sent.
                if (v == "setBrightness" && a["brightnessPercent"] is null) a["brightnessPercent"] = 100.0;
                if (v == "setColorTemperature" && a["colorTemperatureKelvin"] is null) a["colorTemperatureKelvin"] = 3500;
            }))));
        }
        if (!playsScene) foreach (var control in LightValues(profile, action, chosenLights)) rows.Children.Add(control);

        rows.Children.Add(OnBlack.Divider());
        bool advanced = view.OpenRows.Contains(node.Id + "advanced");
        var more = OnBlack.Button(OnBlack.Row(6, OnBlack.Icon(advanced ? Icons.ChevronDown : Icons.ChevronRight, 11, OnBlack.Secondary), OnBlack.Text("Advanced", 12, 600, OnBlack.Secondary)), () => ToggleOpen("advanced"));
        more.HorizontalAlignment = HorizontalAlignment.Left;
        rows.Children.Add(more);
        if (advanced)
            rows.Children.AddRange([
                Switch("Show output ports (S = Success, F = Failure, T = State)", "showOutputPorts", false, Rebuild), Switch("Power input overrides configured action", "powerInputOverridesConfig", true),
                Switch("Brightness input overrides configured value", "brightnessInputOverridesConfig", true), Switch("Color input overrides configured value", "colorInputOverridesConfig", true),
            ]);
        return rows;
    }

    private static void SetLights(JsonObject s, IReadOnlyList<string> ids) =>
        (s["deviceIDs"], s["deviceID"]) = (new JsonArray([.. ids.Select(id => (JsonNode)id)]), ids.FirstOrDefault() ?? "");

    private StackPanel Targets(LightProfile profile, LightAction action, bool playsScene)
    {
        if (profile.Lights.Count == 0) return Rows(Note("No devices have been discovered for this connection yet."));
        Button Row(string icon, string text, bool isChosen, string? note, Action press)
        {
            var words = OnBlack.Row(8, OnBlack.Icon(isChosen ? Icons.CheckCircle : Icons.DashedCircle, 14, isChosen ? OnBlack.Accent : OnBlack.Secondary), OnBlack.Icon(icon, 12, OnBlack.Secondary), OnBlack.Text(text, 12));
            var button = OnBlack.Button(note is null ? words : OnBlack.Split(words, OnBlack.Text(note, 11, 400, OnBlack.Secondary)), press, null, 6);
            (button.HorizontalAlignment, button.HorizontalContentAlignment, button.Padding) = (HorizontalAlignment.Stretch, note is null ? HorizontalAlignment.Left : HorizontalAlignment.Stretch, new(4, 3));
            AutomationProperties.SetName(button, isChosen ? $"{text}, chosen" : text);
            return button;
        }
        var list = OnBlack.Column(3, OnBlack.Text("Devices & Groups", 11, 600, OnBlack.Secondary));
        foreach (var light in profile.Lights)
            list.Children.Add(Row(light.IsGroup ? Icons.Grid : NodeIcons.Bulb, light.Name, !playsScene && action.Lights.Contains(light.Id), light.IsOnline is { } on ? on ? "Online" : "Offline" : null, () =>
            {
                // Choosing the first light would close the list, which is open by itself only until then.
                if (action.Lights.Count == 0) view.OpenRows.Add(node.Id + "targets");
                EditLight("lights", (s, a) =>
                {
                    var ids = playsScene ? [light.Id] : LightAction.LightsOf(s).ToList() is var now && now.Remove(light.Id) ? now : [.. now, light.Id];
                    SetLights(s, ids);
                    if (ids.Count == 0) view.OpenRows.Remove(node.Id + "targets");
                    if (playsScene) ForgetScene(s, a);
                    string? needs = a.Str("kind") switch { "setBrightness" => LightDevice.Level, "setColor" => LightDevice.Colors, "setColorTemperature" => LightDevice.Warmth, _ => null };
                    if (needs is not null && profile.Lights.Any(l => ids.Contains(l.Id) && !l.Can.Contains(needs))) a["kind"] = "turnOn";
                });
            }));
        if (!playsScene && action.Lights.Count > 1)
            list.Children.Add(Note(profile.Provider == LightProfile.Govee ? "Govee cloud API may rate-limit rapid multi-device calls. Using a Scene below is more reliable." : "Action options are limited to capabilities shared by all selected devices."));
        if (profile.Scenes is { Count: > 0 } scenes)
        {
            list.Children.Add(OnBlack.Text("Scenes", 11, 600, OnBlack.Secondary));
            foreach (var (scene, light) in scenes)
                list.Children.Add(Row(Icons.Sparkles, scene.Name, playsScene && action.Scene == scene.Id, null, () =>
                {
                    view.OpenRows.Remove(node.Id + "targets");
                    EditLight("lights", (s, a) =>
                    {
                        SetLights(s, [light]);
                        (a["kind"], a["sceneID"], s["sceneName"]) = ("activateScene", scene.Id, scene.Name);
                    });
                }));
            if (playsScene) list.Children.Add(OnBlack.Plain("Switch to device control", () => EditLight("lights", ForgetScene)));
        }
        return list;
    }

    private static void ForgetScene(JsonObject s, JsonObject a)
    {
        a["kind"] = "turnOn";
        a.Remove("sceneID");
        s["sceneName"] = "";
    }

    private IEnumerable<Control> LightValues(LightProfile profile, LightAction action, List<LightDevice> lights)
    {
        void Put(string key, JsonNode? value) => EditLight(key, (_, a) =>
        {
            if (value is null) a.Remove(key);
            else a[key] = value;
        }, SessionChange.Content);
        Control Slide(string name, double value, double min, double max, double step, string unit, Action<double> changed)
        {
            var shown = OnBlack.Text($"{value:0}{unit}", 12, 500);
            var slider = new Slider { Minimum = min, Maximum = max, Value = value, TickFrequency = step, IsSnapToTickEnabled = true, SmallChange = step, LargeChange = step * 5 };
            AutomationProperties.SetName(slider, name);
            slider.PropertyChanged += (_, e) =>
            {
                if (e.Property != RangeBase.ValueProperty) return;
                shown.Text = $"{slider.Value:0}{unit}";
                changed(slider.Value);
            };
            return OnBlack.Column(2, OnBlack.Split(OnBlack.Text(name, 12, 400, OnBlack.Secondary), shown), slider);
        }
        switch (action.Kind)
        {
            case "setBrightness":
                yield return Slide("Brightness", action.Brightness ?? 100, 0, 100, 1, "%", v => Put("brightnessPercent", Math.Round(v)));
                break;
            case "setColor":
                var swatch = new Border { Width = 42, Height = 24, CornerRadius = new(6), Background = Shade(action.Color) };
                var hex = OnBlack.Text(action.Color?.Hex ?? "Enter a 6-digit hex color", 11, 400, OnBlack.Secondary);
                hex.VerticalAlignment = VerticalAlignment.Center;
                yield return Wide("Color", OnBlack.Field("Hex color (#RRGGBB)", action.Color?.Hex ?? "", v =>
                {
                    var color = LightColor.Parse(v);
                    (swatch.Background, hex.Text) = (Shade(color), color?.Hex ?? "Enter a 6-digit hex color");
                    Put("color", color?.ToJson());
                }, "Hex color (#RRGGBB)"));
                yield return OnBlack.Row(8, swatch, hex);
                break;
            case "setColorTemperature":
                yield return Slide("Color Temperature", action.Kelvin ?? 3500, 2000, 6500, 100, "K", v => Put("colorTemperatureKelvin", (int)Math.Round(v)));
                break;
            case "activateScene":
                if (lights.FirstOrDefault() is { Scenes.Count: > 0 } light)
                    yield return Wide("Scene", Pick("Scene", [("", "Select scene"), .. light.Scenes.Select(s => (s.Id, s.Name))], action.Scene ?? "", v => EditLight("sceneID", (s, a) =>
                    {
                        (a["sceneID"], s["sceneName"]) = (v, light.Scenes.FirstOrDefault(o => o.Id == v)?.Name ?? "");
                    })));
                else
                {
                    yield return Wide("Scene", OnBlack.Field("Scene or effect name / ID", action.Scene ?? "", v => EditLight("sceneID", (s, a) => (a["sceneID"], s["sceneName"]) = (v.Trim(), v.Trim()), SessionChange.Content), "Scene or effect name / ID"));
                    yield return Note(profile.Provider == LightProfile.Govee
                        ? "Enter a number — e.g. 1, 2, 3. Govee identifies scenes by integer, not by name. To find a scene's number: open the Govee app, tap the device, go to Effects, and long-press an effect. If you type a discovered scene name it will be resolved automatically."
                        : "No scenes were returned for this device. Enter the scene name or ID manually if the device supports scenes.");
                }
                break;
            case "flash":
                yield return Wide("Flashes", OnBlack.Row(0, PlainNumber(OnBlack, "Flashes", action.Flashes, 1, 10, true, v => Put("flashCount", (int)v))));
                yield return Note("Turns the light off then on rapidly. Ends with the light on.");
                break;
        }
        static IBrush Shade(LightColor? c) => c is null ? OnBlack.Fill : new SolidColorBrush(Color.FromRgb((byte)(c.Rgb >> 16), (byte)(c.Rgb >> 8), (byte)c.Rgb)).ToImmutable();
    }
}
