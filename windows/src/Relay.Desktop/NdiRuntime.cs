using System.Runtime.InteropServices;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>
/// The NDI runtime that NDI's own installer puts on a PC. Its license doesn't let Relay include it, so it's found
/// and loaded while Relay runs. The declarations follow NDI's MIT-licensed headers in ThirdParty/NDI/include.
/// </summary>
public sealed unsafe class NdiRuntime : INdi
{
    /// <summary>NDI's own address for the runtime installer, from its headers.</summary>
    public const string Installer = "http://ndi.link/NDIRedistV6";
    private const string Folder = "NDI_RUNTIME_DIR_V6";
    private const int BgraWhenTransparent = 0, FullSize = 100, FrameVideo = 1, FrameError = 4;
    private const uint Bgra = 'B' | 'G' << 8 | 'R' << 16 | (uint)'A' << 24, Bgrx = 'B' | 'G' << 8 | 'R' << 16 | (uint)'X' << 24;

    [StructLayout(LayoutKind.Sequential)]
    private struct Source
    {
        public byte* Name, Url;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct FindSettings
    {
        public byte ShowLocal;
        public byte* Groups, ExtraIps;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ReceiveSettings
    {
        public Source Source;
        public int ColorFormat, Bandwidth;
        public byte AllowFields;
        public byte* Name;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct VideoFrame
    {
        public int Width, Height;
        public uint FourCC;
        public int RateN, RateD;
        public float Aspect;
        public int Format;
        public long Timecode;
        public byte* Data;
        public int Stride;
        public byte* Metadata;
        public long Timestamp;
    }

    private readonly delegate* unmanaged[Cdecl]<FindSettings*, nint> findCreate;
    private readonly delegate* unmanaged[Cdecl]<nint, uint*, Source*> findSources;
    private readonly delegate* unmanaged[Cdecl]<nint, uint, byte> findWait;
    private readonly delegate* unmanaged[Cdecl]<ReceiveSettings*, nint> receiveCreate;
    private readonly delegate* unmanaged[Cdecl]<nint, void> receiveDestroy;
    private readonly delegate* unmanaged[Cdecl]<nint, VideoFrame*, void*, void*, uint, int> capture;
    private readonly delegate* unmanaged[Cdecl]<nint, VideoFrame*, void> freeVideo;
    private readonly delegate* unmanaged[Cdecl]<nint, int> connections;
    private readonly Lock finding = new();
    private nint finder;

    public string? Problem { get; }

    /// <summary>Loaded when a tile or its settings first need it.</summary>
    public static INdi Lazily() => new Later();

    private sealed class Later : INdi
    {
        private readonly Lazy<NdiRuntime> runtime = new(() => new());
        public string? Problem => runtime.Value.Problem;
        public IReadOnlyList<NdiSource> Find() => runtime.Value.Find();
        public INdiReceiver? Open(string name, string? url) => runtime.Value.Open(name, url);
    }

    private NdiRuntime()
    {
        string file = OperatingSystem.IsWindows() ? "Processing.NDI.Lib.x64.dll" : OperatingSystem.IsMacOS() ? "libndi.dylib" : "libndi.so.6";
        // Only from where the installer says it is. A bare name could load a stranger's file from the current folder.
        string? folder = Environment.GetEnvironmentVariable(Folder);
        if (string.IsNullOrWhiteSpace(folder) || !Path.IsPathFullyQualified(folder) || !NativeLibrary.TryLoad(Path.Combine(folder, file), out nint library))
        {
            Problem = "The NDI runtime isn’t installed on this PC.";
            return;
        }
        try
        {
            findCreate = (delegate* unmanaged[Cdecl]<FindSettings*, nint>)NativeLibrary.GetExport(library, "NDIlib_find_create_v2");
            findSources = (delegate* unmanaged[Cdecl]<nint, uint*, Source*>)NativeLibrary.GetExport(library, "NDIlib_find_get_current_sources");
            findWait = (delegate* unmanaged[Cdecl]<nint, uint, byte>)NativeLibrary.GetExport(library, "NDIlib_find_wait_for_sources");
            receiveCreate = (delegate* unmanaged[Cdecl]<ReceiveSettings*, nint>)NativeLibrary.GetExport(library, "NDIlib_recv_create_v3");
            receiveDestroy = (delegate* unmanaged[Cdecl]<nint, void>)NativeLibrary.GetExport(library, "NDIlib_recv_destroy");
            capture = (delegate* unmanaged[Cdecl]<nint, VideoFrame*, void*, void*, uint, int>)NativeLibrary.GetExport(library, "NDIlib_recv_capture_v3");
            freeVideo = (delegate* unmanaged[Cdecl]<nint, VideoFrame*, void>)NativeLibrary.GetExport(library, "NDIlib_recv_free_video_v2");
            connections = (delegate* unmanaged[Cdecl]<nint, int>)NativeLibrary.GetExport(library, "NDIlib_recv_get_no_connections");
            if (((delegate* unmanaged[Cdecl]<byte>)NativeLibrary.GetExport(library, "NDIlib_initialize"))() == 0) Problem = "NDI can’t run on this PC’s processor.";
        }
        catch (EntryPointNotFoundException) { Problem = "The NDI runtime on this PC is too old for Relay."; }
    }

    public IReadOnlyList<NdiSource> Find()
    {
        if (Problem is not null) return [];
        lock (finding)
        {
            if (finder == 0)
            {
                var settings = new FindSettings { ShowLocal = 1 };
                finder = findCreate(&settings);
                if (finder == 0) return [];
            }
            var found = Current();
            if (found.Count > 0) return found;
            // The first answers take a moment.
            findWait(finder, 1500);
            return Current();
        }
    }

    private List<NdiSource> Current()
    {
        uint count = 0;
        var sources = findSources(finder, &count);
        var list = new List<NdiSource>();
        for (int i = 0; sources is not null && i < count; i++)
            if (Marshal.PtrToStringUTF8((nint)sources[i].Name) is { Length: > 0 } name) list.Add(new(name, Marshal.PtrToStringUTF8((nint)sources[i].Url)));
        return list;
    }

    public INdiReceiver? Open(string name, string? url)
    {
        if (Problem is not null) return null;
        nint source = Marshal.StringToCoTaskMemUTF8(name), address = string.IsNullOrEmpty(url) ? 0 : Marshal.StringToCoTaskMemUTF8(url), relay = Marshal.StringToCoTaskMemUTF8("Relay");
        try
        {
            var settings = new ReceiveSettings
            {
                Source = new() { Name = (byte*)source, Url = (byte*)address }, ColorFormat = BgraWhenTransparent, Bandwidth = FullSize, Name = (byte*)relay,
            };
            nint receiver = receiveCreate(&settings);
            return receiver == 0 ? null : new Receiver(this, receiver);
        }
        finally
        {
            Marshal.FreeCoTaskMem(source);
            Marshal.FreeCoTaskMem(address);
            Marshal.FreeCoTaskMem(relay);
        }
    }

    private sealed class Receiver(NdiRuntime ndi, nint receiver) : INdiReceiver
    {
        public int Connections => ndi.connections(receiver);

        public NdiRead Read(NdiFrameHandler handler)
        {
            VideoFrame frame = default;
            int kind = ndi.capture(receiver, &frame, null, null, 1000);
            if (kind == FrameError) return NdiRead.Lost;
            if (kind != FrameVideo) return NdiRead.Nothing;
            try
            {
                int stride = frame.Stride > 0 ? frame.Stride : frame.Width * 4;
                if (frame.Data is not null && frame.Width > 0 && frame.Height > 0 && stride >= frame.Width * 4 && frame.FourCC is Bgra or Bgrx)
                    handler(new(frame.Width, frame.Height, frame.RateD == 0 ? 0 : (double)frame.RateN / frame.RateD, stride, new(frame.Data, checked(stride * frame.Height))));
                return NdiRead.Frame;
            }
            finally { ndi.freeVideo(receiver, &frame); }
        }

        public void Dispose() => ndi.receiveDestroy(receiver);
    }
}
