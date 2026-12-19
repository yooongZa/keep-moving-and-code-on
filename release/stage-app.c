// Runs from the package, never from the destination. The input is a freshly
// extracted bundle in Installer's private staging directory on the data volume.
#include <err.h>
#include <errno.h>
#include <fts.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static void prepare(char *path) {
    char root[PATH_MAX];
    if (!realpath(path, root) || strcmp(path, root)) errx(1, "Invalid staging path");
    char *paths[] = {path, NULL};
    FTS *tree = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    if (!tree) err(1, "fts_open");
    uid_t owner = geteuid();
    gid_t group = owner == 0 ? 0 : getegid();
    for (;;) {
        errno = 0;
        FTSENT *entry = fts_read(tree);
        if (!entry) {
            if (errno) err(1, "fts_read");
            break;
        }
        const char *p = entry->fts_accpath;
        const struct stat *s = entry->fts_statp;
        switch (entry->fts_info) {
            case FTS_D: continue;
            case FTS_DP: break;
            case FTS_F:
                if (s->st_nlink != 1) errx(1, "Unexpected hard link: %s", p);
                break;
            case FTS_SL: {
                // Sparkle uses only relative framework links. Reject both
                // external targets and links that could change after a move.
                char link[PATH_MAX], resolved[PATH_MAX];
                ssize_t n = readlink(p, link, sizeof(link));
                if (n <= 0 || n >= (ssize_t)sizeof(link) || link[0] == '/')
                    errx(1, "Invalid link: %s", p);
                link[n] = 0;
                size_t len = strlen(root);
                if (strstr(link, "..") || !realpath(p, resolved) ||
                    strncmp(root, resolved, len) || resolved[len] != '/')
                    errx(1, "External or dangling link: %s", p);
                break;
            }
            default: errx(1, "Unexpected bundle entry: %s", p);
        }
        // Installer extracts with umask 077. On macOS a root-only framework
        // link prevents other users from reading it during signature checks.
        int isLink = S_ISLNK(s->st_mode);
        mode_t mode = (isLink || S_ISDIR(s->st_mode) || (s->st_mode & 0111)) ? 0755 : 0644;
        if (lchown(p, owner, group) || (isLink ? lchmod(p, mode) : chmod(p, mode)))
            err(1, "Permissions: %s", p);
        struct stat after;
        if (lstat(p, &after) || after.st_uid != owner || after.st_gid != group ||
            (after.st_mode & 07777) != mode) errx(1, "Invalid ownership or mode: %s", p);
    }
    if (fts_close(tree)) err(1, "fts_close");
}

static void check_directory(const char *path, const char *identity) {
    struct stat s;
    if (lstat(path, &s) || !S_ISDIR(s.st_mode)) errx(1, "Not an app directory: %s", path);
    char actual[64];
    snprintf(actual, sizeof(actual), "%u:%llu", (unsigned)s.st_dev, (unsigned long long)s.st_ino);
    if (strcmp(actual, identity)) errx(1, "App changed during install: %s", path);
}

int main(int argc, char **argv) {
    if (argc == 3 && !strcmp(argv[1], "prepare")) {
        prepare(argv[2]);
    } else if (argc == 4 && !strcmp(argv[1], "move")) {
        // No cross-device copying, following a link or nesting into an
        // unexpected directory if the destination changes under Installer.
        if (renamex_np(argv[2], argv[3], RENAME_EXCL)) err(1, "Exclusive rename");
    } else if (argc == 6 && !strcmp(argv[1], "swap")) {
        // Never emulate an exchange with a pair of ordinary renames. The
        // installed hook and its interpreter must remain addressable together.
        check_directory(argv[2], argv[4]);
        check_directory(argv[3], argv[5]);
        if (renamex_np(argv[2], argv[3], RENAME_SWAP)) err(1, "Atomic app exchange");
        check_directory(argv[2], argv[5]);
        check_directory(argv[3], argv[4]);
    } else return 2;
    return 0;
}
