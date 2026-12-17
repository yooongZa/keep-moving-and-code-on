#ifndef CODEX_LID_GUARD_GATE
#define CODEX_LID_GUARD_GATE

#include <stdbool.h>
#include <stdint.h>

// No shell, arguments, paths, or preference values cross the privilege boundary.
#define LEASE_SECONDS 150
#define AC_SECONDS 30
#define CLOSING_SECONDS 2
#define BATTERY_FLOOR 20
typedef struct {
    uint64_t deadline;
    bool owns;
    uint64_t acDeadline;
    uint64_t closingDeadline;
} Gate;

// A previous console session must not keep the new session awake. Preserve
// responsibility for restoring the setting until the reset actually succeeds.
static inline void clearRequests(Gate *g) {
    *g = (Gate){.owns = g->owns};
}

static inline bool needsNewPipe(Gate *g, uint32_t previous, uint32_t current, bool open) {
    if (open && previous == current) return false;
    clearRequests(g);
    return true;
}

typedef enum { KEEP, ACQUIRE, RESTORE, FORGET } Action;
typedef struct {
    int sleepDisabled;        // -1 means unreadable
    int capacity;             // battery percent, -1 for unknown
    bool consoleOwner;
    bool tooHot;
    bool stopping;
    int externalPower;        // require exact positive readings, never -1
    int lidClosed;
} Inputs;
typedef struct { Action action; const char *label; } Decision;

static inline void signalGate(Gate *g, unsigned char byte, uint64_t now) {
    if (byte == '1') g->deadline = now + LEASE_SECONDS;
    if (byte == '0') g->deadline = 0;
    // The menu has a separate, short lease. Ending either request leaves the other intact.
    if (byte == 'A') { g->acDeadline = now + AC_SECONDS; g->closingDeadline = 0; }
    if (byte == 'C') g->closingDeadline = now + CLOSING_SECONDS;
    if (byte == 'a') { g->acDeadline = 0; g->closingDeadline = 0; }
}

static inline bool acRequested(Gate g, Inputs s, uint64_t now) {
    if (s.externalPower != 1) return false;
    return (s.lidClosed == 1 && g.acDeadline > now)
        || ((s.lidClosed == 0 || s.lidClosed == 1) && g.closingDeadline > now);
}

static inline Decision decide(Gate g, Inputs s, uint64_t now) {
    const char *reason = NULL;
    if (s.stopping) reason = "stopping";
    else if (now >= g.deadline && !acRequested(g, s, now))
        reason = g.deadline == 0 ? "idle" : "expired";
    else if (!s.consoleOwner) reason = "no-console-owner";
    else if (s.capacity < 0 || s.capacity > 100) reason = "battery-unknown";
    else if (s.capacity < BATTERY_FLOOR) reason = "low-battery";
    else if (s.tooHot) reason = "thermal";
    if (s.sleepDisabled < 0) return (Decision){KEEP, "unknown"};
    if (reason) return (Decision){g.owns ? (s.sleepDisabled ? RESTORE : FORGET) : KEEP, reason};
    if (s.sleepDisabled) return (Decision){KEEP, g.owns ? "active" : "preexisting"};
    if (g.owns) return (Decision){FORGET, "external-change"};
    return (Decision){ACQUIRE, "arming"};
}

#endif
