"""One-shot recovery for a connected user. Normal tracking runs entirely in hooks."""
from pathlib import Path
import time

import codex_awake as bridge
import codex_trust
import provider_config
from codex_sessions import SessionIndex


def enabled(state):
    return state.get('codexHistoryEnabled') is True and 'codex' not in state.get('disabledProviders', [])


def apply(state, result, now):
    """Merge one snapshot under events.lock, including callbacks received during I/O."""
    had_work = bool(state.get('active'))
    if not had_work and not any(event[3] is None for event in result[1].values()):
        state.setdefault('active', {})
        bridge.merge_history(state, now, result, [])
        return
    closed = bridge.lid_closed()
    delay = bridge.update(state, now, closed=closed, history=result)
    if had_work or state['active']:
        expected = 'on' if bridge.wants_lease(state, delay, closed) else 'off'
        if state.get('last_signal') != expected and (expected == 'on' or not state['active']):
            bridge.signal_lease(state, delay, closed)
        bridge.schedule(state, delay)


def recover():
    """Called on launch, connection and explicit recheck. Never change hook definitions."""
    home = Path.home()
    with bridge.locked(read_only=True) as state:
        if 'codex' in state.get('disabledProviders', []) or state.get('codexHistoryEnabled') is False:
            return
        registration = provider_config.configure(home, 'codex', 'status')
        if registration not in ('ready', 'upgrade'):
            if enabled(state):
                trust, checks = codex_trust.uniform('disabled' if registration == 'disabled' else 'unknown')
                state.update(codexHistory='unavailable', codexHistoryAt=time.time(),
                             codexTrust=trust, codexHookChecks=checks)
                bridge.save_state(state)
            return
        # Only our exact existing commands or an explicit connection count as consent.
        state.pop('codexHookChecks', None)
        stamp = time.time()
        state.update(codexHistoryEnabled=True, codexHistory='checking', codexHistoryAt=stamp,
                     codexTrust='unknown')
        bridge.save_state(state)

    # Don't hold the hook lock while reading sessions or checking approvals.
    result = SessionIndex(home).scan(stamp)
    with bridge.locked(read_only=True) as state:
        if not enabled(state) or state.get('codexHistoryAt') != stamp:
            return
        apply(state, result, time.time())
        recovered = state['codexHistoryAt']
        bridge.save_state(state)

    trust, checks = (codex_trust.inspect_hooks(home) if registration == 'ready'
                     else codex_trust.uniform('unknown'))
    with bridge.locked(read_only=True) as state:
        # A later approval-only refresh may have completed while this probe ran.
        if (enabled(state) and state.get('codexHistoryAt') == recovered
                and 'codexHookChecks' not in state):
            state.update(codexTrust=trust, codexHookChecks=checks)
            bridge.save_state(state)
