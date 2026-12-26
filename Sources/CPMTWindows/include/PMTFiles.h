#ifndef PMT_FILES_H
#define PMT_FILES_H

#include <stdbool.h>
#include <stdint.h>

#ifdef _WIN32

typedef struct {
    int64_t st_size;
    uint32_t st_nlink;
    uint32_t attributes;
    uint64_t volume;
    uint8_t identifier[16];
} PMTFileInfo;

typedef struct PMTDirectoryListing PMTDirectoryListing;

bool pmt_valid_component(const uint16_t *name);
void pmt_path_key(uint16_t *units, uintptr_t count);
void *pmt_open_drive(uint16_t drive, bool writable, uint32_t *error);
void *pmt_open_directory(void *parent, const uint16_t *name, bool writable, uint32_t *error);
void *pmt_open_read(void *parent, const uint16_t *name, bool allowReplacement, uint32_t *error);
void *pmt_create_directory(void *parent, const uint16_t *name, uint32_t *error);
void *pmt_open_private_directory(void *parent, const uint16_t *name, uint32_t *error);
void *pmt_open_image(void *parent, const uint16_t *name, bool shareDelete, uint32_t *error);
bool pmt_remove_image(void *handle);
bool pmt_move_image(void *handle, void *targetParent, const uint16_t *targetName, uint32_t *error);
void *pmt_create_file(void *parent, const uint16_t *name, uint32_t *error);
void *pmt_create_lock(void *parent, const uint16_t *name, uint32_t *error);
bool pmt_delete_file(void *parent, const uint16_t *name, uint32_t *error);
bool pmt_unlink_copy(void *parent, const uint16_t *name, bool directory, uint32_t *error);
void pmt_close_file(void *handle);
bool pmt_file_info(void *handle, PMTFileInfo *info, uint32_t *error);
bool pmt_info_is_directory(PMTFileInfo info);
bool pmt_same_file(PMTFileInfo a, PMTFileInfo b);
bool pmt_error_exists(uint32_t error);
bool pmt_error_missing(uint32_t error);
bool pmt_read_at(void *handle, void *buffer, uint32_t length, int64_t offset, uint32_t *read, uint32_t *error);
bool pmt_write(void *handle, const void *buffer, uint32_t length, uint32_t *written, uint32_t *error);
bool pmt_flush_file(void *handle, uint32_t *error);
void pmt_discard_file(void *handle);
bool pmt_rename(void *sourceParent, const uint16_t *sourceName, void *targetParent,
                const uint16_t *targetName, bool replace, uint32_t *error);
PMTDirectoryListing *pmt_directory_listing(void *handle);
void pmt_close_directory_listing(PMTDirectoryListing *listing);
/* 1 = Eintrag, 0 = Ende, -1 = Fehler. Name und ID bleiben bis zum nächsten Aufruf gültig. */
int pmt_next_directory_entry(PMTDirectoryListing *listing, const uint16_t **name,
                             int *nameLength, uint32_t *attributes,
                             const uint8_t **identifier, uint32_t *error);
bool pmt_matches_entry(PMTFileInfo info, const uint8_t *identifier);
bool pmt_entry_is_ignored(uint32_t attributes);
bool pmt_entry_is_directory(uint32_t attributes);
bool pmt_entry_is_reparse(uint32_t attributes);

#endif
#endif
