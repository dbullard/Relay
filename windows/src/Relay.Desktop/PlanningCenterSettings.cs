using System.Diagnostics;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Input.Platform;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>Settings › Planning Center: the sign-in, and the person's own app registration it uses.</summary>
public sealed class PlanningCenterSettings : UserControl
{
    private const string Applications = "https://api.planningcenteronline.com/oauth/applications",
        Guide = "https://github.com/dbullard/Relay/blob/main/docs/INTEGRATIONS.md";

    private readonly PlanningCenter planning;
    private readonly Action close;
    private readonly TextBox clientId;
    private string? error, saved;

    public PlanningCenterSettings(PlanningCenter planning, Action close)
    {
        (this.planning, this.close, Width, MaxHeight, Focusable) = (planning, close, 560, 720, true);
        clientId = Ui.Field("Client ID (Application ID)", planning.ClientId, _ => { }, "Client ID (Application ID)");
        clientId.LostFocus += (_, _) => Commit();
        clientId.KeyDown += (_, e) =>
        {
            if (e.Key != Key.Enter) return;
            e.Handled = true;
            Commit();
        };
        Refresh();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        planning.Changed += Refresh;
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        planning.Changed -= Refresh;
        if (planning.IsSigningIn) planning.CancelSignIn();
        base.OnDetachedFromVisualTree(e);
    }

    private void Commit()
    {
        string typed = clientId.Text?.Trim() ?? "";
        if (typed == planning.ClientId) return;
        (saved, error) = (typed.Length > 0 ? "Saved" : "Removed", null);
        planning.SetClientId(typed);
    }

    private async void Connect()
    {
        Commit();
        error = null;
        try
        {
            // The browser is in front by now.
            if (await planning.SignIn() && TopLevel.GetTopLevel(this) is Window window) window.Activate();
        }
        catch (PcoException e) { error = e.Message; }
        Refresh();
    }

    private static Button Link(string text, Action action)
    {
        var link = Ui.Button(Ui.Text(text, 12, 600, Ui.Accent), action);
        link.Padding = new(2);
        return link;
    }

    private void Open(string address)
    {
        try { Process.Start(new ProcessStartInfo(address) { UseShellExecute = true }); }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or PlatformNotSupportedException)
        {
            error = $"Relay couldn't open the browser. The address is {address}";
            Refresh();
        }
    }

    private static StackPanel StatusRow(bool on, string text)
    {
        var dot = new Ellipse { Width = 10, Height = 10, Fill = on ? Brushes.LimeGreen : Ui.Red, VerticalAlignment = VerticalAlignment.Center };
        return Ui.Row(10, dot, Ui.Text(text, 13, 400, on ? Ui.Primary : Ui.Secondary));
    }

    private void Refresh()
    {
        bool typing = clientId.IsKeyboardFocusWithin;
        (clientId.Parent as Panel)?.Children.Remove(clientId);

        var help = Ui.Glyph(Icons.Help, "How to connect Planning Center", () => { }, size: 15);
        var steps = Ui.Column(10, Ui.Text("Connect Planning Center", 13, 600),
            Ui.Wrapped("Sign in through the browser and approve access. Relay stores the token locally.", 12, Ui.Primary),
            Ui.Wrapped("1. Click “Connect to Planning Center…”\n2. Complete the browser sign‑in and approval.\n3. Return to Relay; status should show connected.", 11));
        steps.MaxWidth = 300;
        help.Flyout = new Flyout { Content = steps, Placement = PlacementMode.Bottom };

        bool connected = planning.IsSignedIn;
        var body = Ui.Column(16, StatusRow(connected, !connected ? "Not connected"
            : planning.AccountName is { Length: > 0 } name ? $"Connected as {name}" : "Connected to Planning Center"));
        if (connected) body.Children.Add(Left(Ui.Button(Ui.Text("Disconnect from Planning Center", 13, 500, Ui.Red), planning.SignOut, null, 7, Ui.Fill)));
        else if (planning.IsSigningIn)
        {
            body.Children.Add(Left(Ui.Row(10, new ProgressBar { IsIndeterminate = true, Width = 90, MinWidth = 0, VerticalAlignment = VerticalAlignment.Center },
                Ui.Text("Waiting for the browser…", 13, 400, Ui.Secondary), Ui.Plain("Cancel", planning.CancelSignIn))));
        }
        else
        {
            var connect = Ui.Prominent("Connect to Planning Center…", Connect);
            connect.IsEnabled = planning.HasClientId;
            body.Children.Add(Left(connect));
            if (!planning.HasClientId)
                body.Children.Add(Ui.Wrapped("Relay uses your own Planning Center app to sign in. Add its client ID under App Registration below, then connect."));
        }
        if (error is not null) body.Children.Add(Ui.Wrapped(error, 12, Ui.Red));
        body.Children.Add(Ui.Wrapped("This dashboard uses OAuth to connect to your Planning Center account. The connection state is stored locally on this PC. The Connect button opens your browser, lets you sign in, and then securely stores the access token."));

        var uri = new SelectableTextBlock { Text = PcoAuth.RedirectUri, FontSize = 13, Foreground = Ui.Primary, VerticalAlignment = VerticalAlignment.Center };
        var copy = Link("Copy", () => _ = TopLevel.GetTopLevel(this)?.Clipboard?.SetTextAsync(PcoAuth.RedirectUri));
        body.Children.Add(Ui.Card("App Registration",
            Ui.Wrapped("Relay can't include shared keys for this service, so it uses your own app registration. These values stay on this device.", 11),
            StatusRow(planning.HasClientId, planning.HasClientId ? "Configured" : "Not configured"),
            clientId,
            Ui.Column(4, Ui.Text("Redirect URI to register on your Planning Center app", 11, 400, Ui.Secondary), Ui.Row(8, uri, copy)),
            Ui.Row(12, Link("Open Planning Center applications", () => Open(Applications)), Link("Setup guide", () => Open(Guide))),
            saved is not null ? Ui.Text(saved, 11, 400, Brushes.LimeGreen)
                : Ui.Wrapped("Changes save when you press Return or leave a field. Clearing a field removes the saved value.", 11)));

        var top = Ui.Split(Ui.Row(8, Ui.Text("Planning Center", 17, 700), help), Ui.Plain("Done", () => { Commit(); close(); }));
        top.Margin = new(0, 0, 0, 16);
        DockPanel.SetDock(top, Dock.Top);
        Content = new Border
        {
            Padding = new(24), CornerRadius = new(14), Background = Ui.Solid, BorderBrush = Ui.Hairline, BorderThickness = new(1),
            Child = new DockPanel { Children = { top, new ScrollViewer { Content = body } } },
        };
        if (typing) clientId.Focus();
    }

    private static T Left<T>(T control) where T : Control
    {
        control.HorizontalAlignment = HorizontalAlignment.Left;
        return control;
    }
}
