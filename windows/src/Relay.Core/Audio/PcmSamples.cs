using System.Buffers.Binary;

namespace Relay.Core.Audio;

public static class PcmSamples
{
    /// <summary>Takes one channel out of interleaved sound as a device sends it. The answer is how many samples there were.</summary>
    /// <param name="channel">Counted from 0. A device with fewer channels gives its last one.</param>
    public static int Read(ReadOnlySpan<byte> data, int bits, bool isFloat, int channels, int channel, ref float[] samples)
    {
        int size = bits / 8, frame = size * channels;
        if (frame == 0 || isFloat && bits != 32) return 0;
        int count = data.Length / frame;
        if (samples.Length < count) samples = new float[count];
        int at = Math.Min(channel, channels - 1) * size;
        for (int i = 0; i < count; i++, at += frame)
        {
            var sample = data.Slice(at, size);
            samples[i] = bits switch
            {
                32 when isFloat => BinaryPrimitives.ReadSingleLittleEndian(sample),
                32 => BinaryPrimitives.ReadInt32LittleEndian(sample) / 2147483648f,
                24 => (sample[0] << 8 | sample[1] << 16 | sample[2] << 24) / 2147483648f,
                16 => BinaryPrimitives.ReadInt16LittleEndian(sample) / 32768f,
                _ => 0,
            };
        }
        return count;
    }
}
