using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.VisualTree;
using Relay.Core;
using Xunit;

namespace Relay.Tests;

public sealed class PersonLinkTests
{
    private static PcoPerson Person(string id, string first, string last, string? name = null) => new(id, name ?? $"{first} {last}", first, last, null);

    [Fact]
    public void Offers_the_people_the_Mac_would()
    {
        PcoPerson[] found = [Person("1", "Johnny", "Smithers"), Person("2", "John", "Smith"), Person("3", "John", "Smith")];
        var several = PersonLink.Match("John", "Smith", found);
        Assert.Equal((false, "2,3,1"), (several.IsSuggestion, string.Join(',', several.People.Select(p => p.Id))));
        Assert.True(PersonLink.Match("jose", "garcia", [Person("1", "José", "García"), Person("2", "Jose", "Garcias")]) is { IsSuggestion: true, People: [{ Id: "1" }] });
        Assert.True(PersonLink.Match("Jose", "Garcia", [Person("2", "", "", "Jose Garcia")]).IsSuggestion);
        Assert.False(PersonLink.Match("Jon", "Smith", [Person("1", "Jonathan", "Smith")]).IsSuggestion);
        Assert.Empty(PersonLink.Match("Jon", "Smith", []).People);
    }

    [Theory]
    [InlineData("Jordan Lee", "jordan", "lee", true)]
    [InlineData("Jonathan Smith", "Jon", "Smith", true)]
    [InlineData("Anna van der Berg", "Ann", "van der Berg", true)]
    [InlineData("Jonathan Smith", "Jon", "Smyth", false)]
    [InlineData("Jordan Lee", "Sam", "Patel", false)]
    [InlineData("Jordan Lee", "", "", false)]
    public void A_link_goes_when_the_name_is_someone_elses(string linked, string first, string last, bool fits) =>
        Assert.Equal(fits, PersonLink.StillFits(linked, first, last));

    [Fact]
    public void Only_real_photos_count()
    {
        Assert.Null(PcoPerson.RealPhoto("https://avatars.planningcenteronline.com/uploads/initials/AB.png"));
        Assert.Null(PcoPerson.RealPhoto("https://people.planningcenteronline.com/static/no_photo_thumbnail_gray.svg"));
        Assert.Null(PcoPerson.RealPhoto(null));
        Assert.Equal("https://a.example/1.jpg", PcoPerson.RealPhoto("https://a.example/1.jpg"));
    }

    [Fact]
    public void Another_team_forgets_a_position_it_does_not_have()
    {
        var tab = (JsonObject)JsonNode.Parse("""{"pcoTeamPositionsByTeamName":{"Band":["Vocals","Drums"],"Production":["Host"]},"pcoPositionAssignmentCandidates":{"Band||Vocals":["Robin Cruz","Jo Park"]}}""")!;
        JsonObject person = new() { ["name"] = "Sam Lee", ["role"] = "Host", ["initials"] = "SL" };
        PersonPosition.SetSource(tab, person, true);
        Assert.Equal(("pcoTeam", "Band"), (person.Str("source"), person.Str("pcoTeamName")));
        PersonPosition.SetPosition(person, "Vocals");
        Assert.Equal(["Robin Cruz", "Jo Park"], PersonPosition.People(tab, person));
        PersonPosition.SetPerson(tab, person, 1);
        Assert.Equal((1, "Jo Park", ""), (person.Int("pcoAssignmentSlot"), person.Str("name"), person.Str("role")));
        PersonPosition.SetTeam(tab, person, "Production");
        Assert.False(person.ContainsKey("pcoPositionName") || person.ContainsKey("pcoAssignmentSlot"));
        Assert.Equal(["Host"], PersonPosition.Choices(tab, person));
        person["pcoPositionName"] = "Gone";
        Assert.Equal(["Host", "Gone"], PersonPosition.Choices(tab, person));
    }
}

public sealed partial class WindowTests
{
    private JsonObject PersonSettings => Session.SelectedTile!.Modules[0].Settings;

    [AvaloniaFact]
    public async Task Picks_a_Person_tiles_person_from_Planning_Center()
    {
        SignInForTest();
        window.New(1920, 1080);
        PlanTab();
        Session.AddTile(module: ModuleModel.CreatePerson("Sam", "Lee", "Host"));
        await Until(() => Session.Tab!.Json.ContainsKey("pcoTeamPositionsByTeamName"));
        OpenSidebar();
        Click(WithText("PCO team"));
        Assert.Equal("Band", PersonSettings.Str("pcoTeamName"));
        Pick("Position", "Vocals");
        Assert.Equal("Vocals", PersonSettings.Str("pcoPositionName"));
        Assert.True(Shows("Robin Cruz"));
        Snapshot("person-position");
        Pick("Assignment", "Jo Park");
        Assert.Equal((1, "Jo Park"), (PersonSettings.Int("pcoAssignmentSlot"), PersonSettings.Str("name")));
        Pick("Team", "Production");
        // A team with no positions listed keeps the one picked, and offers every filled one.
        Assert.Equal(("Vocals", ""), (PersonSettings.Str("pcoPositionName"), PersonSettings.Str("name")));
        Pick("Position", "Host");
        Assert.True(Shows("Sam Lee"));
        Assert.DoesNotContain(window.GetVisualDescendants().OfType<ComboBox>(), c => Avalonia.Automation.AutomationProperties.GetName(c) == "Assignment");
    }

    [AvaloniaFact]
    public async Task Links_a_typed_name_to_someone_in_Planning_Center()
    {
        SignInForTest();
        window.New(1920, 1080);
        PlanTab();
        Session.AddTile(module: ModuleModel.CreatePerson("Robin", "Cruz", "Vocals"));
        OpenSidebar();
        string before = Session.File!.Root.ToJsonString();
        Click(WithText("Find in Planning Center"));
        await Until(() => Shows("Link to Robin Cruz?"));
        // Looking someone up links nobody.
        Assert.False(PersonSettings.ContainsKey("pcoPersonID"));
        Click(WithText("Link"));
        Assert.Equal(("p2", "Robin Cruz"), (PersonSettings.Str("pcoPersonID"), PersonSettings.Str("pcoPersonName")));
        Assert.EndsWith("photo.jpg", PersonSettings.Str("pcoPersonPhotoURL"));
        Snapshot("person-linked");

        // Another name drops the link and looks that one up.
        Find<TextBox>("First name").Text = "Alex";
        Find<TextBox>("Last name").Text = "Smith";
        await Until(() => Shows("3 people match. Pick one:"));
        Assert.False(PersonSettings.ContainsKey("pcoPersonID"));
        Assert.Equal("AS", Find<TextBox>("Initials").PlaceholderText);
        Snapshot("person-matches");
        Find<TextBox>("First name").Text = "Nobody";
        await Until(() => Shows("No one named “Nobody Smith” in Planning Center."));
    }
}
