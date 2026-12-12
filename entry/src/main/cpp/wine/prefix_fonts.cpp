#include "prefix_fonts.h"

#include <cerrno>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <linux/fs.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

// Keep both faces on a name collision. RENAME_NOREPLACE also covers a Wine
// installer creating the destination between enumeration and the move.
static bool MoveFontEntry(int from, int to, const std::string& name)
{
    std::string dst = name;
    const auto dot = name.find_last_of('.');
    const auto stem = name.substr(0, dot);
    const auto ext = dot == std::string::npos ? std::string() : name.substr(dot);
    for (unsigned index = 1; ; ++index) {
        if (syscall(SYS_renameat2, from, name.c_str(), to, dst.c_str(), RENAME_NOREPLACE) == 0)
            return true;
        if (errno != EEXIST) return errno == ENOENT;
        dst = stem + " (imported " + std::to_string(index) + ")" + ext;
    }
}

bool NormalizePrefixFontsDir(const std::string& prefix)
{
    const int flags = O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC;
    int windows = open((prefix + "/drive_c/windows").c_str(), flags);
    if (windows < 0) return errno == ENOENT;
    int lower = openat(windows, "fonts", flags);
    if (lower < 0 && errno == ENOENT) {
        if (mkdirat(windows, "fonts", 0777) == 0 || errno == EEXIST)
            lower = openat(windows, "fonts", flags);
    }
    if (lower < 0) { close(windows); return false; }
    int upper = openat(windows, "Fonts", flags);
    bool ok = upper >= 0 || errno == ENOENT;
    if (upper >= 0) {
        struct stat a{}, b{};
        ok = fstat(lower, &a) == 0 && fstat(upper, &b) == 0;
        if (ok && (a.st_dev != b.st_dev || a.st_ino != b.st_ino)) {
            if (DIR* entries = fdopendir(upper)) {
                for (;;) {
                    errno = 0;
                    dirent* entry = readdir(entries);
                    if (!entry) { if (errno) ok = false; break; }
                    if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
                    if (!MoveFontEntry(upper, lower, entry->d_name)) ok = false;
                }
                closedir(entries);
                upper = -1;
                if (ok && unlinkat(windows, "Fonts", AT_REMOVEDIR) < 0 && errno != ENOENT) ok = false;
            } else ok = false;
        }
        if (upper >= 0) close(upper);
    }
    close(lower);
    close(windows);
    return ok;
}
