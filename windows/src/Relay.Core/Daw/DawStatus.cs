namespace Relay.Core.Daw;

public enum DawLink { Disconnected, Connected, Paused, Stale }

/// <summary>Pro Tools can be ready to record without recording: that starts with Play.</summary>
public enum DawRecording { Off, Armed, On }

public enum DawPhase { Stopped, Playing, Recording }

public static class DawStatus
{
    /// <summary>How the link is, from what came in lately.</summary>
    /// <param name="fresh">The counter or timecode moved a moment ago.</param>
    /// <param name="heard">Either was ever heard.</param>
    /// <param name="stopped">The DAW said so with its lights, or its timecode ended.</param>
    /// <param name="pinging">Whether the DAW still asks for Relay. Null for one that never has.</param>
    public static DawLink Link(bool fresh, bool heard, bool stopped, bool? pinging) => (pinging, fresh) switch
    {
        // While it asks, a quiet counter only means nothing moves.
        (true, false) when stopped => DawLink.Paused,
        (true, _) or (_, true) => DawLink.Connected,
        // Once it stops asking the link is down, even if it said "stopped" before.
        (null, _) when heard && stopped => DawLink.Paused,
        _ => heard ? DawLink.Stale : DawLink.Disconnected,
    };

    /// <summary>What the Record light means.</summary>
    /// <param name="sinceLit">Pro Tools blinks it while armed, so a dark moment doesn't count.</param>
    public static DawRecording Record(bool lit, TimeSpan? sinceLit, bool playing, bool onlyArms) => !onlyArms ? lit ? DawRecording.On : DawRecording.Off
        : lit || sinceLit < TimeSpan.FromSeconds(1) ? playing ? DawRecording.On : DawRecording.Armed : DawRecording.Off;

    /// <summary>What a change of phase counts as for automations, in order.</summary>
    public static IEnumerable<string> Events(DawPhase from, DawPhase to)
    {
        if (from == to) yield break;
        if (from == DawPhase.Recording) yield return "recordStopped";
        if (from == DawPhase.Stopped) yield return "playStarted";
        if (to == DawPhase.Stopped) yield return "stopped";
        if (to == DawPhase.Recording) yield return "recordStarted";
    }
}
