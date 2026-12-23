#ifdef _WIN32
#include "cvolumeid.h"
#include <winsock2.h>
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <wctype.h>

static int to_wide(const char *utf8, wchar_t *out, int count) {
    return MultiByteToWideChar(CP_UTF8, 0, utf8, -1, out, count) > 0;
}
static int to_utf8(const wchar_t *wide, char *out, size_t size) {
    return WideCharToMultiByte(CP_UTF8, 0, wide, -1, out, (int)size, NULL, NULL) > 0;
}

/// "\\?\Volume{GUID}\" -> "GUID" ; anything else (a network share) is returned whole.
static void guid_of(const wchar_t *name, char *volume, size_t size) {
    const wchar_t *open = wcschr(name, L'{'), *close = wcschr(name, L'}');
    wchar_t guid[64] = {0};
    if (open && close && close > open && (size_t)(close - open) < 62) {
        wcsncpy(guid, open + 1, (size_t)(close - open - 1));
        to_utf8(guid, volume, size);
    } else {
        to_utf8(name, volume, size);
    }
}

int cvolumeid_identity(const char *path, char *volume, size_t volume_size, char *file_id, size_t file_id_size,
                       char *root, size_t root_size) {
    wchar_t wide[32768], rootw[MAX_PATH + 1], name[MAX_PATH + 1];
    if (!to_wide(path, wide, 32768)) return -1;
    HANDLE handle = CreateFileW(wide, 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
                                FILE_FLAG_BACKUP_SEMANTICS, NULL);
    if (handle == INVALID_HANDLE_VALUE) return -1;
    BY_HANDLE_FILE_INFORMATION info;
    BOOL got = GetFileInformationByHandle(handle, &info);
    CloseHandle(handle);
    if (!got) return -1;
    snprintf(file_id, file_id_size, "%08lx%08lx", (unsigned long)info.nFileIndexHigh, (unsigned long)info.nFileIndexLow);
    if (!GetVolumePathNameW(wide, rootw, MAX_PATH)) return -1;
    to_utf8(rootw, root, root_size);
    if (GetVolumeNameForVolumeMountPointW(rootw, name, MAX_PATH)) guid_of(name, volume, volume_size);
    else to_utf8(rootw, volume, volume_size);
    return 0;
}

int cvolumeid_mounts(char *out, size_t size) {
    DWORD letters = GetLogicalDrives();
    size_t used = 0;
    if (size == 0) return -1;
    out[0] = 0;
    for (int i = 0; i < 26; i++) {
        if (!(letters & (1u << i))) continue;
        wchar_t rootw[4] = { (wchar_t)(L'A' + i), L':', L'\\', 0 }, name[MAX_PATH + 1];
        if (!GetVolumeNameForVolumeMountPointW(rootw, name, MAX_PATH)) continue;
        char guid[128] = {0}, root[16] = {0};
        guid_of(name, guid, sizeof guid);
        to_utf8(rootw, root, sizeof root);
        int wrote = snprintf(out + used, size - used, "%s\t%s\n", guid, root);
        if (wrote < 0 || (size_t)wrote >= size - used) break;
        used += (size_t)wrote;
    }
    return (int)used;
}

int cvolumeid_local_drives(char *out, size_t size) {
    DWORD letters = GetLogicalDrives();
    wchar_t system[MAX_PATH + 1] = {0};
    wchar_t startup = 0;
    size_t used = 0;
    if (size == 0) return -1;
    out[0] = 0;
    if (GetSystemDirectoryW(system, MAX_PATH) >= 2 && system[1] == L':') startup = towupper(system[0]);
    for (int i = 0; i < 26; i++) {
        if (!(letters & (1u << i))) continue;
        wchar_t letter = (wchar_t)(L'A' + i);
        wchar_t rootw[4] = { letter, L':', L'\\', 0 };
        UINT kind;
        if (letter == startup) continue;
        kind = GetDriveTypeW(rootw);
        if (kind != DRIVE_FIXED && kind != DRIVE_REMOVABLE) continue;
        {
            char root[16] = {0};
            int wrote;
            to_utf8(rootw, root, sizeof root);
            wrote = snprintf(out + used, size - used, "%s\n", root);
            if (wrote < 0 || (size_t)wrote >= size - used) break;
            used += (size_t)wrote;
        }
    }
    return (int)used;
}

int cvolumeid_path_by_id(const char *root, const char *file_id, char *out, size_t size) {
    wchar_t rootw[MAX_PATH + 1], final_path[32768];
    if (!to_wide(root, rootw, MAX_PATH)) return -1;
    HANDLE volume = CreateFileW(rootw, 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
                                FILE_FLAG_BACKUP_SEMANTICS, NULL);
    if (volume == INVALID_HANDLE_VALUE) return -1;
    FILE_ID_DESCRIPTOR descriptor;
    memset(&descriptor, 0, sizeof descriptor);
    descriptor.dwSize = sizeof descriptor;
    descriptor.Type = FileIdType;
    descriptor.FileId.QuadPart = (LONGLONG)strtoull(file_id, NULL, 16);
    HANDLE found = OpenFileById(volume, &descriptor, 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                                FILE_FLAG_BACKUP_SEMANTICS);
    CloseHandle(volume);
    if (found == INVALID_HANDLE_VALUE) return -1;
    DWORD length = GetFinalPathNameByHandleW(found, final_path, 32768, VOLUME_NAME_DOS);
    CloseHandle(found);
    if (length == 0 || length >= 32768) return -1;
    const wchar_t *start = final_path;
    if (wcsncmp(start, L"\\\\?\\UNC\\", 8) == 0) return -1;
    if (wcsncmp(start, L"\\\\?\\", 4) == 0) start += 4;
    return to_utf8(start, out, size) ? 0 : -1;
}

int cvolumeid_is_cloud_placeholder(const char *path) {
    wchar_t wide[32768];
    if (!to_wide(path, wide, 32768)) return -1;
    DWORD attributes = GetFileAttributesW(wide);
    if (attributes == INVALID_FILE_ATTRIBUTES) return -1;
    const DWORD cloud = 0x00400000 /* RECALL_ON_DATA_ACCESS */ | 0x00040000 /* RECALL_ON_OPEN */ | FILE_ATTRIBUTE_OFFLINE;
    return (attributes & cloud) ? 1 : 0;
}

long long cvolumeid_file_attributes(const char *path) {
    wchar_t wide[32768];
    if (!to_wide(path, wide, 32768)) return -1;
    DWORD attributes = GetFileAttributesW(wide);
    return attributes == INVALID_FILE_ATTRIBUTES ? -1 : (long long)attributes;
}

int cvolumeid_file_info(const char *path, long long *size, long long *modified, int *is_directory) {
    wchar_t wide[32768], prefixed[32800];
    if (!to_wide(path, wide, 32768)) return -1;
    for (wchar_t *c = wide; *c; c++) if (*c == L'/') *c = L'\\';
    if (wcsncmp(wide, L"\\\\?\\", 4) == 0) wcscpy(prefixed, wide);
    else if (wcsncmp(wide, L"\\\\", 2) == 0) { wcscpy(prefixed, L"\\\\?\\UNC\\"); wcscat(prefixed, wide + 2); }
    else { wcscpy(prefixed, L"\\\\?\\"); wcscat(prefixed, wide); }
    WIN32_FILE_ATTRIBUTE_DATA data;
    if (!GetFileAttributesExW(prefixed, GetFileExInfoStandard, &data)) return -1;
    ULARGE_INTEGER bytes, time;
    bytes.LowPart = data.nFileSizeLow; bytes.HighPart = data.nFileSizeHigh;
    time.LowPart = data.ftLastWriteTime.dwLowDateTime; time.HighPart = data.ftLastWriteTime.dwHighDateTime;
    *size = (long long)bytes.QuadPart;
    *modified = (long long)(time.QuadPart / 10000000ULL) - 11644473600LL;
    *is_directory = (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) ? 1 : 0;
    return 0;
}
int cvolumeid_file_stat(const char *path, long long *size, long long *ticks, unsigned int *attributes) {
    wchar_t wide[32768], prefixed[32800];
    if (!to_wide(path, wide, 32768)) return -1;
    for (wchar_t *c = wide; *c; c++) if (*c == L'/') *c = L'\\';
    if (wcsncmp(wide, L"\\\\?\\", 4) == 0) wcscpy(prefixed, wide);
    else if (wcsncmp(wide, L"\\\\", 2) == 0) { wcscpy(prefixed, L"\\\\?\\UNC\\"); wcscat(prefixed, wide + 2); }
    else { wcscpy(prefixed, L"\\\\?\\"); wcscat(prefixed, wide); }
    WIN32_FILE_ATTRIBUTE_DATA data;
    if (!GetFileAttributesExW(prefixed, GetFileExInfoStandard, &data)) return -1;
    ULARGE_INTEGER bytes, time;
    bytes.LowPart = data.nFileSizeLow; bytes.HighPart = data.nFileSizeHigh;
    time.LowPart = data.ftLastWriteTime.dwLowDateTime; time.HighPart = data.ftLastWriteTime.dwHighDateTime;
    *size = (long long)bytes.QuadPart;
    *ticks = (long long)time.QuadPart;
    *attributes = (unsigned int)data.dwFileAttributes;
    return 0;
}
int cvolumeid_list_dir(const char *dir, char **out, size_t *length) {
    wchar_t wide[32768], prefixed[32800];
    if (!to_wide(dir, wide, 32768)) return -1;
    for (wchar_t *c = wide; *c; c++) if (*c == L'/') *c = L'\\';
    size_t wide_length = wcslen(wide);
    while (wide_length > 0 && wide[wide_length - 1] == L'\\') wide[--wide_length] = 0;
    if (wcsncmp(wide, L"\\\\?\\", 4) == 0) wcscpy(prefixed, wide);
    else if (wcsncmp(wide, L"\\\\", 2) == 0) { wcscpy(prefixed, L"\\\\?\\UNC\\"); wcscat(prefixed, wide + 2); }
    else { wcscpy(prefixed, L"\\\\?\\"); wcscat(prefixed, wide); }
    wcscat(prefixed, L"\\*");
    WIN32_FIND_DATAW data;
    HANDLE find = FindFirstFileExW(prefixed, FindExInfoBasic, &data, FindExSearchNameMatch, NULL, FIND_FIRST_EX_LARGE_FETCH);
    if (find == INVALID_HANDLE_VALUE) return -1;
    size_t capacity = 1 << 16, used = 0;
    char *buffer = (char *)malloc(capacity);
    if (!buffer) { FindClose(find); return -1; }
    do {
        if (wcscmp(data.cFileName, L".") == 0 || wcscmp(data.cFileName, L"..") == 0) continue;
        char name[1024];
        if (!to_utf8(data.cFileName, name, sizeof name)) continue;
        ULARGE_INTEGER bytes, time;
        bytes.LowPart = data.nFileSizeLow; bytes.HighPart = data.nFileSizeHigh;
        time.LowPart = data.ftLastWriteTime.dwLowDateTime; time.HighPart = data.ftLastWriteTime.dwHighDateTime;
        char line[1200];
        int wrote = snprintf(line, sizeof line, "%s\t%llu\t%llu\t%lu\n", name, (unsigned long long)bytes.QuadPart,
                             (unsigned long long)time.QuadPart, (unsigned long)data.dwFileAttributes);
        if (wrote <= 0 || (size_t)wrote >= sizeof line) continue;
        if (used + (size_t)wrote + 1 > capacity) {
            capacity *= 2;
            char *grown = (char *)realloc(buffer, capacity);
            if (!grown) { free(buffer); FindClose(find); return -1; }
            buffer = grown;
        }
        memcpy(buffer + used, line, (size_t)wrote);
        used += (size_t)wrote;
    } while (FindNextFileW(find, &data));
    FindClose(find);
    buffer[used] = 0;
    *out = buffer;
    *length = used;
    return 0;
}

void cvolumeid_free(void *pointer) { free(pointer); }

int cvolumeid_loopback_listening(unsigned short port, int milliseconds) {
    WSADATA data;
    if (WSAStartup(MAKEWORD(2, 2), &data) != 0) return -1;
    int result = -1;
    SOCKET made = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (made != INVALID_SOCKET) {
        u_long nonblocking = 1;
        struct sockaddr_in address;
        memset(&address, 0, sizeof address);
        address.sin_family = AF_INET;
        address.sin_port = htons(port);
        address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        if (ioctlsocket(made, FIONBIO, &nonblocking) == 0) {
            if (connect(made, (struct sockaddr *)&address, sizeof address) == 0) result = 1;
            else if (WSAGetLastError() == WSAEWOULDBLOCK) {
                fd_set writable, failed;
                struct timeval wait = { milliseconds / 1000, (milliseconds % 1000) * 1000 };
                FD_ZERO(&writable); FD_SET(made, &writable);
                FD_ZERO(&failed); FD_SET(made, &failed);
                int ready = select(0, NULL, &writable, &failed, &wait);
                if (ready != SOCKET_ERROR) result = ready > 0 && FD_ISSET(made, &writable) ? 1 : 0;
            } else result = 0;
        }
        closesocket(made);
    }
    WSACleanup();
    return result;
}
#else
#include "cvolumeid.h"
int cvolumeid_file_info(const char *path, long long *size, long long *modified, int *is_directory) { (void)path; (void)size; (void)modified; (void)is_directory; return -1; }
int cvolumeid_file_stat(const char *path, long long *size, long long *ticks, unsigned int *attributes) { (void)path; (void)size; (void)ticks; (void)attributes; return -1; }
int cvolumeid_list_dir(const char *dir, char **out, size_t *length) { (void)dir; (void)out; (void)length; return -1; }
void cvolumeid_free(void *pointer) { (void)pointer; }
int cvolumeid_loopback_listening(unsigned short port, int milliseconds) { (void)port; (void)milliseconds; return -1; }
int cvolumeid_is_cloud_placeholder(const char *path) { (void)path; return -1; }
long long cvolumeid_file_attributes(const char *path) { (void)path; return -1; }
int cvolumeid_identity(const char *path, char *volume, size_t volume_size, char *file_id, size_t file_id_size,
                       char *root, size_t root_size) { (void)path; (void)volume; (void)volume_size; (void)file_id; (void)file_id_size; (void)root; (void)root_size; return -1; }
int cvolumeid_mounts(char *out, size_t size) { (void)out; (void)size; return -1; }
int cvolumeid_local_drives(char *out, size_t size) { (void)out; (void)size; return -1; }
int cvolumeid_path_by_id(const char *root, const char *file_id, char *out, size_t size) { (void)root; (void)file_id; (void)out; (void)size; return -1; }
#endif
