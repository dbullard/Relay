namespace Relay.Core;

public static class PcoPhoto
{
    /// <summary>
    /// The link to a Planning Center photo this many pixels wide. Its links end in a size, "?g=224x224%23", and the
    /// server gives others too. Any other link stays as it is.
    /// </summary>
    public static Uri Sized(Uri link, int pixels)
    {
        if (!string.Equals(link.Host, "avatars.planningcenteronline.com", StringComparison.OrdinalIgnoreCase)) return link;
        // The "#" of the size isn't always escaped, and then reads as the start of a fragment.
        string[] query = link.Query.TrimStart('?').Split('&');
        int size = Array.FindIndex(query, q => q.StartsWith("g=", StringComparison.Ordinal));
        if (size < 0) return link;
        int side = Math.Clamp(pixels, 32, 1024);
        query[size] = $"g={side}x{side}%23";
        return new(link.GetLeftPart(UriPartial.Path) + "?" + string.Join('&', query));
    }
}
