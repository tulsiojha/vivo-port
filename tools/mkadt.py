#!/usr/bin/env python3
"""Build the minimal Apple Device Tree (ADT) for vivo Y21L (MSM8916).

Target: vivo Y21L / PD1309F_EX booting Darwin/XNU (xnu-4903 generation).
Identity: iPhone 6 Plus (iPhone7,1 / N56AP) matching iOS 12.5.7 userland.
All MMIO addresses come from vivo.dtb (see docs/00-device-analysis.md).

Usage:
  python3 tools/mkadt.py OUT.adt [--dump] [--qemu]
"""
import hashlib, os, struct, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import adt  # noqa: E402

# Kernel-managed RAM: safe window above all MSM8916 carveouts.
# cont_splash @0x83000000, modem/adsp ends at 0x8bd00000,
# peripheral ends at 0x8c300000. Use 0x90000000 .. 0xbfffffff.
PHYS_BASE = 0x90000000
MEM_SIZE  = 0x30000000  # 768 MiB

# Panic log buffer: 1 MiB carved off the top of DRAM
PANIC_LOG_SIZE = 0x100000

# /arm-io children are relative to this parent base (must not be 0)
SOC_BASE = 0x01000000

# GICv2 on MSM8916 (vivo.dtb interrupt-controller@b000000)
GICD, GICD_SIZE = 0x0b000000, 0x1000
GICC, GICC_SIZE = 0x00b002000, 0x1000

# Ramoops debug console buffer
RAMOOPS_BASE, RAMOOPS_SIZE = 0xbff00000, 0x40000  # 256 KiB console
FB_W, FB_H, FB_STRIDE = 480, 854, 480 * 4

# Internal eMMC host (vivo.dtb sdhci@07824000)
SDHCI, SDHCI_SIZE = 0x07824900, 0x1a0
SDHCI_CORE, SDHCI_CORE_SIZE = 0x07824000, 0x800

TIMEBASE = 19200000  # 19.2 MHz generic timer
# PPI 4 = 16 + 4 = 20: the non-secure EL1 *virtual* timer.
#
# This must match the register the kernel actually arms. Every decrementer
# path in this port writes CNTV_TVAL_EL0 (op2_vtimer_set_decrementer,
# op2_vtimer_get_decrementer, and the ISR's re-arm), so the interrupt line
# has to be the virtual timer's.
#
# It was 19 for several rounds. On MSM8916 PPI 3 (intid 19) is the non-secure
# *physical* timer -- the DT timer node is <1 2>, <1 3>, <1 4>, <1 1>, i.e.
# intid 18/19/20/17. The result was a silent, total loss of timekeeping: the
# virtual timer expired and left its interrupt pending on intid 20, which was
# never enabled, while intid 19 fired only from leftover LK state and then
# stopped. B74 shows the signature -- "timer tick" reaching 10 and never 100,
# the probe thread never waking from IOSleep, and the boot appearing to hang
# at t=20 s.
#
# The OnePlus 2 reference (tools/mkadt.py there) uses 20 with the same CNTV
# code; this is the constant that drifted when the port was adapted.
VTIMER_INTID = 20

# QEMU virt (-M virt -cpu cortex-a57): GICv2 / CNTFRQ
QEMU_GICD, QEMU_GICD_SIZE = 0x08000000, 0x10000
QEMU_GICC, QEMU_GICC_SIZE = 0x08010000, 0x10000
QEMU_TIMEBASE = 62500000
QEMU_VTIMER_INTID = 27

BOOT_MANIFEST_HASH = hashlib.sha384(b'vivo-y21l boot manifest').digest()
VIVO_ECID = 0x5649564f00000001  # 'VIVO' + 1

N56AP_ADT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../research/ipsw-12/n56ap.adt')


def sanitize_n56ap_node(name, ph, path=N56AP_ADT):
    """Extract an entire node (with all props and children) from real N56AP device tree,
    filtering out placeholder flags (bit 31) and assigning valid sequential phandles."""
    if not os.path.exists(path):
        return None
    root, _ = adt.parse(open(path, 'rb').read())
    def _clean(src):
        n = adt.Node()
        for k, f, v in src.props:
            if k == 'AAPL,phandle' or f:
                continue
            n.props.append((k, 0, v))
        n.props.insert(1, ('AAPL,phandle', 0, ph()[1]))
        for ch in src.children:
            n.children.append(_clean(ch))
        return n
    for c in root.children:
        n = dict((k, v) for k, f, v in c.props).get('name')
        if n == (name.encode() + b'\0'):
            return _clean(c)
    return None


u32 = lambda *v: struct.pack('<%dI' % len(v), *v)
u64 = lambda *v: struct.pack('<%dQ' % len(v), *v)
cstr = lambda s: s.encode() + b'\0'


def node(name, props=(), children=()):
    n = adt.Node()
    n.props = [('name', 0, cstr(name))] + [(k, 0, v) for k, v in props]
    n.children = list(children)
    return n


def build(seed=None, qemu=False):
    if qemu:
        phys_base, mem_size = 0x40000000, 0x40000000  # 1 GiB DRAM in QEMU virt
    else:
        phys_base, mem_size = PHYS_BASE, MEM_SIZE
    panic_base = phys_base + mem_size - PANIC_LOG_SIZE
    mem_size -= PANIC_LOG_SIZE

    timebase = QEMU_TIMEBASE if qemu else TIMEBASE
    vtimer_intid = QEMU_VTIMER_INTID if qemu else VTIMER_INTID

    seed = seed if seed is not None else os.urandom(64)
    phandle = iter(range(1, 1000))
    ph = lambda: ('AAPL,phandle', u32(next(phandle)))

    chosen = node('chosen', [
        ph(),
        ('dram-base', u64(phys_base)),
        ('dram-size', u64(mem_size)),
        ('random-seed', seed),
        ('debug-enabled', u32(1)),
        ('embedded-panic-log-size', u32(PANIC_LOG_SIZE)),
        ('firmware-version', cstr('vivo-y21l-shim')),
        ('system-firmware-version', cstr('vivo-y21l-shim')),
        ('boot-manifest-hash', BOOT_MANIFEST_HASH),
        ('crypto-hash-method', cstr('sha1')),
        ('display-scale', u32(3)),
        ('unique-chip-id', struct.pack('<Q', VIVO_ECID)),
        ('chip-id', u32(0x7000)),  # Apple A8 (T7000)
        ('certificate-production-status', u32(0)),
        ('effective-production-status-ap', u32(0)),
        ('certificate-security-mode', u32(1)),
        ('effective-security-mode-sep', u32(1)),
    ], [
        node('memory-map', [ph()]),
        node('asmb', [ph(), ('lp-sip0', u64(0x6f)), ('lp-sip1', u32(1))])
    ])

    # CPUs: cpu0 (boot) + cpu1 (SMP step 1). Extra cores are gated by the
    # `cpus=N` boot-arg (ml_parse_cpu_topology caps avail_cpus), so cpus=1
    # keeps single-core behavior with this ADT.
    def _cpu_node(idx):
        return node('cpu%d' % idx, [
            ph(),
            ('device_type', cstr('cpu')),
            ('compatible', cstr('arm,cortex-a53') + cstr('ARM,v8')),
            ('reg', u32(idx)),
            ('cpu-id', u32(idx)),
            ('cluster-id', u32(0)),
            ('cluster-type', u32(0)),
            ('die-cluster-id', u32(0)),
            ('cluster-core-id', u32(idx)),
            ('l2-cache-id', u32(0)),
            ('l3-cache-id', u32(0)),
            ('state', cstr('running' if idx == 0 else 'off')),
            ('timebase-frequency', u32(timebase)),
            ('clock-frequency', u32(1555200000)),
            ('bus-frequency', u32(100000000)),
            ('memory-frequency', u32(1600000000)),
            ('peripheral-frequency', u32(timebase)),
            ('fixed-frequency', u32(timebase)),
        ])
    cpu_nodes = [_cpu_node(0), _cpu_node(1), _cpu_node(2), _cpu_node(3)]
    cpus = node('cpus', [ph(), ('#address-cells', u32(1)),
                         ('#size-cells', u32(0))], cpu_nodes)

    if qemu:
        gic_reg = u64(QEMU_GICD - SOC_BASE, QEMU_GICD_SIZE,
                      QEMU_GICC - SOC_BASE, QEMU_GICC_SIZE)
    else:
        gic_reg = u64(GICD - SOC_BASE, GICD_SIZE,
                      GICC - SOC_BASE, GICC_SIZE)

    gic = node('gic', [
        ph(),
        ('compatible', cstr('arm,cortex-a15-gic') + cstr('arm,gic-400') + cstr('arm,gic-v2')),
        ('interrupt-controller', b''),
        ('virtual-timer-intid', u32(vtimer_intid)),
        ('reg', gic_reg),
    ])

    arm_io_children = [
        gic,
        node('wdt', [ph(), ('no-pmu', u32(1))]),
        node('disp0', [
            ph(),
            ('device_type', cstr('display-subsystem')),
            ('compatible', cstr('vivo,display') + cstr('adbe0,t7000')),
            ('canvas-width', u32(FB_W)),
            ('canvas-height', u32(FB_H)),
        ])
    ]

    if qemu:
        arm_io_children.append(
            node('uart0', [
                ph(),
                ('compatible', cstr('arm,pl011')),
                ('reg', u64(0x08000000, 0x1000)),
            ])
        )
    else:
        arm_io_children.append(
            node('sdhci', [
                ph(),
                ('compatible', cstr('qcom,sdhci-msm')),
                ('reg', u64(SDHCI - SOC_BASE, SDHCI_SIZE,
                            SDHCI_CORE - SOC_BASE, SDHCI_CORE_SIZE)),
            ])
        )
        arm_io_children.append(
            node('i2c2', [
                ph(),
                ('compatible', cstr('op2,i2c2') + cstr('qcom,i2c-msm-v2')),
                ('reg', u64(0x78b9000 - SOC_BASE, 0x1000)),  # I2C-5, Synaptics touch
            ])
        )

    arm_io = node('arm-io', [
        ph(),
        ('device_type', cstr('op2-io')),
        ('compatible', cstr('op2-io') + cstr('arm-io')),
        ('soc-generation', cstr('H7')),
        ('#address-cells', u32(2)),
        ('#size-cells', u32(2)),
        ('ranges', u64(0, SOC_BASE, 0x100000000 - SOC_BASE)),
    ], arm_io_children)

    # Ramoops debug console / Framebuffer descriptor for kernel kprintf
    fbcon = node('op2-fbcon', [
        ph(),
        ('reg', u64(RAMOOPS_BASE, RAMOOPS_SIZE)),
        ('width', u32(FB_W)),
        ('height', u32(FB_H)),
        ('stride', u32(FB_STRIDE)),
    ])

    # Jetsam thresholds, read by kern_memorystatus.c through
    # PE_get_default("kern.jetsam_*"), which looks only at /defaults.
    #
    # The arithmetic is
    #     delta    = delta_percentage * atop_64(max_mem) / 100      (5% of RAM)
    #     pressure = (pressure_threshold_percentage / delta_percentage) * delta
    # and both divisions are integer, so any value below delta_percentage
    # truncates to zero. 4/5 == 0, so pressure becomes 0 and
    # memorystatus_action_needed() (`available <= pressure`) is never true:
    # the cull stops. critical_threshold must be truncated the same way or
    # the assert at the top of the pressure-notification path
    # (pressure >= critical_base) fires.
    #
    # Why this is here at all: with the stock 15/5, pressure is 3*delta --
    # 29490 pages, 115 MB -- on a 768 MB device. B141/B153 showed the cull
    # running with memorystatus_available_pages at ~19500 (76 MB), i.e. the
    # pressure test genuinely returning true, and killing ~70 system daemons
    # in the process. Those are the daemons SpringBoard blocks on while it
    # builds the lock screen, so the cull is a plausible route to the M4
    # stall. This is an experiment to isolate that: if SpringBoard still
    # parks on the same unanswered request with the cull disabled, jetsam is
    # exonerated. Revert to the defaults by deleting these two properties.
    #
    # u64, not u32: the variables are `unsigned long` (8 bytes on arm64) and
    # PE_get_default() memcpy()s exactly the DT property size into them.
    defaults = node('defaults', [
        ph(),
        ('no-effaceable-storage', u32(1)),
        ('kern.jetsam_pressure_threshold', u64(4)),
        ('kern.jetsam_critical_threshold', u64(4)),
    ])

    buttons = node('buttons', [
        ph(),
        ('button-names', cstr('volup') + cstr('voldown') + cstr('hold') + cstr('menu')),
        ('opposed-power-vol-buttons', u32(1)),
    ])

    real_product = sanitize_n56ap_node('product', ph)
    product = [real_product] if real_product is not None else []

    options = [node('options', [ph()])]

    pram = node('pram', [ph(), ('reg', u64(panic_base) + u64(PANIC_LOG_SIZE))])

    # Factory identity props (run102 post-mortem): real N56AP carries these as
    # syscfg refs resolved by iBoot; OP2 has no syscfg, so ship literals.
    # Missing serial-number made MGCopyAnswer(@"SerialNumber") return nil,
    # crashing ndoagent (registerDefaults objects[4]) and friends in a
    # SIGABRT loop. Values are synthetic but shape-correct.
    return node('device-tree', [
        ph(),
        ('compatible', cstr('N56AP') + cstr('iPhone7,1') + cstr('vivo,Y21L') + cstr('qcom,msm8916') + cstr('AppleARM')),
        ('model', cstr('iPhone7,1')),
        ('target-type', cstr('N56')),
        ('target-sub-type', cstr('N56AP')),
        ('manufacturer', cstr('Apple Inc.')),
        ('serial-number', cstr('VIVOY21LIOS12')),
        ('mlb-serial-number', cstr('VIVOY21LIOS12MLB01')),
        ('region-info', cstr('LL')),
        ('model-number', cstr('MGA82LL/A')),
        ('regulatory-model-number', cstr('A1522')),
        ('#address-cells', u32(2)),
        ('#size-cells', u32(2)),
    ], [chosen, defaults, cpus, arm_io, fbcon, buttons, pram] + product + options)


if __name__ == '__main__':
    if len(sys.argv) < 2:
        print(f"Usage: {sys.argv[0]} OUT.adt [--dump] [--qemu]", file=sys.stderr)
        sys.exit(1)

    out_file = sys.argv[1]
    is_qemu = '--qemu' in sys.argv
    do_dump = '--dump' in sys.argv

    tree = build(qemu=is_qemu)
    blob = adt.serialize(tree)
    with open(out_file, 'wb') as f:
        f.write(blob)

    print(f"Generated {out_file}: {len(blob)} bytes (qemu={is_qemu})", file=sys.stderr)

    if do_dump:
        parsed_root, _ = adt.parse(blob)
        adt.dump(parsed_root)
