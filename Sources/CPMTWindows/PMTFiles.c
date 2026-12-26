#include "PMTFiles.h"

#ifdef _WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winternl.h>
#include <aclapi.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

typedef NTSTATUS (NTAPI *PMTNtCreateFile)(
    PHANDLE, ACCESS_MASK, POBJECT_ATTRIBUTES, PIO_STATUS_BLOCK, PLARGE_INTEGER, ULONG, ULONG,
    ULONG, ULONG, PVOID, ULONG);
typedef ULONG (NTAPI *PMTStatusToError)(NTSTATUS);
typedef NTSTATUS (NTAPI *PMTNtSetInformationFile)(
    HANDLE, PIO_STATUS_BLOCK, PVOID, ULONG, FILE_INFORMATION_CLASS);

static bool fail(uint32_t *error, DWORD code) {
    *error = code;
    return false;
}

static WCHAR upper_ascii(WCHAR character) {
    return character >= L'a' && character <= L'z' ? character - L'a' + L'A' : character;
}

// Der NT-Namensvergleich faltet je eine UTF-16-Einheit. Sprachabhängige
// Expansionen (z. B. İ zu i und kombinierendem Punkt) würden Namen verlieren.
void pmt_path_key(uint16_t *units, uintptr_t count) {
    typedef WCHAR (NTAPI *UpcaseChar)(WCHAR);
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    UpcaseChar upcase = ntdll ? (UpcaseChar)GetProcAddress(ntdll, "RtlUpcaseUnicodeChar") : NULL;
    for (uintptr_t i = 0; i < count; ++i) {
        WCHAR c = units[i];
        if (c == L'\\') c = L'/';
        units[i] = c < 128 || !upcase ? upper_ascii(c) : upcase(c);
    }
}

static bool is_device_name(const WCHAR *name) {
    size_t length = wcscspn(name, L".");
    while (length > 0 && name[length - 1] == L' ') {
        --length;
    }
    WCHAR stem[8] = {0};
    if (length >= sizeof(stem) / sizeof(*stem)) {
        return false;
    }
    for (size_t i = 0; i < length; ++i) {
        stem[i] = upper_ascii(name[i]);
    }
    if (wcscmp(stem, L"CON") == 0 || wcscmp(stem, L"PRN") == 0 ||
        wcscmp(stem, L"AUX") == 0 || wcscmp(stem, L"NUL") == 0 ||
        wcscmp(stem, L"CONIN$") == 0 || wcscmp(stem, L"CONOUT$") == 0) {
        return true;
    }
    WCHAR digit = stem[3];
    return length == 4 && (wcsncmp(stem, L"COM", 3) == 0 || wcsncmp(stem, L"LPT", 3) == 0) &&
        ((digit >= L'0' && digit <= L'9') || digit == 0x00b9 || digit == 0x00b2 || digit == 0x00b3);
}

bool pmt_valid_component(const uint16_t *name) {
    const WCHAR *wide = (const WCHAR *)name;
    size_t count = wcslen(wide);
    if (count == 0 || count > 255 || wide[count - 1] == L'.' || wide[count - 1] == L' ' ||
        is_device_name(wide)) {
        return false;
    }
    for (size_t i = 0; i < count; ++i) {
        if (wide[i] < 32 || wcschr(L"<>:\"/\\|?*", wide[i])) {
            return false;
        }
    }
    return true;
}

static HANDLE checked_handle(HANDLE handle, uint32_t *error) {
    FILE_ATTRIBUTE_TAG_INFO tag;
    if (GetFileType(handle) != FILE_TYPE_DISK) {
        CloseHandle(handle);
        fail(error, ERROR_NOT_SUPPORTED);
        return NULL;
    }
    if (!GetFileInformationByHandleEx(handle, FileAttributeTagInfo, &tag, sizeof(tag))) {
        DWORD code = GetLastError();
        CloseHandle(handle);
        fail(error, code);
        return NULL;
    }
    if (tag.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) {
        CloseHandle(handle);
        fail(error, ERROR_REPARSE_TAG_INVALID);
        return NULL;
    }
    return handle;
}

static const ACCESS_MASK directory_read = FILE_LIST_DIRECTORY | FILE_TRAVERSE | FILE_READ_ATTRIBUTES;
static const ACCESS_MASK directory_write = FILE_ADD_FILE | FILE_ADD_SUBDIRECTORY;

// Werte aus NtCreateFile. Windows SDK und WDK exportieren unterschiedliche Teilmengen.
enum {
    pmt_file_open = 1,
    pmt_file_create = 2,
    pmt_file_directory = 0x00000001,
    pmt_file_non_directory = 0x00000040,
    pmt_file_synchronous = 0x00000020,
    pmt_file_delete_on_close = 0x00001000,
    pmt_file_reparse = 0x00200000,
    pmt_object_case_insensitive = 0x00000040,
};

static HANDLE open_native(HANDLE parent, const WCHAR *name, ACCESS_MASK access,
                          ULONG share, ULONG disposition, ULONG options,
                          PSECURITY_DESCRIPTOR security, uint32_t *error) {
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    PMTNtCreateFile create = (PMTNtCreateFile)GetProcAddress(ntdll, "NtCreateFile");
    PMTStatusToError to_error = (PMTStatusToError)GetProcAddress(ntdll, "RtlNtStatusToDosError");
    if (!create || !to_error) {
        fail(error, ERROR_CALL_NOT_IMPLEMENTED);
        return NULL;
    }
    USHORT length = (USHORT)(wcslen(name) * sizeof(WCHAR));
    UNICODE_STRING path = {length, length, (PWSTR)name};
    OBJECT_ATTRIBUTES object = {sizeof(object), parent, &path, pmt_object_case_insensitive, security, NULL};
    HANDLE handle = NULL;
    IO_STATUS_BLOCK status_block;
    NTSTATUS status = create(&handle, access | SYNCHRONIZE, &object, &status_block, NULL,
        FILE_ATTRIBUTE_NORMAL, share, disposition,
        options | pmt_file_reparse | pmt_file_synchronous, NULL, 0);
    if (status < 0) {
        fail(error, to_error(status));
        return NULL;
    }
    return checked_handle(handle, error);
}

static bool is_device_number(const WCHAR *name, const WCHAR *prefix) {
    size_t length = wcslen(prefix);
    return wcsncmp(name, prefix, length) == 0 && name[length] &&
        name[length + wcsspn(name + length, L"0123456789")] == 0;
}

void *pmt_open_drive(uint16_t drive, bool writable, uint32_t *error) {
    if (upper_ascii(drive) < L'A' || upper_ascii(drive) > L'Z') {
        fail(error, ERROR_INVALID_DRIVE);
        return NULL;
    }
    const WCHAR letter[] = {drive, L':', 0};
    WCHAR device[32768];
    if (!QueryDosDeviceW(letter, device, sizeof(device) / sizeof(*device))) {
        fail(error, GetLastError());
        return NULL;
    }
    // SUBST, Netzlaufwerke und beliebige Geräte werden hier ausgeschlossen,
    // bevor die Wurzel geöffnet wird. Der native Pfad bindet das überprüfte
    // Gerät auch dann, wenn sich die DOS-Laufwerkszuordnung danach ändert.
    if (!is_device_number(device, L"\\Device\\HarddiskVolume") &&
        !is_device_number(device, L"\\Device\\CdRom") &&
        !is_device_number(device, L"\\Device\\Floppy")) {
        fail(error, ERROR_NOT_SUPPORTED);
        return NULL;
    }
    size_t count = wcslen(device);
    if (count + 2 > sizeof(device) / sizeof(*device)) {
        fail(error, ERROR_FILENAME_EXCED_RANGE);
        return NULL;
    }
    device[count] = L'\\';
    device[count + 1] = L'\0';
    return open_native(NULL, device, directory_read | (writable ? directory_write : 0),
        FILE_SHARE_READ | FILE_SHARE_WRITE, pmt_file_open, pmt_file_directory, NULL, error);
}

static HANDLE open_child(HANDLE parent, const uint16_t *name, ACCESS_MASK access,
                         ULONG share, ULONG disposition, ULONG options,
                         PSECURITY_DESCRIPTOR security, uint32_t *error) {
    if (!pmt_valid_component(name)) {
        fail(error, ERROR_INVALID_NAME);
        return NULL;
    }
    return open_native(parent, (const WCHAR *)name, access, share, disposition, options, security, error);
}

void *pmt_open_directory(void *parent, const uint16_t *name, bool writable, uint32_t *error) {
    return open_child(parent, name, directory_read | (writable ? directory_write : 0),
        FILE_SHARE_READ | FILE_SHARE_WRITE, pmt_file_open, pmt_file_directory, NULL, error);
}

void *pmt_open_read(void *parent, const uint16_t *name, bool allowReplacement, uint32_t *error) {
    ULONG share = FILE_SHARE_READ | FILE_SHARE_WRITE;
    if (allowReplacement) {
        share |= FILE_SHARE_DELETE;
    }
    return open_child(parent, name, FILE_READ_DATA | FILE_READ_ATTRIBUTES,
        share, pmt_file_open, allowReplacement ? pmt_file_non_directory : 0, NULL, error);
}

void *pmt_create_directory(void *parent, const uint16_t *name, uint32_t *error) {
    HANDLE token;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) {
        fail(error, GetLastError());
        return NULL;
    }
    DWORD size = 0;
    GetTokenInformation(token, TokenUser, NULL, 0, &size);
    TOKEN_USER *user = malloc(size);
    if (!user || !GetTokenInformation(token, TokenUser, user, size, &size)) {
        fail(error, user ? GetLastError() : ERROR_NOT_ENOUGH_MEMORY);
        free(user);
        CloseHandle(token);
        return NULL;
    }
    CloseHandle(token);
    BYTE system_sid[SECURITY_MAX_SID_SIZE];
    size = sizeof(system_sid);
    if (!CreateWellKnownSid(WinLocalSystemSid, NULL, system_sid, &size)) {
        fail(error, GetLastError());
        free(user);
        return NULL;
    }
    EXPLICIT_ACCESS_W access[2] = {0};
    for (size_t i = 0; i < 2; ++i) {
        access[i].grfAccessPermissions = FILE_ALL_ACCESS;
        access[i].grfAccessMode = SET_ACCESS;
        access[i].grfInheritance = SUB_CONTAINERS_AND_OBJECTS_INHERIT;
        access[i].Trustee.TrusteeForm = TRUSTEE_IS_SID;
        access[i].Trustee.TrusteeType = TRUSTEE_IS_USER;
        access[i].Trustee.ptstrName = (PWSTR)(i == 0 ? user->User.Sid : system_sid);
    }
    PACL acl = NULL;
    DWORD code = SetEntriesInAclW(2, access, NULL, &acl);
    free(user);
    if (code != ERROR_SUCCESS) {
        fail(error, code);
        return NULL;
    }
    SECURITY_DESCRIPTOR security;
    HANDLE handle = NULL;
    if (InitializeSecurityDescriptor(&security, SECURITY_DESCRIPTOR_REVISION) &&
        SetSecurityDescriptorDacl(&security, TRUE, acl, FALSE) &&
        SetSecurityDescriptorControl(&security, SE_DACL_PROTECTED, SE_DACL_PROTECTED)) {
        handle = open_child(parent, name, directory_read | directory_write,
            FILE_SHARE_READ | FILE_SHARE_WRITE, pmt_file_create, pmt_file_directory, &security, error);
    } else {
        fail(error, GetLastError());
    }
    LocalFree(acl);
    return handle;
}

// Ein bestehender Sammelordner ist nur dann verwendbar, wenn er dieselbe
// geschützte Benutzer- und System-ACL wie eine frische private Kopie hat.
static bool private_directory(HANDLE directory, PSID user) {
    PSECURITY_DESCRIPTOR descriptor = NULL;
    PSID owner = NULL;
    PACL acl = NULL;
    DWORD result = GetSecurityInfo(directory, SE_FILE_OBJECT,
        OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION, &owner, NULL, &acl, NULL, &descriptor);
    if (result != ERROR_SUCCESS) return false;
    SECURITY_DESCRIPTOR_CONTROL control;
    DWORD revision;
    bool valid = owner && EqualSid(owner, user) && acl && acl->AceCount == 2 &&
        GetSecurityDescriptorControl(descriptor, &control, &revision) && (control & SE_DACL_PROTECTED);
    bool has_user = false, has_system = false;
    for (DWORD i = 0; valid && i < 2; i++) {
        ACCESS_ALLOWED_ACE *ace = NULL;
        valid = GetAce(acl, i, (void **)&ace) && ace->Header.AceType == ACCESS_ALLOWED_ACE_TYPE &&
            ace->Header.AceFlags == (CONTAINER_INHERIT_ACE | OBJECT_INHERIT_ACE) &&
            ace->Mask == FILE_ALL_ACCESS;
        if (valid) {
            if (EqualSid(&ace->SidStart, user)) has_user = true;
            if (IsWellKnownSid(&ace->SidStart, WinLocalSystemSid)) has_system = true;
        }
    }
    LocalFree(descriptor);
    return valid && has_user && has_system;
}

void *pmt_open_private_directory(void *parent, const uint16_t *name, uint32_t *error) {
    HANDLE directory = open_child(parent, name, directory_read | directory_write | READ_CONTROL,
        FILE_SHARE_READ | FILE_SHARE_WRITE, pmt_file_open, pmt_file_directory, NULL, error);
    if (!directory) return NULL;
    HANDLE token;
    union { TOKEN_USER record; BYTE bytes[sizeof(TOKEN_USER) + SECURITY_MAX_SID_SIZE]; } user;
    DWORD size = sizeof(user);
    if (OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) {
        BOOL queried = GetTokenInformation(token, TokenUser, &user, size, &size);
        CloseHandle(token);
        if (queried && private_directory(directory, user.record.User.Sid)) return directory;
    }
    CloseHandle(directory);
    fail(error, ERROR_ACCESS_DENIED);
    return NULL;
}

void *pmt_open_image(void *parent, const uint16_t *name, bool shareDelete, uint32_t *error) {
    return open_child(parent, name, FILE_READ_DATA | FILE_READ_ATTRIBUTES | DELETE,
        FILE_SHARE_READ | (shareDelete ? FILE_SHARE_DELETE : 0), pmt_file_open, pmt_file_non_directory, NULL, error);
}

void *pmt_create_file(void *parent, const uint16_t *name, uint32_t *error) {
    return open_child(parent, name, FILE_WRITE_DATA | FILE_READ_ATTRIBUTES | DELETE,
        0, pmt_file_create, pmt_file_non_directory, NULL, error);
}

void *pmt_create_lock(void *parent, const uint16_t *name, uint32_t *error) {
    // Schon beim exklusiven Anlegen die Freigabe nach Prozessabbruch festlegen.
    return open_child(parent, name, FILE_READ_ATTRIBUTES | DELETE, 0, pmt_file_create,
        pmt_file_non_directory | pmt_file_delete_on_close, NULL, error);
}

bool pmt_delete_file(void *parent, const uint16_t *name, uint32_t *error) {
    HANDLE handle = open_child(parent, name, FILE_READ_ATTRIBUTES | DELETE,
        0, pmt_file_open, pmt_file_non_directory, NULL, error);
    if (!handle) return false;
    FILE_DISPOSITION_INFO disposition = {TRUE};
    BOOL removed = SetFileInformationByHandle(handle, FileDispositionInfo, &disposition, sizeof(disposition));
    if (!removed) *error = GetLastError();
    CloseHandle(handle);
    return removed != FALSE;
}

// Nur für eigene Kopien im privaten Laufzeitverzeichnis. Nach dem
// Prozessende kann die Windows-Emulation noch das Abbild der EXE halten.
// POSIX_SEMANTICS entfernt den Namen auch bei ausstehendem Abbildungsabbau.
bool pmt_unlink_copy(void *parent, const uint16_t *name, bool directory, uint32_t *error) {
    HANDLE handle = open_child(parent, name, FILE_READ_ATTRIBUTES | DELETE,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, pmt_file_open,
        directory ? pmt_file_directory : pmt_file_non_directory, NULL, error);
    if (!handle) return false;
    bool removed = pmt_remove_image(handle);
    if (!removed) *error = GetLastError();
    CloseHandle(handle);
    return removed;
}

bool pmt_remove_image(void *handle) {
    FILE_DISPOSITION_INFO_EX info = {FILE_DISPOSITION_FLAG_DELETE | FILE_DISPOSITION_FLAG_POSIX_SEMANTICS};
    BOOL removed = SetFileInformationByHandle(handle, FileDispositionInfoEx, &info, sizeof(info));
    if (!removed) {
        FILE_DISPOSITION_INFO normal = {TRUE};
        removed = SetFileInformationByHandle(handle, FileDispositionInfo, &normal, sizeof(normal));
    }
    return removed != FALSE;
}

void pmt_close_file(void *handle) {
    CloseHandle(handle);
}

bool pmt_file_info(void *handle, PMTFileInfo *info, uint32_t *error) {
    FILE_ID_INFO id;
    FILE_STANDARD_INFO standard;
    FILE_ATTRIBUTE_TAG_INFO tag;
    if (!GetFileInformationByHandleEx(handle, FileIdInfo, &id, sizeof(id)) ||
        !GetFileInformationByHandleEx(handle, FileStandardInfo, &standard, sizeof(standard)) ||
        !GetFileInformationByHandleEx(handle, FileAttributeTagInfo, &tag, sizeof(tag))) {
        return fail(error, GetLastError());
    }
    info->volume = id.VolumeSerialNumber;
    memcpy(info->identifier, id.FileId.Identifier, sizeof(info->identifier));
    info->st_size = standard.EndOfFile.QuadPart;
    info->st_nlink = standard.NumberOfLinks;
    info->attributes = tag.FileAttributes;
    return true;
}

bool pmt_info_is_directory(PMTFileInfo info) {
    return (info.attributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
}

bool pmt_same_file(PMTFileInfo a, PMTFileInfo b) {
    return a.volume == b.volume && memcmp(a.identifier, b.identifier, sizeof(a.identifier)) == 0;
}

bool pmt_error_exists(uint32_t error) {
    return error == ERROR_ALREADY_EXISTS || error == ERROR_FILE_EXISTS;
}

bool pmt_error_missing(uint32_t error) {
    return error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND || error == ERROR_INVALID_DRIVE;
}

bool pmt_read_at(void *handle, void *buffer, uint32_t length, int64_t offset, uint32_t *read, uint32_t *error) {
    OVERLAPPED position = {0};
    position.Offset = (DWORD)offset;
    position.OffsetHigh = (DWORD)((uint64_t)offset >> 32);
    DWORD amount;
    if (!ReadFile(handle, buffer, length, &amount, &position)) {
        DWORD code = GetLastError();
        if (code != ERROR_HANDLE_EOF) {
            return fail(error, code);
        }
        amount = 0;
    }
    *read = amount;
    return true;
}

bool pmt_write(void *handle, const void *buffer, uint32_t length, uint32_t *written, uint32_t *error) {
    DWORD amount;
    if (!WriteFile(handle, buffer, length, &amount, NULL)) {
        return fail(error, GetLastError());
    }
    *written = amount;
    return true;
}

bool pmt_flush_file(void *handle, uint32_t *error) {
    if (!FlushFileBuffers(handle)) {
        return fail(error, GetLastError());
    }
    return true;
}

void pmt_discard_file(void *handle) {
    FILE_DISPOSITION_INFO disposition = {TRUE};
    SetFileInformationByHandle(handle, FileDispositionInfo, &disposition, sizeof(disposition));
}

static bool rename_handle(HANDLE source, HANDLE targetParent, const uint16_t *targetName,
                          bool replace, uint32_t *error) {
    size_t length = wcslen((const WCHAR *)targetName) * sizeof(WCHAR);
    DWORD size = (DWORD)(sizeof(FILE_RENAME_INFO) + length);
    FILE_RENAME_INFO *info = calloc(1, size);
    if (!info) {
        return fail(error, ERROR_NOT_ENOUGH_MEMORY);
    }
    // SetFileInformationByHandle lehnt ein Ziel relativ zu RootDirectory
    // ab. Die native Schnittstelle behält die Bindung an das geprüfte
    // Verzeichnis bei, auch wenn zwischenzeitlich ein Pfad umgeleitet wird.
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    PMTNtSetInformationFile set_information = ntdll
        ? (PMTNtSetInformationFile)GetProcAddress(ntdll, "NtSetInformationFile") : NULL;
    PMTStatusToError to_error = ntdll
        ? (PMTStatusToError)GetProcAddress(ntdll, "RtlNtStatusToDosError") : NULL;
    if (!set_information || !to_error) {
        free(info);
        return fail(error, ERROR_CALL_NOT_IMPLEMENTED);
    }
    FILE_INFORMATION_CLASS kind = (FILE_INFORMATION_CLASS)10; // FileRenameInformation
    if (replace) {
        // FileRenameInfoEx mit REPLACE_IF_EXISTS und POSIX_SEMANTICS lässt
        // alte Lesehandles weiter auf die bisherige Datei zeigen.
        const DWORD flags = 0x00000001 | 0x00000002;
        memcpy(info, &flags, sizeof(flags));
        kind = (FILE_INFORMATION_CLASS)65; // FileRenameInformationEx
    }
    info->RootDirectory = targetParent;
    info->FileNameLength = (DWORD)length;
    memcpy(info->FileName, targetName, length);
    IO_STATUS_BLOCK status_block;
    NTSTATUS status = set_information(source, &status_block, info, size, kind);
    free(info);
    if (status < 0) {
        return fail(error, to_error(status));
    }
    return true;
}

bool pmt_move_image(void *handle, void *targetParent, const uint16_t *targetName, uint32_t *error) {
    if (!pmt_valid_component(targetName)) return fail(error, ERROR_INVALID_NAME);
    return rename_handle(handle, targetParent, targetName, false, error);
}

bool pmt_rename(void *sourceParent, const uint16_t *sourceName, void *targetParent,
                const uint16_t *targetName, bool replace, uint32_t *error) {
    if (!pmt_valid_component(targetName)) {
        return fail(error, ERROR_INVALID_NAME);
    }
    HANDLE source = open_child(sourceParent, sourceName, DELETE | FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ | FILE_SHARE_WRITE, pmt_file_open, 0, NULL, error);
    if (!source) {
        return false;
    }
    bool success = rename_handle(source, targetParent, targetName, replace, error);
    CloseHandle(source);
    return success;
}

struct PMTDirectoryListing {
    HANDLE handle;
    FILE_ID_EXTD_DIR_INFO *next;
    bool started;
    // FILE_ID_EXTD_DIR_INFO verlangt eine an acht Bytes ausgerichtete Adresse.
    uint64_t buffer[8192];
};

PMTDirectoryListing *pmt_directory_listing(void *handle) {
    PMTDirectoryListing *listing = calloc(1, sizeof(*listing));
    if (listing) {
        listing->handle = handle;
    }
    return listing;
}

void pmt_close_directory_listing(PMTDirectoryListing *listing) {
    free(listing);
}

int pmt_next_directory_entry(PMTDirectoryListing *listing, const uint16_t **name,
                             int *nameLength, uint32_t *attributes,
                             const uint8_t **identifier, uint32_t *error) {
    if (!listing->next) {
        FILE_INFO_BY_HANDLE_CLASS kind = listing->started ? FileIdExtdDirectoryInfo : FileIdExtdDirectoryRestartInfo;
        if (!GetFileInformationByHandleEx(listing->handle, kind, listing->buffer, sizeof(listing->buffer))) {
            DWORD code = GetLastError();
            if (code == ERROR_NO_MORE_FILES) {
                return 0;
            }
            fail(error, code);
            return -1;
        }
        listing->started = true;
        listing->next = (FILE_ID_EXTD_DIR_INFO *)listing->buffer;
    }
    FILE_ID_EXTD_DIR_INFO *entry = listing->next;
    listing->next = entry->NextEntryOffset ? (FILE_ID_EXTD_DIR_INFO *)((BYTE *)entry + entry->NextEntryOffset) : NULL;
    *name = (const uint16_t *)entry->FileName;
    *nameLength = (int)(entry->FileNameLength / sizeof(WCHAR));
    *attributes = entry->FileAttributes;
    *identifier = entry->FileId.Identifier;
    return 1;
}

bool pmt_matches_entry(PMTFileInfo info, const uint8_t *identifier) {
    return memcmp(info.identifier, identifier, sizeof(info.identifier)) == 0;
}

bool pmt_entry_is_ignored(uint32_t attributes) {
    return (attributes & (FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM | FILE_ATTRIBUTE_REPARSE_POINT)) != 0;
}

bool pmt_entry_is_directory(uint32_t attributes) {
    return (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
}

bool pmt_entry_is_reparse(uint32_t attributes) {
    return (attributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0;
}
#endif
