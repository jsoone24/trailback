#ifndef CVOLUMEID_H
#define CVOLUMEID_H

#include <stddef.h>

/// Windows only (empty elsewhere). Who a folder is, apart from where it is now: the volume's GUID, the folder's file id
/// on that volume (hex) and the volume's root path (UTF-8). Returns 0 when found. A drive letter changes, a folder moves
/// inside its volume: these two keep naming the same folder.
int cvolumeid_identity(const char *path, char *volume, size_t volume_size, char *file_id, size_t file_id_size,
                       char *root, size_t root_size);

/// The volumes mounted at a drive letter, one per line "volume-guid<TAB>root\n", UTF-8. Returns the length written, or -1.
int cvolumeid_mounts(char *out, size_t size);

/// The roots ("X:\\") of the fixed and removable drives that are not the startup drive, one per line, UTF-8; network, optical
/// and RAM drives are left out. Returns the length written, or -1. Nothing on the drives is touched.
int cvolumeid_local_drives(char *out, size_t size);

/// The path now of the file or folder with this id (hex) on the volume at `root`, UTF-8; 0 when found.
int cvolumeid_path_by_id(const char *root, const char *file_id, char *out, size_t size);

/// Windows only. 1 when the file is a cloud placeholder (OneDrive and the like: its bytes are not on this disk, and
/// reading them starts a download), 0 when it is here, -1 when the attributes cannot be read. Never reads the contents.
int cvolumeid_is_cloud_placeholder(const char *path);
/// File attributes (GetFileAttributesW) without opening the file, or -1.
long long cvolumeid_file_attributes(const char *path);

/// Windows only. Size (bytes), modification time (seconds since 1970) and kind of a file or folder, read with the wide
/// call and the long-path prefix, so a share (a UNC share) and a name ending in a dot or space answer too. 0 when found;
/// *is_directory is 1 for a folder.
int cvolumeid_file_info(const char *path, long long *size, long long *modified, int *is_directory);

/// Windows only. The same one GetFileAttributesExW call, with the modification time as it comes (100-nanosecond ticks since
/// 1601) and the attribute bits. 0 when found.
int cvolumeid_file_stat(const char *path, long long *size, long long *ticks, unsigned int *attributes);

/// Windows only. Every entry of a folder (not "." or ".."), from one FindFirstFileEx/FindNextFile pass, as lines of
/// "name<TAB>size<TAB>ticks<TAB>attributes" (UTF-8 name, last-write time in 100-nanosecond ticks since 1601). 0 when listed.
/// Free `*out` with `cvolumeid_free`.
int cvolumeid_list_dir(const char *dir, char **out, size_t *length);
void cvolumeid_free(void *pointer);

/// Windows only. Whether a program on this computer listens on the TCP port of 127.0.0.1: 1 yes, 0 no (refused, or no
/// answer within `milliseconds`), -1 when it could not be asked. Nothing is sent.
int cvolumeid_loopback_listening(unsigned short port, int milliseconds);

#endif
