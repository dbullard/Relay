using System.Security.Cryptography;
using System.Text;
using Org.BouncyCastle.Crypto.Parameters;
using Org.BouncyCastle.Security;

namespace Relay.Core;

/// <summary>
/// The keys two linked computers share, and the signature on what they send. The same as
/// LANPairingKeyAgreement and LANRequestSigner on the Mac: change both together.
/// </summary>
public sealed class LinkKey
{
    private readonly X25519PrivateKeyParameters key;
    public string PublicKey { get; }

    public LinkKey(byte[]? raw = null)
    {
        key = raw is null ? new X25519PrivateKeyParameters(new SecureRandom()) : new X25519PrivateKeyParameters(raw);
        PublicKey = Convert.ToBase64String(key.GeneratePublicKey().GetEncoded());
    }

    /// <summary>The secret both sides end up with, or null when the other computer's key isn't one.</summary>
    public byte[]? Secret(string? otherPublicKey, string requestId)
    {
        try
        {
            byte[] other = Convert.FromBase64String(otherPublicKey ?? "");
            if (other.Length != X25519PublicKeyParameters.KeySize) return null;
            byte[] shared = new byte[X25519PrivateKeyParameters.SecretSize];
            key.GenerateSecret(new X25519PublicKeyParameters(other), shared);
            return HKDF.DeriveKey(HashAlgorithmName.SHA256, shared, 32, Encoding.UTF8.GetBytes(requestId), "relay-lan-pairing-v1"u8.ToArray());
        }
        catch (Exception e) when (e is FormatException or InvalidOperationException or ArgumentException) { return null; }
    }
}

public static class LinkSignature
{
    public const int MaxClockSkewSeconds = 60;

    /// <summary>The 8 digits both people compare before approving: "1234 5678".</summary>
    public static string Code(string joinerPublicKey, string hostPublicKey, byte[] secret)
    {
        byte[] mac = HMACSHA256.HashData(secret, Encoding.UTF8.GetBytes($"relay-lan-sas-v1|{joinerPublicKey}\0{hostPublicKey}"));
        uint value = System.Buffers.Binary.BinaryPrimitives.ReadUInt32BigEndian(mac) % 100_000_000;
        string digits = value.ToString("D8", System.Globalization.CultureInfo.InvariantCulture);
        return $"{digits[..4]} {digits[4..]}";
    }

    public static string Sign(byte[] secret, string method, string target, long timestamp, string nonce, ReadOnlySpan<byte> body) =>
        Convert.ToBase64String(HMACSHA256.HashData(secret, Canonical(method, target, timestamp, nonce, body)));

    public static bool Verify(byte[] secret, string signature, string method, string target, long timestamp, string nonce, ReadOnlySpan<byte> body, DateTimeOffset now)
    {
        // Not Math.Abs of the difference: a timestamp near the end of the range would overflow.
        long seconds = now.ToUnixTimeSeconds();
        if (timestamp < seconds - MaxClockSkewSeconds || timestamp > seconds + MaxClockSkewSeconds) return false;
        byte[] given = new byte[HMACSHA256.HashSizeInBytes];
        return Convert.TryFromBase64String(signature, given, out int length) && length == given.Length
            && CryptographicOperations.FixedTimeEquals(given, HMACSHA256.HashData(secret, Canonical(method, target, timestamp, nonce, body)));
    }

    private static byte[] Canonical(string method, string target, long timestamp, string nonce, ReadOnlySpan<byte> body) =>
        Encoding.UTF8.GetBytes(string.Create(System.Globalization.CultureInfo.InvariantCulture,
            $"{method.ToUpperInvariant()}\n{target}\n{timestamp}\n{nonce}\n{Convert.ToHexStringLower(SHA256.HashData(body))}"));
}
