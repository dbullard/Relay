using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>Where people's photos are, in Settings › General.</summary>
public sealed class PhotosFolderCard : UserControl
{
    public PhotosFolderCard(AppSettings settings, Func<string, Task<string?>> chooseFolder, Action changed)
    {
        Show();

        void Save(string? folder)
        {
            settings.PersonImagesFolder = folder;
            settings.Save();
            changed();
            Show();
        }

        async void Choose()
        {
            if (await chooseFolder("Person Images Folder") is { } folder) Save(folder);
        }

        void Show()
        {
            string? folder = settings.PersonImagesFolder;
            bool gone = !string.IsNullOrEmpty(folder) && !Directory.Exists(folder);
            var path = Ui.Text(string.IsNullOrEmpty(folder) ? "No folder selected" : folder, 13, 400, string.IsNullOrEmpty(folder) ? Ui.Secondary : Ui.Primary);
            path.TextTrimming = TextTrimming.CharacterEllipsis;
            var buttons = Ui.Row(8, Ui.Plain("Choose Folder…", Choose));
            if (!string.IsNullOrEmpty(folder)) buttons.Children.Add(Ui.Plain("Clear", () => Save(null)));
            Content = Ui.Card("Person Images Folder", path,
                gone ? Ui.Wrapped("That folder can't be found right now.", 12, Ui.Orange) : null, buttons,
                Ui.Wrapped("Person and team tiles match photos to people by file name, such as “Sam Lee.jpg”. PNG and JPEG files work. HEIC files need HEVC Video Extensions from the Microsoft Store.", 11));
        }
    }
}
