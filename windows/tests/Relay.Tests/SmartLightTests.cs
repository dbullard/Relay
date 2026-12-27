using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

/// <summary>Hue and Govee lights, on a pretend bridge and a pretend cloud.</summary>
public class SmartLightTests
{
    internal const string Host = "10.0.0.7", BridgeId = "001788fffe123456", Cloud = "openapi.api.govee.com/router/api/v1/";
    private readonly FakeGear gear = new();
    private readonly Connections connections = new();
    private readonly SmartLights lights;
    private readonly LightProfile hue = LightProfile.Create("Stage", LightProfile.Hue, Host), govee = LightProfile.Create("Lobby", LightProfile.Govee);

    public SmartLightTests()
    {
        lights = new(connections, gear.Network);
        SetUp(gear);
        foreach (var profile in new[] { hue, govee }) connections.Put(LightProfile.Kind, profile);
        connections.SetSecret(hue.SecretId, "hue-key");
        connections.SetSecret(govee.SecretId, "govee-key");
    }

    /// <summary>A bridge with a color lamp and a plug in one room, and an account with a strip, a sensor and a group.</summary>
    internal static void SetUp(FakeGear gear)
    {
        gear.Bridges[Host] = BridgeId;
        string at = $"{Host}/clip/v2/resource/";
        const string Lamp = """{"id":"l1","on":{"on":false},"dimming":{"brightness":40.5},"color":{"xy":{"x":0.31,"y":0.33}},"color_temperature":{"mirek":250}}""", Plug = """{"id":"l2","on":{"on":true}}""";
        gear.Web[at + "device"] = """
            {"data":[{"id":"d0","metadata":{"name":"Bridge"},"product_data":{"model_id":"BSB002"},"services":[{"rid":"b","rtype":"bridge"}]},
            {"id":"d1","metadata":{"name":"Pulpit"},"product_data":{"model_id":"LCA001"},"services":[{"rid":"z","rtype":"zigbee"},{"rid":"l1","rtype":"light"}]},
            {"id":"d2","metadata":{"name":"Lamp Plug"},"product_data":{"model_id":"LOM001"},"services":[{"rid":"l2","rtype":"light"}]}]}
            """;
        gear.Web[at + "light"] = $$"""{"data":[{{Lamp}},{{Plug}}]}""";
        gear.Web[at + "scene"] = """{"data":[{"id":"s2","metadata":{"name":"Worship"},"group":{"rid":"r1","rtype":"room"}},{"id":"s1","metadata":{"name":"Message"},"group":{"rid":"zone","rtype":"zone"}},{"id":"s3","metadata":{"name":"Other"},"group":{"rid":"r9","rtype":"room"}}]}""";
        gear.Web[at + "room"] = """{"data":[{"id":"r1","children":[{"rid":"d1","rtype":"device"}]}]}""";
        gear.Web[at + "zone"] = """{"data":[{"id":"zone","children":[{"rid":"l1","rtype":"light"}]}]}""";
        gear.Web[at + "light/l1"] = $$"""{"data":[{{Lamp}}]}""";
        gear.Web[at + "light/l2"] = $$"""{"data":[{{Plug}}]}""";
        gear.Web[at + "scene/s2"] = """{"data":[]}""";
        gear.Web[Cloud + "user/devices"] = """
            {"code":200,"message":"success","data":[
            {"sku":"H619A","device":"AA:BB","deviceName":"Bar Strip","type":"devices.types.light","capabilities":[{"type":"devices.capabilities.on_off","instance":"powerSwitch"},
              {"type":"devices.capabilities.range","instance":"brightness"},{"type":"devices.capabilities.color_setting","instance":"colorRgb"},{"type":"devices.capabilities.color_setting","instance":"colorTemperatureK"},
              {"type":"devices.capabilities.dynamic_scene","instance":"lightScene","parameters":{"dataType":"ENUM","options":[{"name":"Sunset","value":{"id":7,"paramId":70}},{"name":"Aurora","value":3}]}}]},
            {"sku":"H5179","device":"CC","deviceName":"Thermometer","type":"devices.types.thermometer"},
            {"sku":"BaseGroup","device":"9","deviceName":"All Bars","type":"devices.types.group"}]}
            """;
        gear.Web[Cloud + "device/control"] = """{"code":200,"msg":"success"}""";
        gear.Web[Cloud + "device/state"] = """{"code":200,"payload":{"sku":"H619A","device":"AA:BB","capabilities":[{"type":"x","instance":"online","state":{"value":true}},{"type":"x","instance":"powerSwitch","state":{"value":1}}]}}""";
    }

    private Task<string?> Do(LightProfile profile, string light, string kind, double? level = null, string? color = null, int? kelvin = null, string? scene = null, int flashes = 3) =>
        lights.Run(new(profile.Id, light.Split(','), kind, level, color is null ? null : LightColor.Parse(color), kelvin, scene, flashes, ""), TestContext.Current.CancellationToken);

    private IEnumerable<string> Puts => gear.Told.Select(t => t.Url[(t.Url.LastIndexOf("resource/", StringComparison.Ordinal) + 9)..] + " " + t.Body);

    [Fact]
    public async Task A_bridge_says_what_its_lights_can_do_and_which_scenes_go_with_them()
    {
        var found = await lights.List(hue, stop: TestContext.Current.CancellationToken);
        Assert.Equal(["Pulpit", "Lamp Plug"], found.Select(l => l.Name));
        Assert.Equal(["power", "stateRead", "toggle", "brightness", "color", "colorTemperature", "scene"], found[0].Can);
        Assert.Equal(["Message", "Worship"], found[0].Scenes.Select(s => s.Name));
        Assert.Equal((false, 40.5, 4000), (found[0].State!.IsOn, found[0].State!.Brightness, found[0].State!.Kelvin));
        Assert.Equal(["power", "stateRead", "toggle"], found[1].Can);
        Assert.All(gear.Asked, a => Assert.Equal(("GET", "hue-key"), (a.Method, a.Password)));
        // Everything the Mac's own list has survives being saved.
        hue.Lights = found;
        Assert.Equal(["Message", "Worship"], hue.Scenes.Select(s => s.Scene.Name));
        Assert.Equal(found.Select(l => l.ToJson("philipsHue").ToJsonString()), hue.Lights.Select(l => l.ToJson("philipsHue").ToJsonString()));
    }

    [Fact]
    public async Task Hue_commands_are_what_the_mac_sends()
    {
        Assert.Null(await Do(hue, "l1", "turnOn"));
        Assert.Null(await Do(hue, "d1", "turnOff"));
        Assert.Null(await Do(hue, "l1", "toggle"));
        Assert.Null(await Do(hue, "l2", "toggle"));
        Assert.Null(await Do(hue, "l1", "setBrightness", level: 140));
        Assert.Null(await Do(hue, "l1", "setColorTemperature", kelvin: 4000));
        Assert.Null(await Do(hue, "l1", "activateScene", scene: "s2"));
        Assert.Equal(["""light/l1 {"on":{"on":true}}""", """light/l1 {"on":{"on":false}}""", """light/l1 {"on":{"on":true}}""", """light/l2 {"on":{"on":false}}""", """light/l1 {"dimming":{"brightness":100}}""",
            """light/l1 {"color_temperature":{"mirek":250}}""", """scene/s2 {"recall":{"action":"active"}}"""], Puts);
        Assert.Null(await Do(hue, "l1", "setColor", color: "#FF0000"));
        var xy = JsonNode.Parse(gear.Told.Last().Body)!["color"]!["xy"]!;
        Assert.Equal((0.7006, 0.2993), (Math.Round((double)xy["x"]!, 4), Math.Round((double)xy["y"]!, 4)));
        // The lights are only looked up once.
        Assert.Single(gear.Asked, a => a.Url.EndsWith("resource/device"));
    }

    [Fact]
    public async Task What_went_wrong_is_said_for_every_light()
    {
        Assert.Equal("Lamp Plug does not support brightness changes in Hue.", await Do(hue, "l1,l2", "setBrightness", level: 50));
        Assert.Equal("The saved Hue light could not be found. Refresh devices and choose the light again.", await Do(hue, "gone", "turnOn"));
        Assert.Equal("The selected Hue scene is no longer available. Refresh devices and choose a scene again.", await Do(hue, "l1", "activateScene", scene: "s3"));
        Assert.Equal("Enter a brightness value before running this node.", await Do(hue, "l1", "setBrightness"));
        foreach (var (status, text) in new[] { (403, "Hue bridge pairing is required. Press the bridge link button and try again."), (404, "That Hue light or scene no longer exists on the bridge. Refresh devices and choose it again."),
            (429, "The provider asked Relay to slow down. Please try again in a moment."), (503, "The Hue bridge is busy. Try again in a moment."), (500, "Hue bridge request failed with status 500.") })
        {
            gear.Web[$"{Host}/clip/v2/resource/light/l2"] = status;
            Assert.Equal(text, await Do(hue, "l2", "turnOn"));
        }
        connections.SetSecret(hue.SecretId, "");
        Assert.Equal("Hue bridge application key is missing. Open Smart Lights settings and update the saved credentials.", await Do(hue, "l1", "turnOn"));
        connections.Remove(LightProfile.Kind, hue.Id);
        Assert.Equal("The selected smart light profile could not be found.", await Do(hue, "l1", "turnOn"));
    }

    [Fact]
    public async Task The_bridge_is_remembered_and_another_is_refused()
    {
        Assert.Null(await Do(hue, "l1", "turnOn"));
        Assert.Equal("001788FFFE123456", lights.Profile(hue.Id)!.Json.Str("bridgeIdentifier"));
        gear.Bridges[Host] = "001788fffe999999";
        int asked = gear.Asked.Count;
        Assert.Equal("This address now answers as Hue bridge 001788FFFE999999, not the saved bridge 001788FFFE123456. If the bridge was replaced or its IP address changed, update the address or pair again.", await Do(hue, "l1", "turnOn"));
        // Its key never went to the other one.
        Assert.Equal(asked, gear.Asked.Count);
        Assert.Equal("The device at this address did not identify itself as a Hue bridge.", HueWeb.Refuse(null, null));
    }

    [Fact]
    public async Task Pairing_needs_the_button_and_takes_a_replaced_bridge()
    {
        gear.Web[$"{Host}/api"] = """[{"error":{"type":101,"description":"link button not pressed"}}]""";
        hue.Bridge = "001788fffe999999";
        var refused = await Assert.ThrowsAsync<GearException>(() => lights.Pair(hue, TestContext.Current.CancellationToken));
        Assert.Equal("Hue bridge pairing is required. Press the bridge link button and try again.", refused.Message);
        gear.Web[$"{Host}/api"] = """[{"success":{"username":"new-key"}}]""";
        Assert.Equal(("new-key", BridgeId), await lights.Pair(hue, TestContext.Current.CancellationToken));
        Assert.Equal("""{"devicetype":"relay#smart-light-control"}""", gear.Told.Last().Body);
    }

    [Fact]
    public async Task Govee_lights_come_from_its_cloud()
    {
        var found = await lights.List(govee, stop: TestContext.Current.CancellationToken);
        Assert.Equal([("AA:BB|H619A", "Bar Strip", false), ("9|BaseGroup", "All Bars", true)], found.Select(l => (l.Id, l.Name, l.IsGroup)));
        Assert.Equal([new("7", "Sunset"), new LightScene("3", "Aurora")], found[0].Scenes);
        govee.Lights = found;
        connections.Put(LightProfile.Kind, govee);
        const string Strip = "AA:BB|H619A";
        Assert.Null(await Do(govee, Strip, "toggle"));
        Assert.Null(await Do(govee, Strip, "setBrightness", level: 0));
        Assert.Null(await Do(govee, Strip, "setColor", color: "3366CC"));
        Assert.Null(await Do(govee, Strip, "setColorTemperature", kelvin: 4200));
        Assert.Null(await Do(govee, Strip, "activateScene", scene: "sunset"));
        var sent = gear.Told.Where(t => t.Url.EndsWith("control")).Select(t => JsonNode.Parse(t.Body)!["payload"]!).ToList();
        Assert.All(sent, p => Assert.Equal(("H619A", "AA:BB"), ((string)p["sku"]!, (string)p["device"]!)));
        Assert.Equal(["""{"type":"devices.capabilities.on_off","instance":"powerSwitch","value":0}""", """{"type":"devices.capabilities.range","instance":"brightness","value":1}""",
            """{"type":"devices.capabilities.color_setting","instance":"colorRgb","value":3368652}""", """{"type":"devices.capabilities.color_setting","instance":"colorTemperatureK","value":4200}""",
            """{"type":"devices.capabilities.dynamic_scene","instance":"lightScene","value":{"id":7,"paramId":0}}"""], sent.Select(p => p["capability"]!.ToJsonString()));
        Assert.All(gear.Asked, a => Assert.Equal("govee-key", a.Password));
        Assert.StartsWith("'nope' is a scene name, but Govee requires a numeric ID", await Do(govee, Strip, "activateScene", scene: "nope"));

        gear.Web[Cloud + "device/control"] = """{"code":400,"msg":"device offline"}""";
        Assert.Equal("Govee error 400: device offline", await Do(govee, Strip, "turnOn"));
        gear.Web[Cloud + "device/control"] = 429;
        Assert.Equal("The provider asked Relay to slow down. Please try again in a moment.", await Do(govee, Strip, "turnOn"));
        gear.Web[Cloud + "device/control"] = 401;
        Assert.Equal("The Govee API key is invalid or has expired.", await Do(govee, Strip, "turnOn"));
    }

    [Fact]
    public async Task Toggle_goes_by_what_was_last_sent_when_a_light_does_not_say()
    {
        gear.Web[Cloud + "device/state"] = 500;
        for (int i = 0; i < 3; i++) Assert.Null(await Do(govee, "9|BaseGroup", "toggle"));
        Assert.Equal([1, 0, 1], gear.Told.Where(t => t.Url.EndsWith("control")).Select(t => (int)JsonNode.Parse(t.Body)!["payload"]!["capability"]!["value"]!));
    }

    [Fact]
    public async Task A_flash_ends_with_the_light_on()
    {
        Assert.Null(await Do(hue, "l1", "flash", flashes: 2));
        Assert.Equal([true, false, true, false, true], gear.Told.Select(t => (bool)JsonNode.Parse(t.Body)!["on"]!["on"]!));
    }

    [Fact]
    public async Task Of_levels_that_wait_only_the_newest_is_sent()
    {
        Assert.Null(await Do(hue, "l1", "turnOn"));
        var slow = new TaskCompletionSource<object>();
        gear.Web[$"{Host}/clip/v2/resource/light/l1"] = slow.Task;
        var sent = new[] { 10, 20, 30, 40 }.Select(level => Do(hue, "l1", "setBrightness", level: level)).ToList();
        slow.SetResult("""{"data":[{"id":"l1","on":{"on":true},"dimming":{"brightness":1}}]}""");
        Assert.All(await Task.WhenAll(sent), Assert.Null);
        Assert.Equal([10, 40], gear.Told.Skip(1).Select(t => (int)JsonNode.Parse(t.Body)!["dimming"]!["brightness"]!));
    }

    [Fact]
    public void Linked_values_take_the_place_of_the_settings_where_that_is_on()
    {
        JsonObject Node(string kind, params (string, JsonNode)[] more)
        {
            var node = LightAction.Create();
            node["action"]!["kind"] = kind;
            foreach (var (key, value) in more) node[key] = value;
            return node;
        }
        Assert.Equal(55, LightAction.From(LightAction.WithInput(Node("setBrightness"), " 55 ")).Brightness);
        Assert.Null(LightAction.From(LightAction.WithInput(Node("setBrightness", ("brightnessInputOverridesConfig", false)), "55")).Brightness);
        Assert.Equal("#3366CC", LightAction.From(LightAction.WithInput(Node("setColor"), "#3366cc")).Color!.Hex);
        Assert.Equal(["turnOff", "turnOn", "toggle", "flash"], new[] { ("turnOn", "Off"), ("toggle", "1"), ("toggle", "hello"), ("flash", "off") }.Select(t => LightAction.From(LightAction.WithInput(Node(t.Item1), t.Item2)).Kind));
        Assert.Equal(["old"], LightAction.LightsOf(new() { ["deviceID"] = "old" }));
    }

    [Fact]
    public void Its_outputs_run_what_comes_next()
    {
        foreach (var (failure, isSandboxed, expected) in new (string?, bool, string[])[] { (null, false, ["/ok", "/state"]), ("No.", false, ["/failed"]), (null, true, []) })
        {
            var bench = new AutomationBench();
            string go = bench.Add("moduleGroup.manualTrigger"), light = bench.Add(LightAction.Key, ("profileID", "p"), ("deviceIDs", new JsonArray("l1")));
            bench.Link(go, light);
            foreach (var (outcome, address) in new[] { ("success", "/ok"), ("failure", "/failed"), ("currentState", "/state") })
                bench.Link(light, bench.Add("action.oscSend", ("address", address)), Ports.Light(light, outcome));
            bench.Runtime.Equipment = new OneLight(failure);
            bench.Sandbox.SetOn(isSandboxed);
            bench.Fire(go);
            Assert.Equal(expected, bench.Gear.Sent.Select(s => s.Split(' ').First(w => w.StartsWith('/'))));
            if (isSandboxed) Assert.Equal(2, bench.Sandbox.Entries.Count(e => e.Title == "OSC Send"));
        }
    }

    private sealed class OneLight(string? failure) : IAutomationGear
    {
        public string Describe(string key, JsonObject settings) => "Turn On (1 light)";
        public Task<(string? Failure, string Detail)> Send(string key, JsonObject settings, string source = "Automation") => Task.FromResult((failure, "Stage turned on."));
    }
}
