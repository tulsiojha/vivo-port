#!/usr/bin/env python3
"""Summarise the OP2Metal plugin's log, per process, in first-seen order.

Usage: tools/op2metal/calls.py /tmp/b486-live.log [--raw]

Why this exists
---------------
The plugin logs each distinct selector once per process (a render loop calls the
same handful of methods thousands of times, and IOLog truncates near 250 chars,
so logging every call would bury the console). That means the log is not a call
trace -- it is an ORDERED SET, and the order is the interesting part: it says
what Metal asks for before it fails, which is what the next build has to answer.

The kernel prefixes every line with "OP2 METAL: ". The plugin's own lines carry
the rest. Lines from different pids interleave on one serial console, so this
splits by pid before reporting -- merging two processes' sequences would invent
an order that never happened.

Exit status is 0 if the plugin loaded at least once, 1 otherwise, so a runner
can branch on it without re-parsing.
"""
import re
import sys

LOAD = re.compile(r'plugin loaded \(pid (\d+) ([^)]+)\)')
CALL = re.compile(r'CALL\s+(\S+)\s+(\S+)')
REFUSE = re.compile(r'REFUSING device')
READY = re.compile(r'device ready, MTLDevice=(\d) MTLDeviceSPI=(\d)')
INIT = re.compile(r'-initWithAcceleratorPort:(0x[0-9a-fA-F]+|\d+)')
PROTO = re.compile(r'protocol (\S+) -> (\S+)')
CONF = re.compile(r'conforms MTLDevice=(\d) MTLDeviceSPI=(\d)')
# b490: the stub route answers unknown selectors with a dummy and logs the
# REAL type encoding taken from MTLDeviceSPI/MTLDevice. That line is the
# deliverable -- it is the signature list a real driver has to implement.
MISS = re.compile(r'MISS\s+(\S)\s+(\S+)\s+types=(\S+)\s+->\s+(\S+)')
STUBINIT = re.compile(r'stub route, super init only')
SUPEROK = re.compile(r'\[super init\] -> (non-nil|NIL)')


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else '/tmp/b486-live.log'
    raw = '--raw' in sys.argv

    procs = {}          # pid -> dict
    order = []          # pids in first-seen order
    other = []          # lines that are not ours but sit next to them

    with open(path, 'r', errors='replace') as f:
        for line in f:
            line = line.replace('\r', '')
            if 'OP2 METAL:' not in line:
                continue
            body = line.split('OP2 METAL:', 1)[1].strip()
            if raw:
                print(body)

            m = LOAD.search(body)
            if m:
                pid = int(m.group(1))
                if pid not in procs:
                    procs[pid] = {'name': m.group(2), 'calls': [],
                                  'ready': None, 'refused': 0, 'init': [],
                                  'proto': {}, 'conf': None,
                                  'miss': [], 'stubinit': 0, 'superok': None}
                    order.append(pid)
                continue

            # Attribute to the most recent pid. The console is serial, so a
            # line with no pid of its own belongs to whichever process last
            # announced itself; if none has, it cannot be attributed.
            if not order:
                other.append(body)
                continue
            p = procs[order[-1]]

            m = CALL.search(body)
            if m:
                p['calls'].append((m.group(1), m.group(2)))
                continue
            m = MISS.search(body)
            if m:
                p['miss'].append((m.group(1), m.group(2), m.group(3),
                                  m.group(4)))
                continue
            if STUBINIT.search(body):
                p['stubinit'] += 1
                continue
            m = SUPEROK.search(body)
            if m:
                p['superok'] = (m.group(1) == 'non-nil')
                continue
            m = INIT.search(body)
            if m:
                p['init'].append(m.group(1))
                continue
            m = READY.search(body)
            if m:
                p['ready'] = (m.group(1) == '1', m.group(2) == '1')
                continue
            if REFUSE.search(body):
                p['refused'] += 1
                continue
            m = PROTO.search(body)
            if m:
                p['proto'][m.group(1)] = m.group(2)
                continue
            m = CONF.search(body)
            if m:
                p['conf'] = (m.group(1) == '1', m.group(2) == '1')
                continue

    if raw:
        return 0 if procs else 1

    for b in other:
        print('  (unattributed) %s' % b)

    for pid in order:
        p = procs[pid]
        print('=== pid %d (%s)' % (pid, p['name']))
        for k, v in p['proto'].items():
            print('    protocol %-16s %s' % (k, v))
        if p['conf'] is not None:
            print('    conforms (at +load): MTLDevice=%d MTLDeviceSPI=%d' % p['conf'])
        if p['stubinit']:
            print('    stub route: %d call(s); [super init] -> %s'
                  % (p['stubinit'],
                     {True: 'non-nil', False: 'NIL', None: '?'}[p['superok']]))
        elif p['init']:
            print('    initWithAcceleratorPort: %d call(s) %s'
                  % (len(p['init']), ' '.join(p['init'][:4])))
        if p['ready'] is not None:
            print('    device ready: MTLDevice=%d MTLDeviceSPI=%d' % p['ready'])
        if p['refused']:
            # Do NOT name a cause here. b489's refusal was the base class
            # returning nil, b486's would have been conformance -- the log
            # line that precedes this one carries the reason, and a summary
            # that asserts one of them invents a fact.
            print('    REFUSED %d time(s) -- see the REFUSING line above'
                  % p['refused'])
        if p['miss']:
            kinds = {}
            for k, sel, types, ans in p['miss']:
                kinds[k] = kinds.get(k, 0) + 1
            print('    %d unresolved selector(s) answered by a stub (%s):'
                  % (len(p['miss']),
                     ' '.join('%s=%d' % kv for kv in sorted(kinds.items()))))
            for i, (k, sel, types, ans) in enumerate(p['miss']):
                print('      %2d. %s %-46s %-22s -> %s'
                      % (i + 1, k, sel, types, ans))
        if p['calls']:
            print('    %d distinct selector(s), in first-seen order:' % len(p['calls']))
            for i, (cls, sel) in enumerate(p['calls']):
                print('      %2d. [%s %s]' % (i + 1, cls, sel))
        else:
            print('    no CALL lines -- Metal never asked this process for anything')
        print()

    if not order:
        print('!! no "plugin loaded" line at all.')
        print('   That means one of: bundle not on the device, Info.plist not')
        print('   parsed, NSPrincipalClass wrong, or dyld refused the image.')
        print('   It does NOT mean the plugin was asked and failed.')
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
