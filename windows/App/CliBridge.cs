using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PoorMansText;

internal sealed class CliBridge
{
    internal string DisplayLanguage { get; set; } = "system";

    // Eine abgelehnte Anfrage ist auch in asynchronen WPF-Ereignissen ein
    // erwarteter Bedienfehler. InvalidDataException erbt nicht von IOException.
    internal static bool IsOperationError(Exception error) => error is IOException or InvalidDataException
        or UnauthorizedAccessException or Win32Exception or InvalidOperationException or JsonException or ArgumentException;

    private const int MaximumResponseChars = 64 * 1024 * 1024;
    private static readonly string InstallDirectory = AppContext.BaseDirectory;
    internal static readonly string Executable = Path.Combine(InstallDirectory, "poormans-text.exe");

    internal async Task<CliResponse> RunAsync(
        IEnumerable<string> args, CancellationToken cancellationToken = default, IProgress<string>? progress = null,
        CliBatchPause? batchPause = null)
    {
        cancellationToken.ThrowIfCancellationRequested();
        if (!File.Exists(Executable))
            throw new FileNotFoundException(
                "poormans-text.exe", Executable);

        var startInfo = new ProcessStartInfo
        {
            FileName = Executable,
            WorkingDirectory = InstallDirectory,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false),
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
        };
        startInfo.Environment["PMT_DISPLAY_LANGUAGE"] = DisplayLanguage;
        startInfo.Environment["PMT_CANCEL_ON_STDIN_EOF"] = "1";
        foreach (var argument in args)
            startInfo.ArgumentList.Add(argument);

        using var process = Process.Start(startInfo)
            ?? throw new InvalidOperationException("poormans-text.exe could not be started.");
        batchPause?.Attach(process.StandardInput.BaseStream);
        using var readerCancellation = new CancellationTokenSource();
        var output = ReadOutputAsync(process.StandardOutput, readerCancellation.Token);
        var diagnostics = ReadDiagnosticAsync(process.StandardError, progress, readerCancellation.Token);
        var completion = process.WaitForExitAsync();
        var cancellation = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var registration = cancellationToken.Register(() => cancellation.TrySetResult());
        if (await Task.WhenAny(completion, cancellation.Task).ConfigureAwait(false) == cancellation.Task)
        {
            // Nach der Trennung kann die Oberfläche nicht mehr in die Pipe schreiben.
            batchPause?.Detach();
            // Der CLI beendet zuerst Werkzeuge und räumt seinen temporären Arbeitsbereich auf.
            try { process.StandardInput.Close(); }
            catch (IOException) { }
            if (await Task.WhenAny(completion, Task.Delay(TimeSpan.FromSeconds(8))).ConfigureAwait(false) != completion)
            {
                try { process.Kill(entireProcessTree: true); }
                catch (Exception error) when (error is InvalidOperationException or Win32Exception or AggregateException)
                {
                    // Ein gerade beendeter oder isolierter Helfer kann den
                    // Baumabbruch verhindern. Am CLI-Prozess hängt das Job
                    // Object, dessen letzter Handle alle Helfer beendet.
                    try
                    {
                        if (!process.HasExited) process.Kill();
                    }
                    catch (InvalidOperationException) when (process.HasExited) { }
                    catch (Win32Exception) when (process.HasExited) { }
                    catch (Win32Exception failure)
                    {
                        readerCancellation.Cancel();
                        throw new IOException("Unable to stop poormans-text.", failure);
                    }
                }
            }
        }
        await completion.ConfigureAwait(false);
        batchPause?.Detach();
        // Fremdwerkzeuge könnten einen geerbten Pipe-Handle länger offen halten.
        readerCancellation.CancelAfter(TimeSpan.FromSeconds(5));
        try
        {
            var diagnostic = await diagnostics.ConfigureAwait(false);
            var (json, tooLarge) = await output.ConfigureAwait(false);
            if (cancellationToken.IsCancellationRequested && string.IsNullOrWhiteSpace(json))
                throw new OperationCanceledException(cancellationToken);
            if (tooLarge)
                throw new IOException("The response from poormans-text exceeded 64 Mi characters.");

            JsonElement data = default;
            if (!string.IsNullOrWhiteSpace(json))
            {
                try
                {
                    using var document = JsonDocument.Parse(json);
                    data = document.RootElement.Clone();
                }
                catch (JsonException error)
                {
                    if (cancellationToken.IsCancellationRequested)
                        throw new OperationCanceledException(cancellationToken);
                    throw new IOException("Invalid JSON response from poormans-text.", error);
                }
            }

            return new CliResponse(data, process.ExitCode, data.String("error") ?? diagnostic)
            {
                Cancelled = cancellationToken.IsCancellationRequested || process.ExitCode == 130,
            };
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw new OperationCanceledException(cancellationToken);
        }
        catch (OperationCanceledException error) when (readerCancellation.IsCancellationRequested)
        {
            throw new IOException("Timed out reading the response from poormans-text.", error);
        }
    }

    private static async Task<(string Text, bool TooLarge)> ReadOutputAsync(
        StreamReader reader, CancellationToken cancellationToken)
    {
        var buffer = new char[8192];
        var text = new StringBuilder();
        var tooLarge = false;
        int count;
        while ((count = await reader.ReadAsync(buffer.AsMemory(), cancellationToken).ConfigureAwait(false)) > 0)
        {
            if (count > MaximumResponseChars - text.Length)
                tooLarge = true;
            if (!tooLarge)
                text.Append(buffer, 0, count);
        }
        return (text.ToString(), tooLarge);
    }

    private static async Task<string> ReadDiagnosticAsync(
        StreamReader reader, IProgress<string>? progress, CancellationToken cancellationToken)
    {
        var diagnostic = new StringBuilder();
        var lastReport = new Stopwatch();
        string? pendingProgress = null;
        while (await reader.ReadLineAsync(cancellationToken).ConfigureAwait(false) is { } line)
        {
            if (line.StartsWith("Progress: ", StringComparison.Ordinal) || progress != null && line.StartsWith('['))
            {
                pendingProgress = line;
                if (progress != null && (!lastReport.IsRunning || lastReport.ElapsedMilliseconds >= 45))
                {
                    progress.Report(line);
                    pendingProgress = null;
                    lastReport.Restart();
                }
            }
            else if (diagnostic.Length < 8192)
            {
                diagnostic.AppendLine(line[..Math.Min(line.Length, 8192 - diagnostic.Length)]);
            }
        }
        if (pendingProgress != null)
            progress?.Report(pendingProgress);
        return diagnostic.ToString().Trim();
    }
}

// Ein Steuerkanal gehört immer genau einer laufenden Stapelumwandlung.
internal sealed class CliBatchPause
{
    private readonly object gate = new();
    private Stream? input;
    private bool pauseRequested;
    private bool detached;

    internal void Attach(Stream stream)
    {
        lock (gate)
        {
            if (detached)
                return;
            input = stream;
            if (pauseRequested)
                WriteCommand();
        }
    }

    internal bool Request(bool pause)
    {
        lock (gate)
        {
            if (detached)
                return false;
            if (pause == pauseRequested)
                return true;
            pauseRequested = pause;
            return input == null || WriteCommand();
        }
    }

    internal void Detach()
    {
        lock (gate)
        {
            input = null;
            detached = true;
        }
    }

    private bool WriteCommand()
    {
        try
        {
            input!.WriteByte(pauseRequested ? (byte)'P' : (byte)'R');
            input.Flush();
            return true;
        }
        catch (Exception error) when (error is IOException or InvalidOperationException)
        {
            // Der Kindprozess kann zwischen Anforderung und Schreibzugriff enden.
            input = null;
            detached = true;
            return false;
        }
    }
}

internal sealed record CliResponse(JsonElement Data, int ExitCode, string Error)
{
    internal bool Ok => ExitCode == 0 && !Data.IsFalse("ok") && Data.ValueKind == JsonValueKind.Object;
    internal bool Cancelled { get; init; }
}

internal static class JsonFields
{
    internal static JsonElement Field(this JsonElement value, string name) =>
        value.ValueKind == JsonValueKind.Object && value.TryGetProperty(name, out var item) ? item : default;

    internal static string? String(this JsonElement value, string name) => value.Field(name).AsString();
    internal static string? AsString(this JsonElement value) =>
        value.ValueKind == JsonValueKind.String ? value.GetString() : null;
    internal static bool IsTrue(this JsonElement value, string name) => value.Field(name).ValueKind == JsonValueKind.True;
    internal static bool IsFalse(this JsonElement value, string name) => value.Field(name).ValueKind == JsonValueKind.False;
    internal static int Number(this JsonElement value, string name) =>
        value.Field(name) is { ValueKind: JsonValueKind.Number } number && number.TryGetInt32(out var result) ? result : 0;
    internal static IEnumerable<JsonElement> Array(this JsonElement value, string name) =>
        value.Field(name) is { ValueKind: JsonValueKind.Array } array ? array.EnumerateArray() : [];
}

internal static class CliPath
{
    // Foundation schreibt C:/… ins JSON, der Windows-Dialog liefert C:\….
    // Nur die Trennzeichen angleichen. Kein Auflösen relativer oder fremder Pfade.
    internal static string Native(string path) => path.Replace(Path.AltDirectorySeparatorChar, Path.DirectorySeparatorChar);
}

internal sealed record ConversionDocument(int Index, string Title, string MarkdownFile);
internal sealed record ConversionItem(
    bool Ok, string Input, string? OutputDirectory, string? MarkdownFile, string? ReportFile,
    string[] Warnings, int AssetCount, ConversionDocument[] Documents, string? Error, JsonElement Json)
{
    // Ohne Einzelergebnisse gehört der Fehler zum gesamten Auftrag. Nur bei
    // einem gefilterten Folgeversuch sind die offenen Dokumentpfade bekannt.
    internal static ConversionItem[] JobResult(JsonElement data, bool batch, string firstInput,
        string[]? retryInputs, string error)
    {
        if (!batch) return [Parse(data, firstInput, error)];
        var failure = Parse(data, "", error) with { Input = "" };
        return retryInputs == null ? [failure] : retryInputs.Select(path => failure with { Input = path }).ToArray();
    }

    internal static ConversionItem Parse(JsonElement data, string fallbackInput, string fallbackError)
    {
        var output = data.String("outputDirectory");
        var markdown = data.String("markdownFile");
        bool ok = data.IsTrue("ok") && output != null && markdown != null
            && IsInside(output, markdown);
        return new ConversionItem(
            ok, CliPath.Native(data.String("input") ?? fallbackInput), ok ? output : null, ok ? markdown : null,
            ok && IsInside(output!, data.String("reportFile")) ? data.String("reportFile") : null,
            data.Array("warnings").Select(warning => warning.AsString()).OfType<string>().ToArray(),
            data.Array("assets").Count(),
            ok ? data.Array("documents")
                .Where(document => IsInside(output!, document.String("markdownFile")))
                .Select(document => new ConversionDocument(
                    document.Number("sourceIndex"), document.String("title") ?? "",
                    document.String("markdownFile")!)).ToArray() : [],
            ok ? null : data.String("displayError") ?? data.String("error") ?? fallbackError, data);
    }

    private static bool IsInside(string root, string? file)
    {
        if (file == null || !Path.IsPathFullyQualified(root) || !Path.IsPathFullyQualified(file))
            return false;
        try
        {
            var relative = Path.GetRelativePath(Path.GetFullPath(root), Path.GetFullPath(file));
            return !Path.IsPathRooted(relative) && relative is not ("." or "..")
                && !relative.StartsWith(".." + Path.DirectorySeparatorChar, StringComparison.Ordinal);
        }
        catch (ArgumentException) { return false; }
    }
}

internal sealed record ConversionProgress(string File, string Phase, string Unit, int Done, int Total, int FilesDone, int FilesTotal)
{
    private static readonly Regex Batch = new(@"; files (\d+)/(\d+), running \d+$", RegexOptions.CultureInvariant);
    private static readonly Regex Position = new(@" (\w+) (\d+)(?:/(\d+))?$", RegexOptions.CultureInvariant);

    internal static ConversionProgress Parse(string line)
    {
        var body = line.StartsWith("Progress: ", StringComparison.Ordinal) ? line[10..] : line;
        var batch = Batch.Match(body);
        if (batch.Success)
            body = body[..batch.Index];
        var separator = body.IndexOf(": ", StringComparison.Ordinal);
        var file = separator > 0 ? body[..separator] : "";
        var phase = separator > 0 ? body[(separator + 2)..] : body;
        var position = Position.Match(phase);
        if (position.Success)
            phase = phase[..position.Index];
        return new ConversionProgress(file, phase,
            position.Groups[1].Value, Number(position, 2), Number(position, 3), Number(batch, 1), Number(batch, 2));
    }

    private static int Number(Match match, int index) =>
        int.TryParse(match.Groups[index].Value, NumberStyles.None, CultureInfo.InvariantCulture, out var number) ? number : 0;
}
