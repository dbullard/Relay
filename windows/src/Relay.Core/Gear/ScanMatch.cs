namespace Relay.Core.Gear;

/// <summary>How something a scan found relates to the saved devices: a saved one, one that has another address now, or new.</summary>
public sealed record ScanMatch(DeviceProfile? Device, string? OldHost)
{
    public bool IsNew => Device is null;
    public bool HasMoved => OldHost is not null;
    public bool IsAdded => Device is not null && OldHost is null;

    public static ScanMatch Of(FoundDevice found, IEnumerable<DeviceProfile> devices)
    {
        var alike = devices.Where(d => d.Kind == found.Kind).ToList();
        string host = found.Endpoint.Host;
        if (found is { Kind: DeviceProfile.Shure, Identity: { } id } && alike.FirstOrDefault(d => Json.SameId(d.Json.Str("shureDiscoveryCID"), id)) is { } same)
            return new(same, Same(same.Endpoint.Host, host) ? null : same.Endpoint.Host);
        if (alike.FirstOrDefault(d => Same(d.Endpoint.Host, host)) is { } there) return new(there, null);
        // A name only says which one it is when no other has it.
        if (found.ReportedName is { } name && found.Kind is DeviceProfile.Shure or DeviceProfile.Klang
            && alike.Where(d => Same(found.Kind == DeviceProfile.Shure ? d.Json.Str("shureDeviceIDName") : d.Name, name)).ToList() is [var named])
            return new(named, named.Endpoint.Host);
        return new(null, null);
    }

    /// <summary>Saves what a scan found: a new device, or the new address of one that moved. Null when there was nothing to save.</summary>
    public static DeviceProfile? Save(FoundDevice found, Connections connections)
    {
        var match = Of(found, connections.Devices);
        if (match.IsAdded) return null;
        var device = match.Device ?? found.ToProfile();
        if (match.OldHost is { } old)
        {
            device.Endpoint = device.Endpoint with { Host = found.Endpoint.Host };
            if (found.Kind == DeviceProfile.Shure)
            {
                if (found.Identity is { } id) device.Json["shureDiscoveryCID"] = id;
                string? session = found.Extra.Str("shureSdtHost");
                if (session is not null || device.Json.Str("shureSdtHost") == old) device.Json["shureSdtHost"] = session ?? found.Endpoint.Host;
                if (found.Extra.Int("shureSdtPort") is { } port) device.Json["shureSdtPort"] = port;
                if (device.Json.Str("psmSessionHost") == old) device.Json["psmSessionHost"] = session ?? found.Endpoint.Host;
            }
        }
        connections.Put("devices", device);
        return device;
    }

    /// <summary>Notes who the devices that were already saved are, so a later scan still knows them at another address.</summary>
    public static void Learn(IEnumerable<FoundDevice> found, Connections connections)
    {
        foreach (var one in found.Where(f => f.Kind == DeviceProfile.Shure))
        {
            if (Of(one, connections.Devices) is not { IsAdded: true, Device: { } device }) continue;
            bool learned = false;
            if (one.Identity is { } id && string.IsNullOrEmpty(device.Json.Str("shureDiscoveryCID"))) (device.Json["shureDiscoveryCID"], learned) = (id, true);
            if (one.ReportedName is { } name && string.IsNullOrWhiteSpace(device.Json.Str("shureDeviceIDName"))) (device.Json["shureDeviceIDName"], learned) = (name, true);
            if (learned) connections.Put("devices", device);
        }
    }

    private static bool Same(string? a, string? b) => a is not null && b is not null && string.Equals(a.Trim(), b.Trim(), StringComparison.OrdinalIgnoreCase);
}
