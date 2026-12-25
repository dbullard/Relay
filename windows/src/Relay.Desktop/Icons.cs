namespace Relay.Desktop;

/// <summary>Line icons on a 24-point grid, standing in for the Mac app's SF Symbols, which Apple licenses for its own systems only.
/// From Lucide (https://lucide.dev), under the license in Assets/lucide-license.txt.</summary>
public static class Icons
{
    public const string Sidebar = "M 5 3 h 14 a 2 2 0 0 1 2 2 v 14 a 2 2 0 0 1 -2 2 h -14 a 2 2 0 0 1 -2 -2 v -14 a 2 2 0 0 1 2 -2 Z M 9 3 v 18";
    public const string Undo = "M 9 14 4 9 l 5 -5 M 4 9 h 10.5 a 5.5 5.5 0 0 1 5.5 5.5 5.5 5.5 0 0 1 -5.5 5.5 H 11";
    public const string Redo = "M 15 14 l 5 -5 -5 -5 M 20 9 H 9.5 A 5.5 5.5 0 0 0 4 14.5 5.5 5.5 0 0 0 9.5 20 H 13";
    public const string NewTab = "M 15 12 L 15 18 M 12 15 L 18 15 M 10 8 h 10 a 2 2 0 0 1 2 2 v 10 a 2 2 0 0 1 -2 2 h -10 a 2 2 0 0 1 -2 -2 v -10 a 2 2 0 0 1 2 -2 Z M 4 16 c -1.1 0 -2 -.9 -2 -2 V 4 c 0 -1.1 .9 -2 2 -2 h 10 c 1.1 0 2 .9 2 2";
    public const string Play = "M 5 5 a 2 2 0 0 1 3.008 -1.728 l 11.997 6.998 a 2 2 0 0 1 .003 3.458 l -12 7 A 2 2 0 0 1 5 19 z";
    public const string More = "M 11 12 A 1 1 0 1 0 13 12 A 1 1 0 1 0 11 12 Z M 18 12 A 1 1 0 1 0 20 12 A 1 1 0 1 0 18 12 Z M 4 12 A 1 1 0 1 0 6 12 A 1 1 0 1 0 4 12 Z";
    public const string Inspector = "M 5 3 h 14 a 2 2 0 0 1 2 2 v 14 a 2 2 0 0 1 -2 2 h -14 a 2 2 0 0 1 -2 -2 v -14 a 2 2 0 0 1 2 -2 Z M 15 3 v 18";
    public const string ZoomIn = "M 3 11 A 8 8 0 1 0 19 11 A 8 8 0 1 0 3 11 Z M 21 21 L 16.65 16.65 M 11 8 L 11 14 M 8 11 L 14 11";
    public const string ZoomOut = "M 3 11 A 8 8 0 1 0 19 11 A 8 8 0 1 0 3 11 Z M 21 21 L 16.65 16.65 M 8 11 L 14 11";
    public const string Fit = "M 14 10 l 7 -7 M 20 10 h -6 V 4 M 3 21 l 7 -7 M 4 14 h 6 v 6";
    public const string Plus = "M 5 12 h 14 M 12 5 v 14";
    public const string Close = "M 18 6 6 18 M 6 6 l 12 12";
    public const string Trash = "M 10 11 v 6 M 14 11 v 6 M 19 6 v 14 a 2 2 0 0 1 -2 2 H 7 a 2 2 0 0 1 -2 -2 V 6 M 3 6 h 18 M 8 6 V 4 a 2 2 0 0 1 2 -2 h 4 a 2 2 0 0 1 2 2 v 2";
    public const string Grid = "M 4 3 h 5 a 1 1 0 0 1 1 1 v 5 a 1 1 0 0 1 -1 1 h -5 a 1 1 0 0 1 -1 -1 v -5 a 1 1 0 0 1 1 -1 Z M 15 3 h 5 a 1 1 0 0 1 1 1 v 5 a 1 1 0 0 1 -1 1 h -5 a 1 1 0 0 1 -1 -1 v -5 a 1 1 0 0 1 1 -1 Z M 15 14 h 5 a 1 1 0 0 1 1 1 v 5 a 1 1 0 0 1 -1 1 h -5 a 1 1 0 0 1 -1 -1 v -5 a 1 1 0 0 1 1 -1 Z M 4 14 h 5 a 1 1 0 0 1 1 1 v 5 a 1 1 0 0 1 -1 1 h -5 a 1 1 0 0 1 -1 -1 v -5 a 1 1 0 0 1 1 -1 Z";
    public const string Search = "M 21 21 l -4.34 -4.34 M 3 11 A 8 8 0 1 0 19 11 A 8 8 0 1 0 3 11 Z";
    public const string Home = "M 15 21 v -8 a 1 1 0 0 0 -1 -1 h -4 a 1 1 0 0 0 -1 1 v 8 M 3 10 a 2 2 0 0 1 .709 -1.528 l 7 -6 a 2 2 0 0 1 2.582 0 l 7 6 A 2 2 0 0 1 21 10 v 9 a 2 2 0 0 1 -2 2 H 5 a 2 2 0 0 1 -2 -2 z";
    public const string Power = "M 12 2 v 10 M 18.4 6.6 a 9 9 0 1 1 -12.77 .04";
    public const string OpenFile = "M 6 22 a 2 2 0 0 1 -2 -2 V 4 a 2 2 0 0 1 2 -2 h 8 a 2.4 2.4 0 0 1 1.704 .706 l 3.588 3.588 A 2.4 2.4 0 0 1 20 8 v 12 a 2 2 0 0 1 -2 2 z M 14 2 v 5 a 1 1 0 0 0 1 1 h 5 M 12 12 v 6 M 15 15 l -3 -3 -3 3";
    public const string Clock = "M 2 12 A 10 10 0 1 0 22 12 A 10 10 0 1 0 2 12 Z M 12 6 v 6 l 4 2";
    public const string Text = "M 21 5 H 3 M 15 12 H 3 M 17 19 H 3";
    public const string Person = "M 5 3 h 14 a 2 2 0 0 1 2 2 v 14 a 2 2 0 0 1 -2 2 h -14 a 2 2 0 0 1 -2 -2 v -14 a 2 2 0 0 1 2 -2 Z M 9 10 A 3 3 0 1 0 15 10 A 3 3 0 1 0 9 10 Z M 7 21 v -2 a 2 2 0 0 1 2 -2 h 6 a 2 2 0 0 1 2 2 v 2";
    public const string Image = "M 5 3 h 14 a 2 2 0 0 1 2 2 v 14 a 2 2 0 0 1 -2 2 h -14 a 2 2 0 0 1 -2 -2 v -14 a 2 2 0 0 1 2 -2 Z M 7 9 A 2 2 0 1 0 11 9 A 2 2 0 1 0 7 9 Z M 21 15 l -3.086 -3.086 a 2 2 0 0 0 -2.828 0 L 6 21";
    public const string Separator = "M 4 5 h 16 M 4 12 h 16 M 4 19 h 16";
    public const string Rundown = "M 9 2 h 6 a 1 1 0 0 1 1 1 v 2 a 1 1 0 0 1 -1 1 h -6 a 1 1 0 0 1 -1 -1 v -2 a 1 1 0 0 1 1 -1 Z M 16 4 h 2 a 2 2 0 0 1 2 2 v 14 a 2 2 0 0 1 -2 2 H 6 a 2 2 0 0 1 -2 -2 V 6 a 2 2 0 0 1 2 -2 h 2 M 12 11 h 4 M 12 16 h 4 M 8 11 h .01 M 8 16 h .01";
    public const string Wave = "M 2 10 v 3 M 6 6 v 11 M 10 3 v 18 M 14 8 v 7 M 18 5 v 13 M 22 10 v 3";
    public const string People = "M 16 21 v -2 a 4 4 0 0 0 -4 -4 H 6 a 4 4 0 0 0 -4 4 v 2 M 16 3.128 a 4 4 0 0 1 0 7.744 M 22 21 v -2 a 4 4 0 0 0 -3 -3.87 M 5 7 A 4 4 0 1 0 13 7 A 4 4 0 1 0 5 7 Z";
    public const string Tools = "M 14.7 6.3 a 1 1 0 0 0 0 1.4 l 1.6 1.6 a 1 1 0 0 0 1.4 0 l 3.106 -3.105 c .32 -.322 .863 -.22 .983 .218 a 6 6 0 0 1 -8.259 7.057 l -7.91 7.91 a 1 1 0 0 1 -2.999 -3 l 7.91 -7.91 a 6 6 0 0 1 7.057 -8.259 c .438 .12 .54 .662 .219 .984 z";
    public const string PlaySquare = "M 5 3 h 14 a 2 2 0 0 1 2 2 v 14 a 2 2 0 0 1 -2 2 h -14 a 2 2 0 0 1 -2 -2 v -14 a 2 2 0 0 1 2 -2 Z M 9 9.003 a 1 1 0 0 1 1.517 -.859 l 4.997 2.997 a 1 1 0 0 1 0 1.718 l -4.997 2.997 A 1 1 0 0 1 9 14.996 z";
    public const string Wireless = "M 16.247 7.761 a 6 6 0 0 1 0 8.478 M 19.075 4.933 a 10 10 0 0 1 0 14.134 M 4.925 19.067 a 10 10 0 0 1 0 -14.134 M 7.753 16.239 a 6 6 0 0 1 0 -8.478 M 10 12 A 2 2 0 1 0 14 12 A 2 2 0 1 0 10 12 Z";
    public const string ChevronDown = "M 6 9 l 6 6 6 -6";
    public const string ChevronRight = "M 9 18 l 6 -6 -6 -6";
    public const string Reset = "M 3 12 a 9 9 0 1 0 9 -9 9.75 9.75 0 0 0 -6.74 2.74 L 3 8 M 3 3 v 5 h 5";
    public const string AlignStart = "M 21 5 H 3 M 15 12 H 3 M 17 19 H 3";
    public const string AlignCenter = "M 21 5 H 3 M 17 12 H 7 M 19 19 H 5";
    public const string AlignEnd = "M 21 5 H 3 M 21 12 H 9 M 21 19 H 7";
    public const string Check = "M 20 6 9 17 l -5 -5";
    public const string GuideV = "M 12 3 v 18 M 16 16 l 4 -4 -4 -4 M 8 8 l -4 4 4 4";
    public const string GuideH = "M 16 16 l -4 4 -4 -4 M 3 12 h 18 M 8 8 l 4 -4 4 4";
    public const string Warning = "M 21.73 18 l -8 -14 a 2 2 0 0 0 -3.48 0 l -8 14 A 2 2 0 0 0 4 21 h 16 a 2 2 0 0 0 1.73 -3 M 12 9 v 4 M 12 17 h .01";
    public const string Grip = "M 11 9 A 1 1 0 1 0 13 9 A 1 1 0 1 0 11 9 Z M 18 9 A 1 1 0 1 0 20 9 A 1 1 0 1 0 18 9 Z M 4 9 A 1 1 0 1 0 6 9 A 1 1 0 1 0 4 9 Z M 11 15 A 1 1 0 1 0 13 15 A 1 1 0 1 0 11 15 Z M 18 15 A 1 1 0 1 0 20 15 A 1 1 0 1 0 18 15 Z M 4 15 A 1 1 0 1 0 6 15 A 1 1 0 1 0 4 15 Z";
    public const string Copy = "M 10 8 h 10 a 2 2 0 0 1 2 2 v 10 a 2 2 0 0 1 -2 2 h -10 a 2 2 0 0 1 -2 -2 v -10 a 2 2 0 0 1 2 -2 Z M 4 16 c -1.1 0 -2 -.9 -2 -2 V 4 c 0 -1.1 .9 -2 2 -2 h 10 c 1.1 0 2 .9 2 2";
    public const string EyeOff = "M 10.733 5.076 a 10.744 10.744 0 0 1 11.205 6.575 1 1 0 0 1 0 .696 10.8 10.8 0 0 1 -1.444 2.49 M 14.084 14.158 a 3 3 0 0 1 -4.242 -4.242 M 17.479 17.499 a 10.75 10.75 0 0 1 -15.417 -5.151 1 1 0 0 1 0 -.696 10.75 10.75 0 0 1 4.446 -5.143 M 2 2 l 20 20";
    public const string Eye = "M 2.062 12.348 a 1 1 0 0 1 0 -.696 10.75 10.75 0 0 1 19.876 0 1 1 0 0 1 0 .696 10.75 10.75 0 0 1 -19.876 0 M 9 12 A 3 3 0 1 0 15 12 A 3 3 0 1 0 9 12 Z";
    public const string Save = "M 12 15 V 3 M 21 15 v 4 a 2 2 0 0 1 -2 2 H 5 a 2 2 0 0 1 -2 -2 v -4 M 7 10 l 5 5 5 -5";
    public const string Folder = "M 6 14 l 1.5 -2.9 A 2 2 0 0 1 9.24 10 H 20 a 2 2 0 0 1 1.94 2.5 l -1.54 6 a 2 2 0 0 1 -1.95 1.5 H 4 a 2 2 0 0 1 -2 -2 V 5 a 2 2 0 0 1 2 -2 h 3.9 a 2 2 0 0 1 1.69 .9 l .81 1.2 a 2 2 0 0 0 1.67 .9 H 18 a 2 2 0 0 1 2 2 v 2";
    public const string NewFile = "M 6 22 a 2 2 0 0 1 -2 -2 V 4 a 2 2 0 0 1 2 -2 h 8 a 2.4 2.4 0 0 1 1.704 .706 l 3.588 3.588 A 2.4 2.4 0 0 1 20 8 v 12 a 2 2 0 0 1 -2 2 z M 14 2 v 5 a 1 1 0 0 0 1 1 h 5 M 9 15 h 6 M 12 18 v -6";
    public const string Gear = "M 9.671 4.136 a 2.34 2.34 0 0 1 4.659 0 2.34 2.34 0 0 0 3.319 1.915 2.34 2.34 0 0 1 2.33 4.033 2.34 2.34 0 0 0 0 3.831 2.34 2.34 0 0 1 -2.33 4.033 2.34 2.34 0 0 0 -3.319 1.915 2.34 2.34 0 0 1 -4.659 0 2.34 2.34 0 0 0 -3.32 -1.915 2.34 2.34 0 0 1 -2.33 -4.033 2.34 2.34 0 0 0 0 -3.831 A 2.34 2.34 0 0 1 6.35 6.051 a 2.34 2.34 0 0 0 3.319 -1.915 M 9 12 A 3 3 0 1 0 15 12 A 3 3 0 1 0 9 12 Z";
    public const string Brush = "M 14.622 17.897 l -10.68 -2.913 M 18.376 2.622 a 1 1 0 1 1 3.002 3.002 L 17.36 9.643 a .5 .5 0 0 0 0 .707 l .944 .944 a 2.41 2.41 0 0 1 0 3.408 l -.944 .944 a .5 .5 0 0 1 -.707 0 L 8.354 7.348 a .5 .5 0 0 1 0 -.707 l .944 -.944 a 2.41 2.41 0 0 1 3.408 0 l .944 .944 a .5 .5 0 0 0 .707 0 z M 9 8 c -1.804 2.71 -3.97 3.46 -6.583 3.948 a .507 .507 0 0 0 -.302 .819 l 7.32 8.883 a 1 1 0 0 0 1.185 .204 C 12.735 20.405 16 16.792 16 15";
    public const string Tabs = "M 10 5 H 3 M 12 19 H 3 M 14 3 v 4 M 16 17 v 4 M 21 12 h -9 M 21 19 h -5 M 21 5 h -7 M 8 10 v 4 M 8 12 H 3";
    public const string Music = "M 9 18 V 5 l 12 -2 v 13 M 3 18 A 3 3 0 1 0 9 18 A 3 3 0 1 0 3 18 Z M 15 16 A 3 3 0 1 0 21 16 A 3 3 0 1 0 15 16 Z";
    public const string Help = "M 2 12 A 10 10 0 1 0 22 12 A 10 10 0 1 0 2 12 Z M 9 9.5 a 3 2.5 0 0 1 6 0 c 0 2 -2 2 -3 3.5 M 12 17 h .01";
    public const string CloudOff = "M 10.94 5.274 A 7 7 0 0 1 15.71 10 h 1.79 a 4.5 4.5 0 0 1 4.222 6.057 M 18.796 18.81 A 4.5 4.5 0 0 1 17.5 19 H 9 A 7 7 0 0 1 5.79 5.78 M 2 2 l 20 20";
    public const string Pencil = "M 21.174 6.812 a 1 1 0 0 0 -3.986 -3.987 L 3.842 16.174 a 2 2 0 0 0 -.5 .83 l -1.321 4.352 a .5 .5 0 0 0 .623 .622 l 4.353 -1.32 a 2 2 0 0 0 .83 -.497 z M 15 5 l 4 4";
    public const string Swap = "M 8 3 4 7 l 4 4 M 4 7 h 16 M 16 21 l 4 -4 -4 -4 M 20 17 H 4";
    public const string Sort = "M 7 15 l 5 5 5 -5 M 7 9 l 5 -5 5 5";
    public const string Pin = "M 12 17 v 5 M 9 10.76 a 2 2 0 0 1 -1.11 1.79 l -1.78 .9 A 2 2 0 0 0 5 15.24 V 16 a 1 1 0 0 0 1 1 h 12 a 1 1 0 0 0 1 -1 v -.76 a 2 2 0 0 0 -1.11 -1.79 l -1.78 -.9 A 2 2 0 0 1 15 10.76 V 7 a 1 1 0 0 1 1 -1 2 2 0 0 0 0 -4 H 8 a 2 2 0 0 0 0 4 1 1 0 0 1 1 1 z";
    public const string Pause = "M 15 3 h 3 a 1 1 0 0 1 1 1 v 16 a 1 1 0 0 1 -1 1 h -3 a 1 1 0 0 1 -1 -1 v -16 a 1 1 0 0 1 1 -1 Z M 6 3 h 3 a 1 1 0 0 1 1 1 v 16 a 1 1 0 0 1 -1 1 h -3 a 1 1 0 0 1 -1 -1 v -16 a 1 1 0 0 1 1 -1 Z";
    public const string AlignTop = "M 6 6 h 2 a 2 2 0 0 1 2 2 v 12 a 2 2 0 0 1 -2 2 h -2 a 2 2 0 0 1 -2 -2 v -12 a 2 2 0 0 1 2 -2 Z M 16 6 h 2 a 2 2 0 0 1 2 2 v 5 a 2 2 0 0 1 -2 2 h -2 a 2 2 0 0 1 -2 -2 v -5 a 2 2 0 0 1 2 -2 Z M 22 2 H 2";
    public const string AlignMiddle = "M 2 12 h 20 M 10 16 v 4 a 2 2 0 0 1 -2 2 H 6 a 2 2 0 0 1 -2 -2 v -4 M 10 8 V 4 a 2 2 0 0 0 -2 -2 H 6 a 2 2 0 0 0 -2 2 v 4 M 20 16 v 1 a 2 2 0 0 1 -2 2 h -2 a 2 2 0 0 1 -2 -2 v -1 M 14 8 V 7 c 0 -1.1 .9 -2 2 -2 h 2 a 2 2 0 0 1 2 2 v 1";
    public const string AlignBottom = "M 6 2 h 2 a 2 2 0 0 1 2 2 v 12 a 2 2 0 0 1 -2 2 h -2 a 2 2 0 0 1 -2 -2 v -12 a 2 2 0 0 1 2 -2 Z M 16 9 h 2 a 2 2 0 0 1 2 2 v 5 a 2 2 0 0 1 -2 2 h -2 a 2 2 0 0 1 -2 -2 v -5 a 2 2 0 0 1 2 -2 Z M 22 22 H 2";
    public const string Lock = "M 5 11 h 14 a 2 2 0 0 1 2 2 v 7 a 2 2 0 0 1 -2 2 h -14 a 2 2 0 0 1 -2 -2 v -7 a 2 2 0 0 1 2 -2 Z M 7 11 V 7 a 5 5 0 0 1 10 0 v 4";
    public const string Sparkles = "M 11.017 2.814 a 1 1 0 0 1 1.966 0 l 1.051 5.558 a 2 2 0 0 0 1.594 1.594 l 5.558 1.051 a 1 1 0 0 1 0 1.966 l -5.558 1.051 a 2 2 0 0 0 -1.594 1.594 l -1.051 5.558 a 1 1 0 0 1 -1.966 0 l -1.051 -5.558 a 2 2 0 0 0 -1.594 -1.594 l -5.558 -1.051 a 1 1 0 0 1 0 -1.966 l 5.558 -1.051 a 2 2 0 0 0 1.594 -1.594 z M 20 2 v 4 M 22 4 h -4 M 2 20 A 2 2 0 1 0 6 20 A 2 2 0 1 0 2 20 Z";
}
