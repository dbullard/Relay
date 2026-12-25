using Avalonia;
using Relay.Core;

namespace Relay.Desktop;

internal static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        AppDomain.CurrentDomain.UnhandledException += (_, e) => CrashLog.Write(e.ExceptionObject as Exception);
        // The browser starts Relay with this address after a Planning Center sign-in; the copy that's waiting takes it.
        if (args is [var callback, ..] && PcoAuth.IsCallback(callback)) return SignInCallback.Send(callback) ? 0 : 1;
        return BuildAvaloniaApp().StartWithClassicDesktopLifetime(args);
    }

    public static AppBuilder BuildAvaloniaApp() =>
        AppBuilder.Configure<App>().UsePlatformDetect().WithInterFont().LogToTrace();
}

internal static class CrashLog
{
    public static void Write(Exception? error)
    {
        try
        {
            Directory.CreateDirectory(AppSettings.Folder);
            File.AppendAllText(Path.Combine(AppSettings.Folder, "crash.log"), $"{DateTime.Now:O}\n{error}\n\n");
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}
