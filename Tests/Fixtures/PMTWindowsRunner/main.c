#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <windows.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <wchar.h>

static int write_file(const wchar_t *path) {
    HANDLE handle = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (handle == INVALID_HANDLE_VALUE) return 0;
    const char text[] = "isolated output";
    DWORD count = 0;
    int success = WriteFile(handle, text, sizeof(text) - 1, &count, NULL) && count == sizeof(text) - 1;
    CloseHandle(handle);
    return success;
}

static int read_file(const wchar_t *path) {
    HANDLE handle = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL, NULL);
    if (handle == INVALID_HANDLE_VALUE) return 0;
    CloseHandle(handle);
    return 1;
}

static int print_argument(const wchar_t *text) {
    int length = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text, -1, NULL, 0, NULL, NULL);
    if (length <= 0) return 0;
    char *utf8 = malloc((size_t)length);
    if (!utf8) return 0;
    int ok = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text, -1, utf8, length, NULL, NULL) == length;
    if (ok) {
        printf("%d:", length - 1);
        ok = fwrite(utf8, 1, (size_t)length - 1, stdout) == (size_t)length - 1;
    }
    free(utf8);
    return ok;
}

static int spawn_child(void) {
    wchar_t image[MAX_PATH];
    wchar_t command[MAX_PATH + 32];
    DWORD length = GetModuleFileNameW(NULL, image, MAX_PATH);
    if (length == 0 || length >= MAX_PATH ||
        swprintf(command, MAX_PATH + 32, L"\"%ls\" sleep", image) < 0) return 2;
    STARTUPINFOW startup = {0};
    startup.cb = sizeof(startup);
    PROCESS_INFORMATION process = {0};
    if (!CreateProcessW(image, command, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, NULL, &startup, &process)) {
        fprintf(stderr, "fixture child: %lu\n", (unsigned long)GetLastError());
        return 3;
    }
    printf("%lu", (unsigned long)process.dwProcessId);
    CloseHandle(process.hThread);
    CloseHandle(process.hProcess);
    return 0;
}

static int check_network(const wchar_t *port) {
    const unsigned long number = wcstoul(port, NULL, 10);
    if (number == 0 || number > USHRT_MAX) return 5;
    WSADATA data;
    if (WSAStartup(MAKEWORD(2, 2), &data) != 0) return 6;
    SOCKET connection = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    struct sockaddr_in address = {0};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons((u_short)number);
    int status = connect(connection, (const struct sockaddr *)&address, sizeof(address));
    int error = status == SOCKET_ERROR ? WSAGetLastError() : 0;
    closesocket(connection);
    WSACleanup();
    printf("%d", error);
    return 0;
}

int wmain(int argc, wchar_t **argv) {
    if (argc < 2) return 2;
    if (wcscmp(argv[1], L"args") == 0) {
        for (int i = 2; i < argc; i++) {
            if (!print_argument(argv[i])) return 2;
        }
        fputs("stderr", stderr);
        return 23;
    }
    if (wcscmp(argv[1], L"files") == 0 && argc == 5) {
        if (!write_file(argv[2])) return 2;
        if (read_file(argv[3]) || write_file(argv[3])) return 3;
        if (!read_file(argv[4]) || write_file(argv[4])) return 4;
        if (read_file(L"freigegeben.txt") || !write_file(L"freigegeben.txt")) return 5;
        return 0;
    }
    if (wcscmp(argv[1], L"overflow") == 0) {
        for (int i = 0; i < 4096; i++) {
            fputs("0123456789abcdef", stdout);
            fputs("0123456789abcdef", stderr);
        }
        return 0;
    }
    if (wcscmp(argv[1], L"sleep") == 0) {
        Sleep(30000);
        return 0;
    }
    if (wcscmp(argv[1], L"spawn") == 0) return spawn_child();
    if (wcscmp(argv[1], L"network") == 0 && argc == 3) return check_network(argv[2]);
    return 2;
}
