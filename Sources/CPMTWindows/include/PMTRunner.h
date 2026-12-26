#ifndef PMT_RUNNER_H
#define PMT_RUNNER_H

#include <stddef.h>
#include <stdint.h>

typedef struct PMTWindowsSandbox PMTWindowsSandbox;
typedef int32_t (*PMTWindowsProcessShouldStop)(void *);

typedef struct {
    uint8_t *bytes;
    size_t count;
} PMTWindowsProcessCapture;

typedef struct {
    uint32_t status;
    uint32_t native_error;
    const char *stage;
    PMTWindowsProcessCapture output;
    PMTWindowsProcessCapture error;
} PMTWindowsProcessResult;

enum {
    PMT_WINDOWS_PROCESS_OK = 0,
    PMT_WINDOWS_PROCESS_FAILED = 1,
    PMT_WINDOWS_PROCESS_STOPPED = 2,
    PMT_WINDOWS_PROCESS_OUTPUT_LIMIT = 3
};

enum {
    PMT_WINDOWS_PATH_INVALID = -1,
    PMT_WINDOWS_PATH_FILE = 1,
    PMT_WINDOWS_PATH_DIRECTORY = 2
};

/* Nur absolute Pfade auf lokalen, festen Laufwerken ohne Reparse Points. */
int32_t pmt_windows_path_kind(const uint16_t *path);
int32_t pmt_windows_is_native_executable(const uint16_t *path);
PMTWindowsSandbox *pmt_windows_sandbox_create(const uint16_t *name, uint32_t *native_error);
const uint16_t *pmt_windows_sandbox_folder(const PMTWindowsSandbox *sandbox);
uint32_t pmt_windows_sandbox_destroy(PMTWindowsSandbox *sandbox);
uint32_t pmt_windows_sandbox_grant_read(const PMTWindowsSandbox *sandbox, const uint16_t *path);
uint32_t pmt_windows_sandbox_create_work(const PMTWindowsSandbox *sandbox, const uint16_t *path);

int32_t pmt_windows_sandbox_run(
    const PMTWindowsSandbox *sandbox, const uint16_t *executable,
    const uint16_t *command_line, const uint16_t *directory, const uint16_t *environment_path,
    int32_t capture_output, size_t limit, PMTWindowsProcessShouldStop should_stop,
    void *context, PMTWindowsProcessResult *result);
void pmt_windows_process_result_destroy(PMTWindowsProcessResult *result);

#endif
