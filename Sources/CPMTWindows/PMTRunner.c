#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0A00
#include "PMTRunner.h"
#include <windows.h>
#include <aclapi.h>
#include <sddl.h>
#include <userenv.h>
#include <objbase.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

struct PMTWindowsSandbox {
    PSID sid;
    wchar_t *folder;
    wchar_t name[65];
};

static int absolute_local_path(const wchar_t *path) {
    if (!path || wcslen(path) < 3 || path[1] != L':' || path[2] != L'\\' ||
        !((path[0] >= L'A' && path[0] <= L'Z') || (path[0] >= L'a' && path[0] <= L'z'))) {
        return 0;
    }
    const wchar_t drive[] = {path[0], L':', L'\\', 0};
    if (GetDriveTypeW(drive) != DRIVE_FIXED) return 0;

    // Gerätepfade, ADS, Alias-Segmente und Pfadnavigation ausschließen.
    const wchar_t *part = path + 3;
    for (const wchar_t *end = part;; end++) {
        if (*end == L'\\' || *end == 0) {
            if (end == part || end[-1] == L'.' || end[-1] == L' ') return 0;
            if (*end == 0) return 1;
            part = end + 1;
        } else if (*end < 32 || wcschr(L":/?*\"<>|", *end)) {
            return 0;
        }
    }
}

int32_t pmt_windows_path_kind(const uint16_t *path_string) {
    const wchar_t *path = (const wchar_t *)path_string;
    if (!absolute_local_path(path)) return PMT_WINDOWS_PATH_INVALID;
    wchar_t *prefix = _wcsdup(path);
    if (!prefix) return PMT_WINDOWS_PATH_INVALID;
    int32_t kind = PMT_WINDOWS_PATH_INVALID;
    // Vor jedem weiteren Zugriff den nächsten Elternordner prüfen, damit etwa
    // ein Junction-Ziel auf einer Freigabe gar nicht erst aufgelöst wird.
    for (wchar_t *end = prefix + 3;; end++) {
        const wchar_t separator = *end;
        if (separator != L'\\' && separator != 0) continue;
        *end = 0;
        DWORD attributes = GetFileAttributesW(prefix);
        *end = separator;
        if (attributes == INVALID_FILE_ATTRIBUTES ||
            (attributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DEVICE | FILE_ATTRIBUTE_OFFLINE))) break;
        if (separator == 0) {
            kind = (attributes & FILE_ATTRIBUTE_DIRECTORY) ? PMT_WINDOWS_PATH_DIRECTORY : PMT_WINDOWS_PATH_FILE;
            break;
        }
        if (!(attributes & FILE_ATTRIBUTE_DIRECTORY)) break;
    }
    free(prefix);
    return kind;
}

#if defined(_M_X64)
// Ein emulierter x64-Prozess erhält für die native ARM64-Python-Laufzeit
// von Writer bei GetBinaryTypeW den Fehler ERROR_BAD_EXE_FORMAT. Nur in
// diesem Fall zusätzlich den PE-Kopf prüfen. Der Windows-Lader entscheidet
// beim direkten Start im AppContainer weiterhin über die Ausführbarkeit.
static int native_arm64_image(const wchar_t *path) {
    USHORT process, machine;
    if (!IsWow64Process2(GetCurrentProcess(), &process, &machine) ||
        machine != IMAGE_FILE_MACHINE_ARM64) return 0;
    HANDLE file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
                              FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (file == INVALID_HANDLE_VALUE) return 0;
    IMAGE_DOS_HEADER dos;
    IMAGE_NT_HEADERS64 pe;
    DWORD count;
    int valid = ReadFile(file, &dos, sizeof(dos), &count, NULL) && count == sizeof(dos) &&
        dos.e_magic == IMAGE_DOS_SIGNATURE && dos.e_lfanew >= (LONG)sizeof(dos) &&
        SetFilePointer(file, dos.e_lfanew, NULL, FILE_BEGIN) != INVALID_SET_FILE_POINTER &&
        ReadFile(file, &pe, sizeof(pe), &count, NULL) && count == sizeof(pe) &&
        pe.Signature == IMAGE_NT_SIGNATURE && pe.FileHeader.Machine == IMAGE_FILE_MACHINE_ARM64 &&
        (pe.FileHeader.Characteristics & (IMAGE_FILE_EXECUTABLE_IMAGE | IMAGE_FILE_DLL)) == IMAGE_FILE_EXECUTABLE_IMAGE &&
        pe.FileHeader.SizeOfOptionalHeader >= sizeof(pe.OptionalHeader) &&
        pe.OptionalHeader.Magic == IMAGE_NT_OPTIONAL_HDR64_MAGIC &&
        (pe.OptionalHeader.Subsystem == IMAGE_SUBSYSTEM_WINDOWS_CUI ||
         pe.OptionalHeader.Subsystem == IMAGE_SUBSYSTEM_WINDOWS_GUI);
    CloseHandle(file);
    return valid;
}
#endif

int32_t pmt_windows_is_native_executable(const uint16_t *path) {
    if (pmt_windows_path_kind(path) != PMT_WINDOWS_PATH_FILE) return 0;
    const wchar_t *native = (const wchar_t *)path;
    const size_t length = wcslen(native);
    if (length <= 4 || _wcsicmp(native + length - 4, L".exe") != 0) return 0;
    DWORD type = 0;
    if (GetBinaryTypeW(native, &type)) return type == SCS_32BIT_BINARY || type == SCS_64BIT_BINARY;
#if defined(_M_X64)
    if (GetLastError() == ERROR_BAD_EXE_FORMAT) return native_arm64_image(native);
#endif
    return 0;
}

PMTWindowsSandbox *pmt_windows_sandbox_create(const uint16_t *name_string, uint32_t *native_error) {
    const wchar_t *name = (const wchar_t *)name_string;
    *native_error = ERROR_INVALID_PARAMETER;
    if (!name || wcslen(name) >= 65) return NULL;
    PMTWindowsSandbox *sandbox = calloc(1, sizeof(*sandbox));
    if (!sandbox) {
        *native_error = ERROR_OUTOFMEMORY;
        return NULL;
    }
    memcpy(sandbox->name, name, (wcslen(name) + 1) * sizeof(*name));
    HRESULT status = CreateAppContainerProfile(name, name, L"Poor Man's Text", NULL, 0, &sandbox->sid);
    if (FAILED(status)) {
        *native_error = (uint32_t)status;
        free(sandbox);
        return NULL;
    }
    wchar_t *sid_string = NULL;
    if (!ConvertSidToStringSidW(sandbox->sid, &sid_string)) {
        *native_error = GetLastError();
        pmt_windows_sandbox_destroy(sandbox);
        return NULL;
    }
    status = GetAppContainerFolderPath(sid_string, &sandbox->folder);
    LocalFree(sid_string);
    if (FAILED(status)) {
        *native_error = (uint32_t)status;
        pmt_windows_sandbox_destroy(sandbox);
        return NULL;
    }
    *native_error = 0;
    return sandbox;
}

const uint16_t *pmt_windows_sandbox_folder(const PMTWindowsSandbox *sandbox) {
    return (const uint16_t *)sandbox->folder;
}

uint32_t pmt_windows_sandbox_destroy(PMTWindowsSandbox *sandbox) {
    if (!sandbox) return 0;
    if (sandbox->folder) CoTaskMemFree(sandbox->folder);
    if (sandbox->sid) FreeSid(sandbox->sid);
    // Nach dem letzten Job-Prozess kann Windows noch kurz Dateien im
    // Profil halten. Nur diese vorübergehende Sperre erneut versuchen.
    HRESULT status = DeleteAppContainerProfile(sandbox->name);
    for (unsigned attempt = 0; attempt < 8 &&
         (status == HRESULT_FROM_WIN32(ERROR_SHARING_VIOLATION) ||
          status == HRESULT_FROM_WIN32(ERROR_ACCESS_DENIED) ||
          status == HRESULT_FROM_WIN32(ERROR_DIR_NOT_EMPTY)); ++attempt) {
        Sleep(10u << attempt);
        status = DeleteAppContainerProfile(sandbox->name);
    }
    free(sandbox);
    return FAILED(status) ? (uint32_t)status : 0;
}

uint32_t pmt_windows_sandbox_grant_read(const PMTWindowsSandbox *sandbox, const uint16_t *path) {
    // Ausschließlich frische Kopien freigeben. Deren Medium-Integrität bleibt
    // erhalten; auf Quellen und auf die installierten Werkzeuge greifen wir
    // nur lesend zu, ohne ihre ACLs zu ändern.
    const int32_t kind = pmt_windows_path_kind(path);
    if (kind < 0) return ERROR_INVALID_NAME;
    HANDLE file = CreateFileW((const wchar_t *)path, READ_CONTROL | WRITE_DAC,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
        FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (file == INVALID_HANDLE_VALUE) return GetLastError();
    PACL old_acl = NULL, new_acl = NULL;
    PSECURITY_DESCRIPTOR descriptor = NULL;
    DWORD result = GetSecurityInfo(file, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION,
        NULL, NULL, &old_acl, NULL, &descriptor);
    if (result == ERROR_SUCCESS && old_acl == NULL) result = ERROR_INVALID_ACL;
    if (result == ERROR_SUCCESS) {
        EXPLICIT_ACCESSW access = {0};
        access.grfAccessPermissions = FILE_GENERIC_READ | FILE_GENERIC_EXECUTE;
        access.grfAccessMode = GRANT_ACCESS;
        access.grfInheritance = kind == PMT_WINDOWS_PATH_DIRECTORY
            ? SUB_CONTAINERS_AND_OBJECTS_INHERIT : NO_INHERITANCE;
        access.Trustee.TrusteeForm = TRUSTEE_IS_SID;
        access.Trustee.TrusteeType = TRUSTEE_IS_UNKNOWN;
        access.Trustee.ptstrName = (wchar_t *)sandbox->sid;
        result = SetEntriesInAclW(1, &access, old_acl, &new_acl);
    }
    if (result == ERROR_SUCCESS) {
        // SetSecurityInfo propagiert auf bestehenden Inhalt mit einem Handle,
        // das nicht mit MAXIMUM_ALLOWED geöffnet wurde.
        result = SetSecurityInfo(file, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION,
            NULL, NULL, new_acl, NULL);
    }
    if (new_acl) LocalFree(new_acl);
    if (descriptor) LocalFree(descriptor);
    CloseHandle(file);
    return result;
}

uint32_t pmt_windows_sandbox_create_work(const PMTWindowsSandbox *sandbox, const uint16_t *path) {
    if (!absolute_local_path((const wchar_t *)path)) return ERROR_INVALID_NAME;
    wchar_t *sid_string = NULL, *user_string = NULL;
    HANDLE token = NULL;
    union {
        TOKEN_USER header;
        BYTE bytes[sizeof(TOKEN_USER) + SECURITY_MAX_SID_SIZE];
    } user;
    DWORD size = 0;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return GetLastError();
    BOOL queried = GetTokenInformation(token, TokenUser, &user, sizeof(user), &size);
    DWORD result = queried ? ERROR_SUCCESS : GetLastError();
    CloseHandle(token);
    if (!queried) return result;
    if (!ConvertSidToStringSidW(user.header.User.Sid, &user_string)) return GetLastError();
    if (!ConvertSidToStringSidW(sandbox->sid, &sid_string)) {
        result = GetLastError();
        LocalFree(user_string);
        return result;
    }
    // Der Ordner im privaten Profil bekommt eine vererbbare Low-Markierung,
    // damit der Low-Integrity-Prozess dort auch eigene Dateien anlegen kann.
    wchar_t sddl[512];
    int written = swprintf(sddl, sizeof(sddl) / sizeof(*sddl),
        L"D:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;%ls)(A;OICI;0x1301ff;;;%ls)S:(ML;OICI;NW;;;LW)",
        user_string, sid_string);
    LocalFree(sid_string);
    LocalFree(user_string);
    if (written < 0) return ERROR_INVALID_PARAMETER;
    PSECURITY_DESCRIPTOR descriptor = NULL;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, SDDL_REVISION_1, &descriptor, NULL)) {
        return GetLastError();
    }
    SECURITY_ATTRIBUTES security = {sizeof(security), descriptor, FALSE};
    BOOL created = CreateDirectoryW((const wchar_t *)path, &security);
    result = created ? ERROR_SUCCESS : GetLastError();
    LocalFree(descriptor);
    return result;
}

static void close_handle(HANDLE *handle) {
    if (*handle && *handle != INVALID_HANDLE_VALUE) CloseHandle(*handle);
    *handle = NULL;
}

static BOOL capture_pipe(HANDLE *reader, HANDLE *writer, SECURITY_ATTRIBUTES *security) {
    return CreatePipe(reader, writer, security, 0) &&
        SetHandleInformation(*reader, HANDLE_FLAG_INHERIT, 0);
}

static int read_capture(
    HANDLE reader, PMTWindowsProcessCapture *capture, size_t *capacity, size_t limit, DWORD *size
) {
    *size = 0;
    if (!reader) return PMT_WINDOWS_PROCESS_OK;
    DWORD available = 0;
    if (!PeekNamedPipe(reader, NULL, 0, NULL, &available, NULL)) {
        return GetLastError() == ERROR_BROKEN_PIPE ? PMT_WINDOWS_PROCESS_OK : PMT_WINDOWS_PROCESS_FAILED;
    }
    if (available == 0) return PMT_WINDOWS_PROCESS_OK;
    if ((size_t)available > limit - capture->count) return PMT_WINDOWS_PROCESS_OUTPUT_LIMIT;
    const DWORD requested = available > 65536 ? 65536 : available;
    const size_t required = capture->count + requested;
    if (required > *capacity) {
        size_t next = *capacity > limit / 2 ? limit : *capacity * 2;
        if (required > next) next = required;
        uint8_t *replacement = realloc(capture->bytes, next);
        if (!replacement) {
            SetLastError(ERROR_OUTOFMEMORY);
            return PMT_WINDOWS_PROCESS_FAILED;
        }
        capture->bytes = replacement;
        *capacity = next;
    }
    if (!ReadFile(reader, capture->bytes + capture->count, requested, size, NULL)) {
        return GetLastError() == ERROR_BROKEN_PIPE ? PMT_WINDOWS_PROCESS_OK : PMT_WINDOWS_PROCESS_FAILED;
    }
    capture->count += *size;
    return PMT_WINDOWS_PROCESS_OK;
}

static wchar_t *make_environment(const PMTWindowsSandbox *sandbox, const wchar_t *tool_path) {
    wchar_t windows[MAX_PATH];
    UINT length = GetWindowsDirectoryW(windows, MAX_PATH);
    if (length == 0 || length >= MAX_PATH) return NULL;
    const wchar_t *keys[] = {
        L"APPDATA", L"DOTNET_EnableDiagnostics", L"HOME", L"LOCALAPPDATA", L"PATH",
        L"SystemRoot", L"TEMP", L"TMP", L"USERPROFILE", L"WINDIR"
    };
    const wchar_t *values[] = {
        sandbox->folder, L"0", sandbox->folder, sandbox->folder, tool_path,
        windows, sandbox->folder, sandbox->folder, sandbox->folder, windows
    };
    size_t count = 1;
    for (size_t i = 0; i < sizeof(keys) / sizeof(*keys); i++) {
        count += wcslen(keys[i]) + wcslen(values[i]) + 2;
    }
    wchar_t *environment = calloc(count, sizeof(*environment));
    if (!environment) return NULL;
    wchar_t *cursor = environment;
    for (size_t i = 0; i < sizeof(keys) / sizeof(*keys); i++) {
        size_t entry = wcslen(keys[i]) + wcslen(values[i]) + 2;
        swprintf(cursor, entry, L"%ls=%ls", keys[i], values[i]);
        cursor += entry;
    }
    return environment;
}

static BOOL verify_container(HANDLE process, PSID expected_sid) {
    HANDLE token = NULL;
    if (!OpenProcessToken(process, TOKEN_QUERY, &token)) return FALSE;
    DWORD is_container = 0, used = 0;
    union {
        TOKEN_APPCONTAINER_INFORMATION header;
        BYTE bytes[sizeof(TOKEN_APPCONTAINER_INFORMATION) + SECURITY_MAX_SID_SIZE];
    } info;
    TOKEN_GROUPS capabilities;
    BOOL valid = GetTokenInformation(token, TokenIsAppContainer, &is_container, sizeof(is_container), &used) &&
        is_container &&
        GetTokenInformation(token, TokenAppContainerSid, &info, sizeof(info), &used) &&
        info.header.TokenAppContainer && EqualSid(info.header.TokenAppContainer, expected_sid) &&
        GetTokenInformation(token, TokenCapabilities, &capabilities, sizeof(capabilities), &used) &&
        capabilities.GroupCount == 0;
    CloseHandle(token);
    return valid;
}

static DWORD terminate_job(HANDLE job) {
    if (!TerminateJobObject(job, ERROR_CANCELLED)) return GetLastError();
    // Die Job-Beendigung muss abgeschlossen sein, bevor Ergebnisse gelesen
    // oder Profil und temporäre Dateien entfernt werden.
    JOBOBJECT_BASIC_ACCOUNTING_INFORMATION info;
    for (;;) {
        if (!QueryInformationJobObject(job, JobObjectBasicAccountingInformation, &info, sizeof(info), NULL)) {
            return GetLastError();
        }
        if (info.ActiveProcesses == 0) return ERROR_SUCCESS;
        Sleep(1);
    }
}

int32_t pmt_windows_sandbox_run(
    const PMTWindowsSandbox *sandbox, const uint16_t *executable, const uint16_t *command_line,
    const uint16_t *directory, const uint16_t *environment_path, int32_t capture_output,
    size_t limit, PMTWindowsProcessShouldStop should_stop, void *context,
    PMTWindowsProcessResult *result
) {
    memset(result, 0, sizeof(*result));
    HANDLE job = NULL, in_reader = NULL, in_writer = NULL;
    HANDLE out_reader = NULL, out_writer = NULL, err_reader = NULL, err_writer = NULL;
    PROCESS_INFORMATION process = {0};
    STARTUPINFOEXW startup = {0};
    startup.StartupInfo.cb = sizeof(startup);
    SECURITY_ATTRIBUTES inheritable = {sizeof(inheritable), NULL, TRUE};
    SIZE_T attributes_size = 0;
    BOOL attributes_initialized = FALSE, job_finished = FALSE;
    size_t err_capacity = 0, out_capacity = 0;
    int32_t outcome = PMT_WINDOWS_PROCESS_FAILED;
    wchar_t *command = NULL, *environment = NULL;
    result->stage = "validate executable and working directory";
    result->native_error = ERROR_INVALID_PARAMETER;
    const wchar_t *exe = (const wchar_t *)executable;
    if (!pmt_windows_is_native_executable(executable) ||
        pmt_windows_path_kind(directory) != PMT_WINDOWS_PATH_DIRECTORY ||
        pmt_windows_path_kind(environment_path) != PMT_WINDOWS_PATH_DIRECTORY ||
        !limit || wcslen((const wchar_t *)command_line) > 32766) goto cleanup;

    result->native_error = 0;
    result->stage = "prepare isolated environment";
    command = _wcsdup((const wchar_t *)command_line);
    environment = make_environment(sandbox, (const wchar_t *)environment_path);
    if (!command || !environment) {
        result->native_error = ERROR_OUTOFMEMORY;
        goto cleanup;
    }
    result->stage = "create conversion job";
    job = CreateJobObjectW(NULL, NULL);
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION job_limits = {0};
    job_limits.BasicLimitInformation.LimitFlags =
        JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_ACTIVE_PROCESS;
    job_limits.BasicLimitInformation.ActiveProcessLimit = 16;
    if (!job || !SetInformationJobObject(job, JobObjectExtendedLimitInformation, &job_limits,
        sizeof(job_limits))) goto windows_error;

    result->stage = "prepare capture handles";
    if (!CreatePipe(&in_reader, &in_writer, &inheritable, 0)) goto windows_error;
    close_handle(&in_writer);
    if (!capture_pipe(&err_reader, &err_writer, &inheritable)) goto windows_error;
    if (capture_output) {
        if (!capture_pipe(&out_reader, &out_writer, &inheritable)) goto windows_error;
    } else {
        out_writer = CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
            &inheritable, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
        if (out_writer == INVALID_HANDLE_VALUE) goto windows_error;
    }
    HANDLE handles[] = {in_reader, out_writer, err_writer};
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startup.StartupInfo.hStdInput = in_reader;
    startup.StartupInfo.hStdOutput = out_writer;
    startup.StartupInfo.hStdError = err_writer;
    SECURITY_CAPABILITIES capabilities = {sandbox->sid, NULL, 0, 0};
    result->stage = "configure AppContainer and job attributes";
    InitializeProcThreadAttributeList(NULL, 3, 0, &attributes_size);
    if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || attributes_size == 0) goto windows_error;
    startup.lpAttributeList = malloc(attributes_size);
    if (!startup.lpAttributeList) {
        result->native_error = ERROR_OUTOFMEMORY;
        goto cleanup;
    }
    if (!InitializeProcThreadAttributeList(startup.lpAttributeList, 3, 0, &attributes_size)) goto windows_error;
    attributes_initialized = TRUE;
    if (!UpdateProcThreadAttribute(startup.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
            handles, sizeof(handles), NULL, NULL) ||
        !UpdateProcThreadAttribute(startup.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_SECURITY_CAPABILITIES,
            &capabilities, sizeof(capabilities), NULL, NULL) ||
        !UpdateProcThreadAttribute(startup.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_JOB_LIST,
            &job, sizeof(job), NULL, NULL)) goto windows_error;
    if (should_stop && should_stop(context)) {
        outcome = PMT_WINDOWS_PROCESS_STOPPED;
        goto cleanup;
    }
    result->stage = "start isolated conversion tool";
    if (!CreateProcessW(exe, command, NULL, NULL, TRUE,
        EXTENDED_STARTUPINFO_PRESENT | CREATE_SUSPENDED | CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT,
        environment, (const wchar_t *)directory, &startup.StartupInfo, &process)) goto windows_error;
    close_handle(&in_reader);
    close_handle(&out_writer);
    close_handle(&err_writer);
    BOOL belongs = FALSE;
    result->stage = "verify isolated conversion process";
    if (!verify_container(process.hProcess, sandbox->sid) ||
        !IsProcessInJob(process.hProcess, job, &belongs) || !belongs) {
        result->native_error = ERROR_ACCESS_DENIED;
        // Auch wenn die Job-Zuordnung wider Erwarten fehlt, läuft der noch
        // suspendierte Hauptprozess zu keinem Zeitpunkt unkontrolliert.
        TerminateProcess(process.hProcess, ERROR_ACCESS_DENIED);
        goto cleanup;
    }
    if (should_stop && should_stop(context)) {
        outcome = PMT_WINDOWS_PROCESS_STOPPED;
        goto cleanup;
    }
    if (ResumeThread(process.hThread) == (DWORD)-1) goto windows_error;

    result->stage = "supervise isolated conversion process";
    for (;;) {
        if (should_stop && should_stop(context)) {
            outcome = PMT_WINDOWS_PROCESS_STOPPED;
            goto cleanup;
        }
        DWORD waited = WaitForSingleObject(process.hProcess, 0);
        if (waited == WAIT_FAILED) goto windows_error;
        if (waited == WAIT_OBJECT_0 && !job_finished) {
            DWORD status;
            if (!GetExitCodeProcess(process.hProcess, &status)) goto windows_error;
            result->status = status;
            result->native_error = terminate_job(job);
            if (result->native_error) goto cleanup;
            job_finished = TRUE;
        }
        DWORD out_count = 0, err_count = 0;
        outcome = read_capture(out_reader, &result->output, &out_capacity, limit, &out_count);
        if (outcome != PMT_WINDOWS_PROCESS_OK) break;
        outcome = read_capture(err_reader, &result->error, &err_capacity, limit, &err_count);
        if (outcome != PMT_WINDOWS_PROCESS_OK) break;
        if (out_count == 0 && err_count == 0) {
            if (job_finished) break;
            Sleep(5);
        }
    }
    if (outcome != PMT_WINDOWS_PROCESS_FAILED) goto cleanup;

windows_error:
    outcome = PMT_WINDOWS_PROCESS_FAILED;
    result->native_error = GetLastError();
cleanup:
    if (process.hProcess && !job_finished) {
        DWORD termination_error = terminate_job(job);
        if (termination_error) {
            result->stage = "terminate isolated process job";
            result->native_error = termination_error;
            outcome = PMT_WINDOWS_PROCESS_FAILED;
            close_handle(&job);
        }
        WaitForSingleObject(process.hProcess, INFINITE);
    }
    close_handle(&process.hThread);
    close_handle(&process.hProcess);
    close_handle(&job);
    close_handle(&in_reader);
    close_handle(&in_writer);
    close_handle(&out_reader);
    close_handle(&out_writer);
    close_handle(&err_reader);
    close_handle(&err_writer);
    if (attributes_initialized) DeleteProcThreadAttributeList(startup.lpAttributeList);
    free(startup.lpAttributeList);
    free(command);
    free(environment);
    return outcome;
}

void pmt_windows_process_result_destroy(PMTWindowsProcessResult *result) {
    free(result->output.bytes);
    free(result->error.bytes);
    memset(result, 0, sizeof(*result));
}
