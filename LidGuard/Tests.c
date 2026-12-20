#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "Gate.h"

static int cases;
static void check(Gate g, Inputs s, uint64_t now, Action action, const char *label) {
    Decision d = decide(g, s, now);
    if (action != d.action || strcmp(d.label,label))
        fprintf(stderr, "expected %s but got %s\n", label, d.label);
    assert(action == d.action && !strcmp(d.label,label));
    ++cases;
}
int main(void) {
    Gate g = {0};
    Inputs s = {.capacity=90, .consoleOwner=true};
    check(g,s,500,KEEP,"idle");
    signalGate(&g,'x',500);
    check(g,s,500,KEEP,"idle");
    signalGate(&g,'1',500);
    check(g,s,500,ACQUIRE,"arming");
    s.sleepDisabled = 1;
    check(g,s,501,KEEP,"preexisting");
    signalGate(&g,'0',501);
    check(g,s,501,KEEP,"idle");
    signalGate(&g,'1',500);
    g.owns = true;
    check(g,s,649,KEEP,"active");
    check(g,s,650,RESTORE,"expired");
    signalGate(&g,'1',560);
    check(g,s,650,KEEP,"active");
    s.capacity = 20;
    check(g,s,651,KEEP,"active");
    s.capacity = 19;
    check(g,s,651,RESTORE,"low-battery");
    s.capacity = -1;
    check(g,s,651,RESTORE,"battery-unknown");
    s.capacity = 90;
    s.tooHot = true;
    check(g,s,651,RESTORE,"thermal");
    s.tooHot = false;
    s.consoleOwner = false;
    check(g,s,651,RESTORE,"no-console-owner");
    s.consoleOwner = true;
    s.stopping = true;
    check(g,s,651,RESTORE,"stopping");
    s.stopping = false;
    s.sleepDisabled = -1;
    check(g,s,651,KEEP,"unknown");
    s.sleepDisabled = 0;
    check(g,s,651,FORGET,"external-change");
    s.sleepDisabled = 1;
    signalGate(&g,'0',652);
    check(g,s,652,RESTORE,"idle");
    check((Gate){.owns=true},s,0,RESTORE,"idle");
    s.sleepDisabled = 0;
    check((Gate){.owns=true},s,0,FORGET,"idle");
    s.tooHot = true;
    check((Gate){.deadline=500},s,20,KEEP,"thermal");

    // The current app only sends the worker's 1/0 requests. A charger
    // must neither begin a session nor keep it alive past its deadline.
    g = (Gate){0};
    s = (Inputs){.capacity=85, .consoleOwner=true, .externalPower=1, .lidClosed=1};
    check(g,s,100,KEEP,"idle");
    signalGate(&g,'1',100);
    check(g,s,100,ACQUIRE,"arming");
    s.sleepDisabled = 1;
    g.owns = true;
    s.externalPower = 0;
    check(g,s,120,KEEP,"active");
    s.lidClosed = 0;
    check(g,s,140,KEEP,"active");
    s.externalPower = -1;
    check(g,s,160,KEEP,"active");
    s.externalPower = 1;
    s.lidClosed = 1;
    check(g,s,249,KEEP,"active");
    check(g,s,250,RESTORE,"expired");
    signalGate(&g,'0',250);
    check(g,s,250,RESTORE,"idle");

    // Compatibility with older applications that still send AC-only requests.
    g = (Gate){0};
    s = (Inputs){.capacity=85, .consoleOwner=true, .externalPower=1};
    signalGate(&g,'C',100);
    check(g,s,100,ACQUIRE,"arming");
    check(g,s,102,KEEP,"idle");
    signalGate(&g,'A',103);
    check(g,s,103,KEEP,"idle");
    s.lidClosed = -1;
    check(g,s,104,KEEP,"idle");
    s.lidClosed = 1;
    check(g,s,105,ACQUIRE,"arming");
    s.sleepDisabled = 1;
    check(g,s,105,KEEP,"preexisting");
    g.owns = true;
    check(g,s,132,KEEP,"active");
    check(g,s,133,RESTORE,"idle");
    signalGate(&g,'A',132);
    check(g,s,133,KEEP,"active");
    signalGate(&g,'1',134);
    signalGate(&g,'0',135);
    check(g,s,135,KEEP,"active");
    s.externalPower = 0;
    check(g,s,136,RESTORE,"idle");
    s.externalPower = -1;
    check(g,s,137,RESTORE,"idle");
    s.externalPower = 1;
    s.lidClosed = 0;
    check(g,s,138,RESTORE,"idle");
    s.lidClosed = 1;
    s.capacity = 19;
    check(g,s,139,RESTORE,"low-battery");
    s.capacity = 20;
    check(g,s,140,KEEP,"active");
    s.tooHot = true;
    check(g,s,141,RESTORE,"thermal");
    s.tooHot = false;
    s.consoleOwner = false;
    check(g,s,142,RESTORE,"no-console-owner");
    s.consoleOwner = true;
    s.stopping = true;
    check(g,s,143,RESTORE,"stopping");
    s.stopping = false;
    signalGate(&g,'1',144);
    signalGate(&g,'a',145);
    s.externalPower = 0;
    check(g,s,146,KEEP,"active");
    check(g,s,294,RESTORE,"expired");
    signalGate(&g,'C',295);
    check(g,s,295,RESTORE,"expired");
    signalGate(&g,'A',296);
    s.externalPower = 1;
    check(g,s,297,KEEP,"active");
    signalGate(&g,'a',298);
    check(g,s,298,RESTORE,"expired");
    signalGate(&g,'1',300);
    signalGate(&g,'A',300);
    signalGate(&g,'C',300);
    assert(!needsNewPipe(&g, 640, 640, true));
    check(g,s,300,KEEP,"active");
    assert(needsNewPipe(&g, 640, 720, true));
    assert(!g.deadline && !g.acDeadline && !g.closingDeadline);
    check(g,s,301,RESTORE,"idle");
    g.owns = false;
    assert(needsNewPipe(&g, 720, 0, true));
    check(g,s,302,KEEP,"idle");
    signalGate(&g,'1',303);
    check(g,s,303,KEEP,"preexisting");
    s.sleepDisabled = 0;
    check(g,s,304,ACQUIRE,"arming");
    assert(needsNewPipe(&g, 720, 720, false));
    check(g,s,305,KEEP,"idle");
    printf("%d native policy checks passed\n",cases);
}
