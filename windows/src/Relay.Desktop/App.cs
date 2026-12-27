using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Media;
using Avalonia.Markup.Xaml.Styling;
using Avalonia.Styling;
using Avalonia.Themes.Fluent;
using Avalonia.Threading;

namespace Relay.Desktop;

public sealed class App : Application
{
    public override void Initialize()
    {
        Looks.Renew();
        RequestedThemeVariant = ThemeVariant.Dark;
        ActualThemeVariantChanged += (_, _) => Ui.Show(ActualThemeVariant == ThemeVariant.Light);
        var fluent = new FluentTheme { DensityStyle = DensityStyle.Compact };
        fluent.Palettes[ThemeVariant.Dark] = new ColorPaletteResources { Accent = Ui.AccentColor, RegionColor = Look.DarkPanel };
        fluent.Palettes[ThemeVariant.Light] = new ColorPaletteResources { Accent = Ui.AccentColor, RegionColor = Look.LightPanel };
        Styles.Add(fluent);
        var colorPicker = new Uri("avares://Avalonia.Controls.ColorPicker/Themes/Fluent/Fluent.xaml");
        Styles.Add(new StyleInclude(colorPicker) { Source = colorPicker });
        foreach (var (theme, ink) in new[] { (ThemeVariant.Dark, Colors.White), (ThemeVariant.Light, Colors.Black) })
        {
            var fields = new ResourceDictionary();
            foreach (string state in new[] { "", "PointerOver", "Focused" }) fields[$"TextControlBackground{state}"] = new SolidColorBrush(ink, 0.06).ToImmutable();
            Resources.ThemeDictionaries[theme] = fields;
        }
        Ui.AddStyles(Styles);
    }

    /// <summary>Settings › General › Appearance. "system" follows Windows.</summary>
    public void Show(string? appearance) =>
        RequestedThemeVariant = appearance switch { "light" => ThemeVariant.Light, "dark" => ThemeVariant.Dark, _ => ThemeVariant.Default };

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
            Show(settings.Appearance);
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
