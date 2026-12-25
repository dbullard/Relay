namespace Relay.Core.Automation;

public enum SandboxEntryKind
{
    /// <summary>A trigger fired.</summary>
    Trigger,
    /// <summary>Would have been sent.</summary>
    NotSent,
    /// <summary>Stays on this computer, so it really happened: a variable, a notice, a branch taken.</summary>
    Done,
}

/// <summary>One line of the sandbox log.</summary>
public sealed record SandboxEntry(DateTime At, SandboxEntryKind Kind, string Title, string Detail)
{
    public string? Label => Kind switch
    {
        SandboxEntryKind.Trigger => "Fired",
        SandboxEntryKind.NotSent => "Not sent",
        _ => null,
    };
}

/// <summary>
/// Sandbox Mode: automations and Button tiles run as usual, but what they would send is written to a log
/// instead. Never saved, so Relay always starts with it off. Tiles worked by hand, such as a ProPresenter
/// remote, still send, as they do on the Mac. Used from the window's thread only.
/// </summary>
public sealed class AutomationSandbox
{
    public static AutomationSandbox Shared { get; } = new();

    /// <summary>The log keeps this many lines, dropping the oldest.</summary>
    public const int LongestLog = 500;

    private readonly List<SandboxEntry> entries = [];

    public bool IsOn { get; private set; }
    public IReadOnlyList<SandboxEntry> Entries => entries;
    public Func<DateTime> Now { get; set; } = () => DateTime.Now;

    /// <summary>It was turned on or off. Automations waiting in a Delay or Repeater stop here: a real one mustn't end in the sandbox, or the other way round.</summary>
    public event Action<bool>? Switched;
    public event Action? LogChanged;

    /// <summary>Turning it on starts a new log.</summary>
    public void SetOn(bool on)
    {
        if (IsOn == on) return;
        if (on) entries.Clear();
        IsOn = on;
        Switched?.Invoke(on);
        LogChanged?.Invoke();
    }

    public void Log(SandboxEntryKind kind, string title, string detail = "")
    {
        entries.Add(new(Now(), kind, title, detail));
        if (entries.Count > LongestLog) entries.RemoveRange(0, entries.Count - LongestLog);
        LogChanged?.Invoke();
    }

    public void ClearLog()
    {
        entries.Clear();
        LogChanged?.Invoke();
    }

    /// <summary>The log as text, to paste into a message.</summary>
    public string LogText => string.Join('\n', entries.Select(e =>
    {
        string what = e.Label is { } label ? $"{label} {e.Title}" : e.Title;
        return e.Detail.Length == 0 ? $"{e.At:T}  {what}" : $"{e.At:T}  {what}: {e.Detail}";
    }));
}
