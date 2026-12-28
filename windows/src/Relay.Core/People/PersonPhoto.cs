using System.Globalization;
using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>Which photo goes behind a Person tile.</summary>
public sealed record PersonPhoto(string? Chosen, string? SharedId, string Name, bool FromFolder, string? PlanningCenterUrl)
{
    private static readonly string[] Types = ["png", "jpg", "jpeg", "heic"];

    public static PersonPhoto? From(ModuleModel module, TabModel tab)
    {
        var p = module.Settings;
        if (p.Bool("showPhotoBackground") == false) return null;
        string name = PersonCard.From(module, tab).FullName, source = p.Str("photoSource") ?? "localFolder";
        string? url = null;
        if (source != "localFolder")
        {
            if (p.Str("source") != "pcoTeam") url = p.Str("pcoPersonPhotoURL")?.Trim() is { Length: > 0 } linked ? linked : null;
            url ??= Scheduled(tab, name, p.Str("pcoPositionName"));
            // A picture Planning Center made of someone's initials isn't a photo.
            if (url?.Contains("/uploads/initials/", StringComparison.OrdinalIgnoreCase) == true) url = null;
        }
        return new(Text(p, "backgroundImageName"), Text(p, "relayBackgroundImageHash"), name, source != "planningCenter", url);

        static string? Text(JsonObject json, string key) => json.Str(key) is { Length: > 0 } text ? text : null;
    }

    private static string? Scheduled(TabModel tab, string name, string? position)
    {
        if (name.Length == 0) return null;
        var matches = TeamMember.From(tab).Where(m => m.Photo is not null && string.Equals(m.Person, name, StringComparison.OrdinalIgnoreCase)).ToList();
        return (matches.FirstOrDefault(m => string.Equals(m.Position, position?.Trim(), StringComparison.OrdinalIgnoreCase)) ?? matches.FirstOrDefault())?.Photo;
    }

    /// <summary>The last part of a path from a Mac or a PC.</summary>
    public static string FileName(string path) => path[(path.LastIndexOfAny(['/', '\\']) + 1)..];

    /// <summary>The names to ask the computer that shares the tab for, when there's no photo here. None when the chosen photo has an id.</summary>
    public IReadOnlyList<string> NamesOnHost()
    {
        if (SharedId is not null) return [];
        if (Chosen is not null) return FileName(Chosen) is { Length: > 0 } file ? [file] : [];
        if (!FromFolder || Name.Length == 0) return [];
        string titled = string.Join(' ', Name.Split(' ').Select(w => w.Length == 0 ? w : char.ToUpper(w[0], CultureInfo.InvariantCulture) + w[1..].ToLowerInvariant()));
        return new[] { Name, titled }.Distinct().SelectMany(n => Types.Select(t => $"{n}.{t}")).ToList();
    }
}
