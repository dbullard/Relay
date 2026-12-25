using Avalonia;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml.Styling;
using Avalonia.Styling;
using Avalonia.Themes.Fluent;
using Avalonia.Threading;

namespace Relay.Desktop;

public sealed class App : Application
{
    public override void Initialize()
    {
        // Relay's canvas is always black, so the app stays dark whatever Windows is set to.
        RequestedThemeVariant = ThemeVariant.Dark;
        var fluent = new FluentTheme { DensityStyle = DensityStyle.Compact };
        fluent.Palettes[ThemeVariant.Dark] = new ColorPaletteResources { Accent = Ui.AccentColor, RegionColor = Ui.PanelColor };
        Styles.Add(fluent);
        var colorPicker = new Uri("avares://Avalonia.Controls.ColorPicker/Themes/Fluent/Fluent.xaml");
        Styles.Add(new StyleInclude(colorPicker) { Source = colorPicker });
        foreach (string state in new[] { "", "PointerOver", "Focused" }) Resources[$"TextControlBackground{state}"] = Ui.White(0.06);
        Ui.AddStyles(Styles);
    }

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            Dispatcher.UIThread.UnhandledException += (_, e) =>
            {
                if (!WebPages.IsFromBrowser(e.Exception)) return;
                CrashLog.Write(e.Exception);
                e.Handled = true;
            };
            var settings = AppSettings.Load();
            var window = new MainWindow(settings, new ModuleContext { LinkStore = new(LinkStore.DefaultFolder) });
            window.Opened += (_, _) => window.Modules.Link!.Start();
            // Says goodbye, so the others notice at once.
            desktop.Exit += (_, _) => window.Modules.Link!.Dispose();
            desktop.MainWindow = window;
            string? path = desktop.Args?.FirstOrDefault(File.Exists) ?? (File.Exists(settings.StartupFile) ? settings.StartupFile : null);
            if (path is not null) window.Opened += (_, _) => window.OpenFile(path);
        }
        base.OnFrameworkInitializationCompleted();
    }
}
