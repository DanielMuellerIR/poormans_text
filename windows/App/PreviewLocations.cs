using System.IO;
using System.Text.Json;

namespace PoorMansText;

internal sealed record PreviewLocation(
    int Page, string? Sheet, int SheetIndex, string? Cell, int Slide, int Frame,
    int Paragraph, string? Message, string? Note, int Chapter)
{
    internal static PreviewLocation Read(JsonElement data)
    {
        int page = data.Number("page"), slide = data.Number("slide"), frame = data.Number("frame");
        return new PreviewLocation(page == slide || page == frame ? 0 : page, data.String("sheet"),
            data.Number("sheetIndex"), data.String("cell"), slide, frame, data.Number("paragraph"),
            data.String("message"), data.String("note"), data.Number("chapter"));
    }

    internal PreviewLocation Section => this with { Cell = null, Paragraph = 0 };
    internal bool IsKnown => Page > 0 || Sheet != null || Slide > 0 || Frame > 0 || Paragraph > 0
        || Message != null || Note != null || Chapter > 0;

    internal bool Includes(PreviewLocation requested) =>
        (requested.Page == 0 || requested.Page == Page)
        && (requested.Sheet == null || requested.Sheet == Sheet)
        && (requested.SheetIndex == 0 || requested.SheetIndex == SheetIndex)
        && (requested.Cell == null || requested.Cell == Cell)
        && (requested.Slide == 0 || requested.Slide == Slide)
        && (requested.Frame == 0 || requested.Frame == Frame)
        && (requested.Paragraph == 0 || requested.Paragraph == Paragraph)
        && (requested.Message == null || requested.Message == Message)
        && (requested.Note == null || requested.Note == Note)
        && (requested.Chapter == 0 || requested.Chapter == Chapter);

    internal string Label(Func<string, string, string> t)
    {
        var parts = new List<string>();
        if (Page > 0) parts.Add(t($"Page {Page}", $"Seite {Page}"));
        if (Frame > 0) parts.Add(t($"Frame {Frame}", $"Bildframe {Frame}"));
        if (Sheet != null)
        {
            string label = t($"Sheet {Sheet}", $"Blatt {Sheet}");
            parts.Add(SheetIndex > 0 ? $"{label} [{SheetIndex}]" : label);
        }
        if (Cell != null) parts.Add(t($"Cell {Cell}", $"Zelle {Cell}"));
        if (Chapter > 0) parts.Add(t($"Chapter {Chapter}", $"Kapitel {Chapter}"));
        if (Slide > 0) parts.Add(t($"Slide {Slide}", $"Folie {Slide}"));
        if (Paragraph > 0) parts.Add(t($"Paragraph {Paragraph}", $"Absatz {Paragraph}"));
        if (Message != null) parts.Add(t($"Message {Message}", $"Nachricht {Message}"));
        if (Note != null) parts.Add(t($"Note {Note}", $"Notiz {Note}"));
        return parts.Count == 0 ? t("Unknown location", "Unbekannte Fundstelle") : string.Join(", ", parts);
    }
}

internal sealed record PreviewSection(PreviewLocation Location, string Label);
internal sealed record PreviewMapping(PreviewLocation Location, int Offset, int Length);
internal sealed record PreviewDiagnostic(string Kind, string Code, string Message, PreviewLocation Location, string Label)
{
    internal static PreviewDiagnostic[] Read(IEnumerable<JsonElement> items, Func<string, string, string> t) =>
        items.Select(item =>
        {
            var location = PreviewLocation.Read(item.Field("location"));
            var kind = item.String("kind") ?? "information";
            var title = KindLabel(kind, t);
            return new PreviewDiagnostic(kind, item.String("code") ?? "", item.String("message") ?? "",
                location, $"{title} · {location.Label(t)}");
        }).ToArray();

    internal static string KindLabel(string kind, Func<string, string, string> t) => kind switch
    {
        "approximation" => t("Approximation", "Näherung"),
        "contentLoss" => t("Content loss", "Inhaltsverlust"),
        _ => t("Information", "Information"),
    };
}

internal sealed class PreviewLocations
{
    internal PreviewLocations(ConversionItem result, string markdown, Func<string, string, string> t)
    {
        string relative = Path.GetRelativePath(result.OutputDirectory!, markdown).Replace('\\', '/');
        bool MatchesPath(string? path) => string.Equals(path?.Replace('\\', '/'), relative, StringComparison.Ordinal);
        OutputHash = result.Json.Array("outputFiles").FirstOrDefault(file => MatchesPath(file.String("path"))).String("sha256");
        SourceIdentity = result.Json.Field("sourceIdentity");
        Mappings = result.Json.Array("sourceMappings").Where(mapping => MatchesPath(mapping.Field("output").String("file")))
            .Select(mapping =>
            {
                var output = mapping.Field("output");
                return new PreviewMapping(PreviewLocation.Read(mapping.Field("source")),
                    output.Number("utf8Offset"), output.Number("utf8Length"));
            }).Where(mapping => mapping.Location.IsKnown && mapping.Offset >= 0 && mapping.Length >= 0)
            .ToArray();
        var sections = Mappings.Select(mapping => mapping.Location.Section).Where(section => section.IsKnown)
            .Distinct().Take(2049).ToArray();
        SectionsLimited = sections.Length > 2048;
        Sections = sections.Take(2048).Select(section => new PreviewSection(section, section.Label(t))).ToArray();
        Diagnostics = PreviewDiagnostic.Read(result.Json.Array("diagnostics"), t);
    }

    internal string? OutputHash { get; }
    internal JsonElement SourceIdentity { get; }
    internal PreviewMapping[] Mappings { get; }
    internal PreviewSection[] Sections { get; }
    internal bool SectionsLimited { get; }
    internal PreviewDiagnostic[] Diagnostics { get; }

    internal (PreviewMapping? Mapping, bool Exact) Target(PreviewLocation requested)
    {
        if (!requested.IsKnown)
            return (null, false);
        var direct = Mappings.Where(mapping => mapping.Location.Includes(requested)).ToArray();
        if (direct.Length > 0)
        {
            if (direct.Select(mapping => mapping.Location.Section).Distinct().Take(2).Count() > 1)
                return (null, false);
            var first = direct[0];
            var normalized = requested.SheetIndex == 0 ? first.Location with { SheetIndex = 0 } : first.Location;
            return (first, normalized == requested);
        }
        var section = requested.Section;
        if (!section.IsKnown || requested == section)
            return (null, false);
        var fallback = Mappings.Where(mapping => mapping.Location.Includes(section)).ToArray();
        if (fallback.Select(mapping => mapping.Location.Section).Distinct().Take(2).Count() != 1)
            return (null, false);
        return (fallback[0], false);
    }
}
