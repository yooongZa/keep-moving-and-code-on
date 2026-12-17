#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <SystemConfiguration/SystemConfiguration.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include "Gate.h"

#define LABEL "local.yongza.CodexLidGuard"
#define RUNDIR "/private/var/run/" LABEL
#define PIPE_PATH RUNDIR "/request"
#define STATUS RUNDIR "/status"
#define MARKER "/Library/PrivilegedHelperTools/" LABEL ".owned"

static volatile sig_atomic_t stopping = 0;
static void stop(int number) { (void)number; stopping = 1; }
static uint64_t seconds(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1000000000ULL; }

static int property(const char *service, CFStringRef key) {
    io_service_t obj = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(service));
    if (!obj) return -1;
    id raw = CFBridgingRelease(IORegistryEntryCreateCFProperty(obj, key, kCFAllocatorDefault, 0));
    IOObjectRelease(obj);
    return [raw isKindOfClass:NSNumber.class] ? [raw intValue] : -1;
}
static int disabled(void) { return property("IOPMrootDomain", CFSTR("SleepDisabled")); }

static uid_t consoleUID(void) {
    uid_t uid = (uid_t)-1;
    CFStringRef user = SCDynamicStoreCopyConsoleUser(NULL, &uid, NULL);
    // Reject loginwindow, setup and system accounts, including nobody.
    bool valid = user && uid >= 500 && uid <= INT32_MAX
        && !CFStringHasPrefix(user, CFSTR("_"))
        && !CFEqual(user, CFSTR("loginwindow"));
    if (user) CFRelease(user);
    return valid ? uid : 0;
}

static Inputs inputs(bool owner) {
    return (Inputs){
        disabled(),
        property("AppleSmartBattery", CFSTR("CurrentCapacity")),
        owner, NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateSerious,
        !!stopping,
        property("AppleSmartBattery", CFSTR("ExternalConnected")),
        property("IOPMrootDomain", CFSTR("AppleClamshellState"))
    };
}

// This is the only system preference the helper can set. The child inherits
// no client data or environment. Do not run unbounded commands as root.
static bool setDisabled(bool value) {
    if (geteuid() != 0) return false;
    char *args[] = {"/usr/bin/pmset", "-a", "disablesleep", value ? "1" : "0", NULL};
    char *env[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", NULL};
    pid_t pid = -1;
    if (posix_spawn(&pid, args[0], NULL, NULL, args, env) != 0) return false;
    int result = 0;
    for (int i = 0; i < 80; i++) {
        pid_t got = waitpid(pid, &result, WNOHANG);
        if (got == pid) return WIFEXITED(result) && WEXITSTATUS(result) == 0;
        if (got < 0 && errno != EINTR) return false;
        usleep(50000);
    }
    kill(pid, SIGKILL);
    while (waitpid(pid, &result, 0) < 0 && errno == EINTR) {}
    return false;
}

static bool owned(void) {
    struct stat info;
    if (lstat(MARKER, &info) || !S_ISREG(info.st_mode) || info.st_nlink != 1
        || info.st_uid != 0 || (info.st_mode & 022) || info.st_size != 8) return false;
    int fd = open(MARKER, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return false;
    char record[8];
    bool valid = read(fd, record, sizeof(record)) == sizeof(record)
        && !memcmp(record, "restore\n", sizeof(record));
    close(fd);
    return valid;
}
static bool mark(void) {
    int fd = open(MARKER, O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | O_WRONLY, 0600);
    if (fd < 0) return false;
    bool ok = write(fd, "restore\n", 8) == 8 && fsync(fd) == 0;
    close(fd);
    if (!ok) unlink(MARKER);
    return ok;
}
static bool restore(void) {
    if (!owned()) {
        struct stat info;
        return lstat(MARKER, &info) < 0 && errno == ENOENT;
    }
    int state = disabled();
    if (state < 0) return false;
    if (state != 0 && (!setDisabled(false) || disabled() != 0)) return false;
    return unlink(MARKER) == 0;
}

// The UID can request or release only fixed, expiring leases. No files
// in the user's home are ever opened by the daemon.
static bool lockService(void) {
    if (mkdir(RUNDIR, 0755) && errno != EEXIST) return false;
    struct stat sb;
    if (lstat(RUNDIR, &sb) || !S_ISDIR(sb.st_mode) || sb.st_uid != 0 || (sb.st_mode & 022)) return false;
    int lock = open(RUNDIR "/lock", O_NOFOLLOW | O_CREAT | O_RDWR | O_CLOEXEC, 0600);
    // Keep the descriptor for the lifetime of the process.
    return lock >= 0 && fstat(lock, &sb) == 0 && S_ISREG(sb.st_mode)
        && sb.st_uid == 0 && sb.st_nlink == 1 && !flock(lock, LOCK_EX | LOCK_NB);
}

// Recreate the FIFO instead of changing its owner in place. Already-open
// writers and buffered bytes from the previous user stay on the old inode.
static int makePipe(uid_t owner) {
    struct stat info;
    if (lstat(PIPE_PATH, &info) == 0) {
        if (!S_ISFIFO(info.st_mode) || unlink(PIPE_PATH)) return -1;
    } else if (errno != ENOENT) return -1;
    if (mkfifo(PIPE_PATH, 0600) != 0) return -1;
    int fd = open(PIPE_PATH, O_NOFOLLOW | O_RDWR | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return -1;
    if (fchown(fd, owner, 0) || fchmod(fd, 0200)) {
        close(fd);
        unlink(PIPE_PATH);
        return -1;
    }
    return fd;
}

static void publish(const char *label) {
    static const char *previous;
    static uint64_t last = 0;
    uint64_t t = seconds();
    if (previous && !strcmp(previous, label) && t - last < 10) return;
    int fd = open(STATUS ".new", O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0644);
    if (fd < 0) return;
    bool written = dprintf(fd, "%s %llu\n", label, (unsigned long long)time(NULL)) > 0;
    close(fd);
    if (written && rename(STATUS ".new", STATUS) == 0) {
        if (!previous || strcmp(previous, label)) NSLog(@"CodexLidGuard %s", label);
        previous = label;
        last = t;
    }
}

static int serve(void) {
    if (geteuid() != 0) return 77;
    umask(022);
    signal(SIGTERM, stop);
    signal(SIGINT, stop);
    if (!lockService()) return 71;
    int fd = -1;
    uid_t owner = 0;
    Gate g = {.owns = owned()};
    bool manualOverride = false;
    uint64_t retryAfter = 0;
    while (!stopping) {
        @autoreleasepool {
            uid_t current = consoleUID();
            if (needsNewPipe(&g, owner, current, fd >= 0)) {
                manualOverride = false;
                retryAfter = 0;
                if (fd >= 0) close(fd);
                fd = makePipe(current);
                owner = current;
            }
            unsigned char data[1024];
            ssize_t count = fd >= 0 ? read(fd, data, sizeof(data)) : 0;
            uint64_t now = seconds();
            for (ssize_t i = 0; i < count; ++i) signalGate(&g, data[i], now);
            // Discard bytes if a switch occurred between sampling and reading.
            Inputs s = inputs(fd >= 0 && owner && (count <= 0 || consoleUID() == owner));
            if (!s.consoleOwner) clearRequests(&g);
            // A stale AC request must not re-arm after an unplug or a lid re-open.
            if (s.externalPower != 1 || !s.consoleOwner) signalGate(&g, 'a', now);
            if (s.lidClosed != 1) g.acDeadline = 0;
            if (g.deadline <= now && !acRequested(g, s, now)) manualOverride = false;
            if (manualOverride) s.stopping = true;
            Decision d = decide(g, s, now);
            const char *label = manualOverride ? "manual-override" : d.label;
            if (d.action == ACQUIRE && !stopping && now >= retryAfter) {
                // Record responsibility before making a persistent change.
                if (disabled() == 0 && mark()) {
                    g.owns = true;
                    bool ok = setDisabled(true);
                    if (ok && disabled() == 1) label = "active";
                    else {
                        if (restore()) g.owns = false;
                        label = "error";
                        retryAfter = now + 5;
                    }
                } else { label = "error"; retryAfter = now + 5; }
            } else if (d.action == RESTORE || d.action == FORGET) {
                if (!strcmp(d.label, "external-change")) manualOverride = true;
                // If the user already restored sleep, relinquish the marker
                // without overriding a subsequent, independent preference change.
                bool ok = d.action == FORGET ? (owned() && unlink(MARKER) == 0) : restore();
                if (ok) g.owns = false;
                else label = "restore-error";
            }
            publish(fd < 0 ? "error" : label);
            struct pollfd slot = { fd, POLLIN, 0 };
            if (count > 0) usleep(25000);
            if (!stopping) poll(&slot, 1, (g.owns || g.deadline > now || acRequested(g,s,now)) ? 1000 : 5000);
        }
    }
    if (fd >= 0) {
        close(fd);
        unlink(PIPE_PATH);
    }
    bool ok = restore();
    publish(ok ? "stopped" : "restore-error");
    return ok ? 0 : 1;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 2 && !strcmp(argv[1], "--check")) {
            uid_t current = consoleUID();
            Inputs s = inputs(current && (getuid() == 0 || getuid() == current));
            printf("owner=%d battery=%d thermalStop=%d SleepDisabled=%d lid=%d externalPower=%d\n",
                   s.consoleOwner, s.capacity, s.tooHot, s.sleepDisabled,
                   s.lidClosed, s.externalPower);
            return s.sleepDisabled < 0 ? 1 : 0;
        }
        if (argc == 2 && !strcmp(argv[1], "--restore") && geteuid() == 0)
            return lockService() && restore() ? 0 : 1;
        return argc == 1 ? serve() : 64;
    }
}
