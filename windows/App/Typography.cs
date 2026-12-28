using System.Windows.Media;

namespace PoorMansText;

internal static class Typography
{
    internal static readonly Uri ResourceRoot = new("pack://application:,,,/");
    internal static readonly FontFamily Interface = new(ResourceRoot, "./Fonts/#Geist, Segoe UI, Global User Interface");
    internal static readonly FontFamily Code = new(ResourceRoot, "./Fonts/#Geist Mono, Cascadia Mono, Consolas, Global Monospace");
}
