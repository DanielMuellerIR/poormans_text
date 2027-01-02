using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Windows;
using System.Windows.Media.Imaging;

namespace PoorMansText;

internal sealed record ReceiptIdentity(string Sha256, long ByteCount)
{
    internal bool IsValid => Sha256.Length == 64 && Sha256.All(Uri.IsHexDigit) && ByteCount > 0;
}

internal sealed record ReceiptRegion(int Page, ReceiptRectangle Rectangle);
internal sealed record ReceiptLabel(string Label, string Kind);
internal sealed record ReceiptRule(ReceiptRegion? Region = null, ReceiptLabel? RightOf = null);
internal sealed record ReceiptField(string Id, string Name, ReceiptRule Rule);
internal sealed record ReceiptEvidence(int Page, ReceiptRectangle Rectangle, string Text, string? Origin);
internal sealed record ReceiptValue(string Id, string? Value, string Status, ReceiptEvidence[] Sources, string? Diagnostic,
    int? SelectedSource = null);
internal sealed record ReceiptMask(int Version, string Partner, string DocumentType, List<ReceiptField> Fields)
{
    internal static ReceiptMask Empty() => new(1, "", "", []);
}

internal sealed record ReceiptBatchResult(string Source, string? Output, string Status, string? Diagnostic);
internal sealed record ReceiptMaskSuggestion(string Path, ReceiptMask Mask, int MatchedCount, int FieldCount);
internal sealed record ReceiptBatchEvaluation(ReceiptDocumentCoverage[] Documents, ReceiptFieldCoverage[] Fields);
internal sealed record ReceiptDocumentCoverage(string Source, string Status, int Confirmed, int Missing, int Ambiguous,
    string? Diagnostic);
internal sealed record ReceiptFieldCoverage(string Field, int Confirmed, int Missing, int Ambiguous);
internal sealed record ReceiptLineItem(string? Position, string Description, string? Quantity, string? UnitPrice,
    string Amount, ReceiptEvidence[] Sources);
internal sealed record ReceiptTotalCandidates(ReceiptEvidence[]? Net, ReceiptEvidence[]? Tax, ReceiptEvidence[]? Gross);
internal sealed record ReceiptTotals(ReceiptEvidence? Net, ReceiptEvidence? Tax, ReceiptEvidence? Gross, string Status,
    ReceiptTotalCandidates? Candidates);


internal sealed class ReceiptClient(CliBridge cli)
{
    private static readonly JsonSerializerOptions Protocol = new(JsonSerializerDefaults.Web)
    {
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };

    internal static T? Decode<T>(JsonElement element) =>
        element.ValueKind is JsonValueKind.Undefined or JsonValueKind.Null ? default : element.Deserialize<T>(Protocol);

    internal static JsonElement Json<T>(T model) => JsonSerializer.SerializeToElement(model, Protocol);

    internal async Task<JsonElement> RequestAsync(string action, string? source = null, string? path = null,
        int? page = null, ReceiptIdentity? sourceIdentity = null, ReceiptMask? mask = null,
        IReadOnlyDictionary<string, string>? corrections = null, CancellationToken cancellationToken = default,
        IReadOnlyDictionary<string, int>? candidateSelections = null,
        IReadOnlyList<string>? sources = null, IReadOnlyList<string>? maskPaths = null)
    {
        using var request = new MainWindow.ProfileSnapshot(Json(new
        {
            action, source, path, page, sourceIdentity, mask, corrections, candidateSelections, sources, maskPaths,
        }));
        var response = await cli.RunAsync(["receipt-editor", "--request", request.FileName], cancellationToken);
        cancellationToken.ThrowIfCancellationRequested();
        if (!response.Ok)
            throw new InvalidDataException(response.Error.Length == 0
                ? $"Receipt editor command exited with status {response.ExitCode}." : response.Error);
        return response.Data;
    }

    internal async Task<CliResponse> ExtractAsync(string mask, IReadOnlyList<string> inputs, string? outputDirectory,
        CancellationToken cancellationToken, IProgress<string> progress, string? csvOutput = null)
    {
        var args = new List<string> { "extract", "--mask", mask, "--format", csvOutput == null ? "json" : "csv" };
        if (csvOutput != null)
            args.AddRange(["--output", csvOutput]);
        else if (outputDirectory != null)
            args.AddRange(["--output-dir", outputDirectory]);
        args.Add("--");
        args.AddRange(inputs);
        return await cli.RunAsync(args, cancellationToken, progress);
    }

    internal static Dictionary<string, ReceiptValue> Values(JsonElement response, ReceiptMask mask)
    {
        var values = (Decode<ReceiptValue[]>(response.Field("fields")) ?? [])
            .ToDictionary(value => value.Id, StringComparer.OrdinalIgnoreCase);
        var result = response.Field("result");
        if (result.ValueKind != JsonValueKind.Object)
            return values;
        var data = result.Field("data");
        var sources = result.Field("sources");
        var review = result.Field("review");
        foreach (var field in mask.Fields)
        {
            var state = review.Field(field.Name);
            if (state.String("status") is not { } status)
                continue;
            values[field.Id] = new ReceiptValue(field.Id, data.String(field.Name), status,
                Decode<ReceiptEvidence[]>(sources.Field(field.Name)) ?? [], state.String("diagnostic"),
                state.Field("selectedSource") is { ValueKind: JsonValueKind.Number } selected ? selected.GetInt32() : null);
        }
        return values;
    }

    internal static BitmapSource DecodePreview(JsonElement preview, int page, int count, ReceiptIdentity identity)
    {
        var raster = PreviewData.ValidateRaster(preview, "page", page + 1, identity.Sha256, identity.ByteCount,
            maximumBytes: 5 * 1024 * 1024);
        if (raster == null || raster.Count != count)
            throw new InvalidDataException("The raster does not match the selected receipt page.");
        return PreviewData.Decode(raster);
    }
}
