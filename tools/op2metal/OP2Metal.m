/*
 * OP2Metal.m - a Metal driver plugin for the Adreno 306 in MSM8916.
 *
 * THE CONTRACT, READ OUT OF THIS DEVICE'S OWN Metal BINARY
 * -------------------------------------------------------
 * The loader is at Metal.framework 0x182fd84d4 (image base 0x182fa6000 in
 * /System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64). Read again
 * instruction by instruction, it says:
 *
 *   IORegistryEntryCreateCFProperty(svc, CFSTR("MetalPluginName"), 0, 0)
 *   path = [@"/System/Library/Extensions" stringByAppendingPathComponent:name]
 *   path = [path stringByAppendingString:@".bundle"]
 *   bundle = [NSBundle bundleWithPath:path]
 *   cn   = IORegistryEntryCreateCFProperty(svc, CFSTR("MetalPluginClassName"), 0, 0)
 *   cls  = cn ? [bundle classNamed:cn] : nil
 *   if (!cls) cls = [bundle principalClass]
 *   if (![cls isSubclassOfClass:<MTLIOAccelDevice>]) return      <-- 0x182fd8628
 *   dev  = [[cls alloc] initWithAcceleratorPort:svc]
 *   if (dev) MTLAddDevice(dev)
 *   [dev release]
 *
 * THE CORRECTION THAT MATTERS, AND WHY b486 STOPPED
 * -------------------------------------------------
 * The earlier draft of this file recorded that guard as
 * `isSubclassOfClass:[NSObject class]`. It is not. At 0x182fd8600 the loader
 * loads a class from a GOT slot and sends it +class; that slot is
 * 0x1b858c000+0xf48, and the class it holds resolves to
 *
 *     MTLIOAccelDevice -> _MTLDevice -> NSObject
 *
 * so the guard is `[cls isSubclassOfClass:[MTLIOAccelDevice class]]`.
 *
 * A plain `NSObject` subclass -- which is what b486 shipped -- FAILS it, and
 * `cbz w0` at 0x182fd8628 returns from registerService: before the `alloc` at
 * 0x182fd862c. That is exactly b486's result: bundle loaded, +load complete,
 * both protocols found, and -initWithAcceleratorPort: never called. Both class
 * lookups may have succeeded all along; the class was simply the wrong shape.
 *
 * WHY THE DEVICE CLASS IS BUILT AT RUNTIME
 * ----------------------------------------
 * There is no MTLIOAccelDevice header in any SDK, and a class declared at
 * compile time would be found by NSClassFromString before the runtime one and
 * would fail the guard. So:
 *
 *     objc_allocateClassPair(NSClassFromString(@"MTLIOAccelDevice"),
 *                            "OP2MetalDevice", 0)
 *
 * WHY metal=2 (NO MetalPluginClassName) IS THE PATH TO USE
 * -------------------------------------------------------
 * `-[NSBundle classNamed:]` confirms a class belongs to the bundle by
 * comparing its image, and a class created with objc_allocateClassPair has no
 * image of its own -- so classNamed: is the one lookup that can fail for a
 * legitimate reason. `-[NSBundle principalClass]` is a plain NSClassFromString
 * after CFBundle has loaded the executable, which is why the kernel publishes
 * no MetalPluginClassName at metal=2. b488 observed both facts: classNamed:
 * -> nil, principalClass -> OP2MetalDevice.
 *
 * WHY THIS FILE NO LONGER CALLS [super initWithAcceleratorPort:]
 * -------------------------------------------------------------
 * b489 answered it. MTLIOAccelDevice's initialiser (0x182fd8a0c) opens the
 * user client, then at 0x182f9b3a4 does
 *
 *     _dlsym(RTLD_SELF, reply + 0x18)
 *
 * where `reply` is the 600-byte answer to IOConnectCallMethod(sel 2). Our nub
 * zeroes that reply, so reply+0x18 is the empty string and _dlsym returns
 * NULL, and the initialiser releases and returns nil. Selectors 0 and 5 are
 * never reached. **Inheriting Apple's device for free therefore requires
 * Apple's AGX kext ABI**, which is the whole thing we are trying to avoid
 * reimplementing on day one.
 *
 * So this is rung F1: do not call super's accelerator initialiser at all.
 * The class is still an MTLIOAccelDevice subclass, so the guard at
 * 0x182fd8628 passes; the object simply has no accelerator connection behind
 * it, and the methods that need one are stubbed. What that buys is the one
 * thing we cannot guess: **the exact sequence of Metal calls CoreAnimation
 * makes to render a wallpaper**, with each method's real type encoding.
 *
 * BOTH INHERITED METHODS IT STILL USES WERE READ, NOT ASSUMED
 * ----------------------------------------------------------
 * - _MTLDevice -init (0x182fc76c0) does objc_msgSendSuper(super, "init"), then
 *   creates a dispatch queue named "Device serial queue", a libraryBuilder,
 *   reads getenv("MTL_DUMP_LIBRARIES_TO_DIRECTORY"), and sends
 *   [self startCollectingPipelineDescriptors]. It touches NO accelerator
 *   state, so calling it with no connection is safe.
 * - _MTLDevice -initLimits (0x182fc8b5c) is a switch on [self featureProfile].
 *   -featureProfile is implemented by the VENDOR class (AGXA8Device
 *   0x1a16ee5b8), not by the base, so on our class it reaches
 *   +resolveInstanceMethod: and returns 0. The `cmp x0,#0; eq` branch of
 *   initLimits sets a complete, non-zero limit set, so 0 is a valid answer.
 *
 * WHAT IS ALREADY IMPLEMENTED, AND WHAT IS NOT
 * -------------------------------------------
 * MTLAddDevice (0x182fda000) asserts conformsToProtocol: MTLDevice (line 582)
 * and MTLDeviceSPI (line 583), then sends -initLimits, then dispatch_async's
 * the device into _deviceArray. Nothing else. So a device that survives those
 * two asserts and initLimits is a registered device.
 *
 * The factories CoreAnimation needs are NOT on either base class:
 *
 *     newBufferWithLength:options:            AGXA8Device 0x1a16ef12c
 *     newTextureWithDescriptor:               AGXA8Device 0x1a16ef470
 *     newSamplerStateWithDescriptor:          AGXA8Device 0x1a16ef8dc
 *     newDepthStencilStateWithDescriptor:     AGXA8Device 0x1a16ee5d4
 *     newRenderPipelineStateWithDescriptor:error:  AGXA8Device 0x1a16eff7c
 *
 * They are the vendor subclass's job, which is why they fall through to
 * +resolveInstanceMethod: here and get answered by a dummy. The ones that ARE
 * on a base class bypass resolution entirely and must be overridden by hand:
 *
 *     newCommandQueueWithDescriptor:          MTLIOAccelDevice 0x182fd9708
 *     newEvent / newFence                     MTLIOAccelDevice
 *     newIndirectCommandBufferWithDescriptor: MTLIOAccelDevice
 *
 * (_MTLDevice -newCommandQueue is a tail call to newCommandQueueWithDescriptor:
 * with a default descriptor, so overriding the descriptor variant covers all
 * three spellings.)
 *
 * THE RULE THIS FILE KEEPS: never let an assert fire.
 * QuartzCore's Metal backend hard-asserts on a nil pipeline state ("cannot
 * have null pipeline state"), so a stub that returns nil is worse than a stub
 * that returns a dummy -- a nil turns into a brk in a process we cannot
 * symbolise, while a dummy keeps the trace going.
 */
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <mach/mach.h>
#import <dispatch/dispatch.h>
#import <unistd.h>
#import <stdlib.h>
#import <stdio.h>
#import <string.h>
#import <dlfcn.h>

/* Must match OP2KMD.h in the kernel tree. */
#define OP2_KMD_SEL_BASE 0x100
#define OP2_KMD_SEL_LOG  0x107
#define OP2_KMD_SEL_SUBMIT 0x104

/*
 * F4's submission ABI, copied field for field from OP2KMD.h. There is no
 * shared header across this boundary on purpose: the plugin is built by a
 * different toolchain against a different SDK, and a struct that drifts
 * silently is worse than one that is visibly duplicated.
 */
#define OP2_KMD_SUB_FILL 1u
#define OP2_KMD_SUB_DRAW 2u
/* b514 -- F4b-2a: the draw with the fragment program chosen by name. */
#define OP2_KMD_SUB_SHADED 3u
/*
 * b554 -- F4b-2a: the name WITHOUT the draw.
 *
 * b553 measured that the fragment program is decided by the page's content at
 * the FIRST draw of the boot, and b552 measured that the first draw happens 65
 * draws before the first submission that carried a name. So a name that can
 * only travel inside a draw is a name that always arrives too late -- which is
 * precisely what every boot from b514 to b553 showed.
 *
 * This kind lets +load say the name on its own, with no device, no queue, no
 * texture and no surface. b552's log has the plugin loading 65 draws ahead of
 * the first fetch, so +load is early enough if anything in userland is.
 */
#define OP2_KMD_SUB_DECLARE 4u
/*
 * b650 -- M6.3: the client's geometry crosses to the kernel, and nothing is
 * drawn. `drawIndexedPrimitives` has been a log-only stub since b493; b649
 * recorded the quad's SHAPE but not its VALUES. This carries 4 vertices at the
 * pipeline's stride plus six u16 indices, so the kernel can log what the client
 * actually wrote. Drawing is a separate boot on purpose -- a wrong colour must
 * not be able to implicate the transport, and a good transport must not be
 * claimable from a colour.
 *
 * The sizes are duplicated here for the same reason the struct is: this bundle
 * is built by a different toolchain against a different SDK, and a payload size
 * that drifts silently would read as "the kernel dropped my bytes".
 */
#define OP2_KMD_SUB_QUAD 5u
#define OP2_KMD_VMAX_VERTS 4u
#define OP2_KMD_VMAX_STRIDE 64u
#define OP2_KMD_VMAX_BYTES (OP2_KMD_VMAX_VERTS * OP2_KMD_VMAX_STRIDE)
#define OP2_KMD_IMAX_BYTES 12u
/*
 * The one name b554 declares. fo1 -- HALF -- and not fo2, and the choice is
 * the experiment: the kernel's initialiser is index 2 (b553), so the incumbent
 * colour is 0x40404040 and a declare that takes must move it to 0x80808080. A
 * declare of fo2 would predict the colour already on the panel and could pass
 * with nothing having happened.
 */
/*
 * b655 -- fo3, AND THE REASON IS THAT b654'S CRITERION COULD NOT FAIL.
 *
 * b654 declared fo4 and read `0xff800000`. That dword was taken to mean "fo1
 * executed, so the declare does not reach the pipe". It does not mean that.
 * fo4 is
 *
 *     mul.f32 r1.x, r0.x, c2.x      c2.x = 1/1242
 *     mul.f32 r1.y, r0.y, c2.y      c2.y = 1/512
 *     sam.f32 r0.xyzw, r1.xy, s#0, t#0
 *
 * so with r0 = (0,0) its UV is (0,0) and it samples texel (0,0) -- the SAME
 * dword fo1's constant UV produces. "fo1 ran" and "fo4 ran with a zero
 * fragment coordinate" are therefore one reading, and the coordinate is
 * exactly the thing under suspicion. A criterion whose two hypotheses print
 * the same value is not a criterion.
 *
 * fo3 is kIr3FsTelltale: a CONSTANT 0xffbf8040, no register read at all. No
 * coordinate, no sampler, nothing a missing input can flatten. So the dword
 * separates the two worlds for the first time:
 *
 *   0xffbf8040   the declare selects the program and the pipe executes it
 *                -> the program was never closed; the coordinate is the fault
 *   0xff800000   the declare does not select, and b554's result needs a cause
 *
 * And 0xffbf8040 has never appeared in this series, so it cannot be reached
 * by accident.
 */
#define OP2_DECLARE_NAME "ca_uber_fragment_lp0_cp0_fo3"
/*
 * b654 -- fo1 UNTIL NOW, AND WHY IT HAD TO CHANGE.
 *
 * b554 declared fo1 (kIr3SamTex) to prove the declare itself works: predicted
 * 0x80808080, measured 0x80808080, and the program on the page at the first
 * fetch was the one the declare selected. That experiment succeeded and the
 * mechanism has been left alone since -- which is why every draw in this
 * project, including the client's own quad, has been running fo1.
 *
 * fo1 is `mov r1.x, c0.x`. It never reads r0, so its UV is a CONSTANT: every
 * fragment samples texel (0,0) and the surface comes out one flat colour no
 * matter what the geometry is. §7.197's arithmetic proved exactly that -- the
 * `mul` by c0.z never executed, because the executing program contains no mul.
 * So b641-b643 were measuring fo1's output while attributing it to fo4's.
 *
 * fo4 is kIr3FragCoordTex -- `mul r1.x, r0.x, c2.x`. It is the only program in
 * the table that reads the fragment coordinate, and it has therefore NEVER
 * ACTUALLY EXECUTED in this project. Declaring it is what gives the coordinate
 * question a subject that can answer.
 *
 * It goes together with the kernel's GRAS_CL_CLIP_CNTL.ZCOORD|WCOORD bits
 * (A306_D4_CLIP_COORD): fo4 without the coordinate still samples r0 = (1,1),
 * one texel, and the clip bits without fo4 change nothing because fo1 ignores
 * r0. Neither half is a measurement alone, which is why they ship together
 * rather than as a bisect.
 *
 * THE PREDICTION IS ONE NUMBER: distinct dwords > 1. A ramp means r0 is
 * delivered and M6.1's varying plumbing has a foundation. One dword means the
 * coordinate is absent for a reason the mask does not reach.
 */
/*
 * kIOReturnNotFound, taken from the header rather than typed out.
 *
 * This matters: the refusal returns kIOReturnError (0xe00002bc) as the METHOD
 * result and kIOReturnNotFound (0xe00002f0) in out.status. The two differ by
 * one byte, and a hand-copied constant would have compared against the wrong
 * one and reported every correct refusal as a failure. IOReturn.h is a header
 * of #defines only, so including it links nothing.
 */
#include <IOKit/IOReturn.h>

struct op2_kmd_submit {
	uint32_t version;
	uint32_t kind;
	uint32_t surface_id;
	uint32_t offset;
	uint32_t words;
	uint32_t pattern;
	/*
	 * b514 -- the names the b494 display list recorded. fsName SELECTS the
	 * program in the kernel's table; vsName is carried and logged but
	 * selects nothing yet. Appended, so a FILL is unaffected.
	 */
	char fsName[32];
	char vsName[32];
	/*
	 * b515 -- which copy of the fragment program carries the selection:
	 * 0 = the page at offset 984, 1 = the block-6 upload, 2 = both.
	 */
	uint32_t fsWhere;
	/*
	 * b650 -- the client's geometry. Appended, so every earlier offset is
	 * unchanged. `vStride` is the pipeline's own stride; `vBytes`/`iBytes`
	 * say how much of the arrays is real. The kernel clamps and reports
	 * back what it read, so "sent nothing" and "dropped it" differ.
	 */
	uint32_t vCount;
	uint32_t vStride;
	uint32_t vBytes;
	uint32_t iCount;
	uint32_t iBytes;
	uint8_t  vData[OP2_KMD_VMAX_BYTES];
	uint8_t  iData[OP2_KMD_IMAX_BYTES];
};

struct op2_kmd_submit_out {
	uint32_t version;
	uint32_t ok;
	uint32_t landed;
	uint32_t words;
	uint32_t wrong;
	uint32_t first;
	uint32_t us;
	uint32_t status;
	uint64_t phys;
	/* F4b-1: the draw's footprint. A fill leaves these zero. */
	uint32_t box;
	uint32_t total;
	uint32_t changed;
	uint32_t outside;
	uint32_t minRow, maxRow, minCol, maxCol;
	/* b501: the control draw into the kernel's own page. */
	uint32_t ctlLanded;
	uint32_t ctlChanged;
	uint32_t ctlTotal;
	uint32_t ctlFirst;
	/* b505: where in the tail the CP stopped (see OP2KMD.h). */
	uint32_t tailWait;
	uint32_t tailZpass;
	uint32_t tailFlush;
	/* b650: what the kernel actually received, so a null is attributable. */
	uint32_t vGot;
	uint32_t iGot;
};

/*
 * Where the bundle lives. The loader builds this path itself from the
 * accelerator's MetalPluginName property; the plugin needs the same string so
 * it can answer questions about its own bundle.
 */
#define OP2_BUNDLE_PATH @"/System/Library/Extensions/OP2Metal.bundle"

/* The base class the loader's guard demands. */
#define OP2_BASE_CLASS  "MTLIOAccelDevice"

/* The class we create at runtime, and name in NSPrincipalClass. */
#define OP2_DEVICE_CLASS "OP2MetalDevice"

/* The object every stubbed factory returns. */
#define OP2_DUMMY_CLASS "OP2MetalDummy"

struct op2_kmd_log {
	uint32_t version;
	uint32_t len;
	char     msg[200];
};

static io_connect_t gConn = 0;
static bool         gConnTried = false;
static Class        gDeviceClass = Nil;

/*
 * The one device object. It exists because a dummy must be able to answer
 * -device with THE device, not with another dummy -- see -[OP2MetalDummy
 * device] below, which is the fix for b490's crash.
 */
static id           gDevice = nil;

/*
 * The IOSurface id CoreAnimation handed us at
 * newTextureWithDescriptor:iosurface:plane:, i.e. F3's bridge. F4 needs it:
 * the kernel resolves an id to a physical address, and this is the only name
 * the two sides share.
 */
static uint32_t     gSurfaceId;
/*
 * b539 -- TWO LATCHES, BECAUSE THEY ANSWER TWO QUESTIONS.
 *
 * gSurfaceId is "the last surface, any size" and it is what the F4 fill
 * uses: a 256x1 surface is perfectly adequate for a 256-word fill, and it
 * was adequate in every boot before b538. b538 gave the size test to this
 * name, which disabled the fill in sixteen SpringBoard processes -- a
 * change meant for the arm sweep alone, with a side effect nobody asked
 * for. The fill is back on the old rule.
 *
 * gBoxSurfaceId is "the first surface that can hold the box" and it is the
 * arm sweep's target. It is never replaced, so every pass of every sweep
 * draws into the same surface and a difference between two passes cannot be
 * a difference of target. `gBoxRejected` counts the ones that could not
 * hold it, so a boot that latches nothing can say why.
 */
static uint32_t     gBoxSurfaceId;
static uint32_t     gBoxW;
static uint32_t     gBoxH;
static uint32_t     gBoxRejected;
static bool         gFillTried;
static bool         gDrawTried;
/*
 * b514 -- F4b-2a: the name-selects-program submission.
 *
 * b539 -- ONCE PER PROCESS WAS THE MEASUREMENT'S LIMIT, NOT ITS DESIGN.
 * gShadedTried made the sweep a one-shot, which was right while a sweep
 * could wedge the pipe. With the target chosen by size and the refusals
 * gone (b538), the only thing one-shot bought was a single sample per arm:
 * of seventeen processes that load the bundle, exactly one (backboardd)
 * holds a surface that can take the box, and it swept once. Eight passes
 * from that one process make the table eight samples deep instead of one.
 */
#define OP2_SHADED_PASSES 8
static uint32_t     gShadedPass;

/* Defined below, next to the surface-id lookup it depends on. */
static void         op2_fill_once(void);
static void         op2_draw_once(void);
static void         op2_shaded_once(void);

@interface OP2MetalDummy : NSObject
{
@public
	/*
	 * A dummy that answers every getter with a fresh dummy is not harmless:
	 * b492 died on `pixelFormat (4301506624) is not a valid MTLPixelFormat`,
	 * where 0x100604000 was a POINTER handed back for an enum. So the
	 * fields CoreAnimation actually reads are carried, and default to
	 * something legal rather than to zero (0 is MTLPixelFormatInvalid).
	 */
	unsigned long pixelFormat;   /* MTLPixelFormatBGRA8Unorm */
	unsigned long width;
	unsigned long height;
	unsigned long length;

	/*
	 * b493: -contents returned NULL and the caller memcpy'd 32 bytes into
	 * it (far=0, esr=0x92000045, x2=0x20). A buffer's storage is not an
	 * identity question -- it is memory the framework writes through -- so
	 * it has to be real. See op2_dummy_buffer().
	 */
	void         *bytes;
	unsigned long bytesLen;

	/* b493: the completed handler, invoked at commit so that nothing that
	 * waits on it can wait for ever. */
	id            handler;
}
@end

/*
 * Open the accelerator's user client. Failure is not fatal: logging stops.
 *
 * This is a SECOND connection to the same service the plugin was handed; it
 * exists so that +load and any early failure can talk before the device object
 * exists. The device object has no connection at all under the stub route.
 */
static io_connect_t
op2_connection(void)
{
	io_iterator_t iter = 0;
	io_service_t  svc  = 0;
	io_connect_t  conn = 0;

	if (gConnTried) {
		return gConn;
	}
	gConnTried = true;

	/*
	 * Both kIOMasterPortDefault and IOMasterPort are marked unavailable in
	 * a current iOS SDK (they are still exported by the runtime -- Metal's
	 * own registerDevices calls IOMasterPort and logs "IOMasterPort failed"
	 * when it does not succeed). The supported spelling of the same thing
	 * is a null master port, which is what kIOMainPortDefault expands to.
	 */
	if (IOServiceGetMatchingServices(MACH_PORT_NULL,
	    IOServiceMatching("AGXAccelerator"), &iter) != KERN_SUCCESS) {
		return 0;
	}
	svc = IOIteratorNext(iter);
	IOObjectRelease(iter);
	if (svc == 0) {
		return 0;
	}
	if (IOServiceOpen(svc, mach_task_self(), 1, &conn) != KERN_SUCCESS) {
		IOObjectRelease(svc);
		return 0;
	}
	IOObjectRelease(svc);
	gConn = conn;
	return conn;
}

/*
 * The plugin's only diagnostic channel. Formatted here, printed by the kernel
 * as "OP2 METAL: ...", so it lands on the serial console next to everything
 * else we measure.
 */
static void
op2_log(NSString *fmt, ...)
{
	va_list ap;
	struct op2_kmd_log m;
	io_connect_t conn;
	size_t       outSize = 0;
	NSString    *s;
	const char  *utf8;
	size_t       n;

	va_start(ap, fmt);
	s = [[NSString alloc] initWithFormat:fmt arguments:ap];
	va_end(ap);

	conn = op2_connection();
	if (conn == 0) {
		return;
	}
	memset(&m, 0, sizeof(m));
	m.version = 1;
	utf8 = [s UTF8String];
	n = utf8 ? strlen(utf8) : 0;
	if (n > sizeof(m.msg) - 1) {
		n = sizeof(m.msg) - 1;
	}
	if (n > 0) {
		memcpy(m.msg, utf8, n);
	}
	m.len = (uint32_t)n;

	IOConnectCallStructMethod(conn, OP2_KMD_SEL_LOG, &m, sizeof(m),
	    NULL, &outSize);
}

/*
 * b554 -- SAY THE NAME AT +load, BEFORE THE FIRST DRAW EXISTS.
 *
 * THE DEFECT THIS FIXES IS A LIFECYCLE ONE, NOT A REGISTER ONE. b553 put a
 * third program on the FS page at the first draw and the box came back
 * 0x40404040, so the page's content at that instant is what the SP runs for
 * the rest of the boot. b552 put the same program there at draw 66 -- with the
 * right address, the right offset and a flushed dcache -- and the box did not
 * move. The difference between those two boots was never the bytes; it was
 * whether a name existed when the first fetch happened.
 *
 * Until now a name could only reach the kernel inside a submission that also
 * drew, and by then the draw it would have named was 65 draws old. +load is
 * the one place in the plugin that runs before any of that: b552's own log has
 * `plugin loaded (pid 46 backboardd)` and then the first `C3Y: step` sixty-five
 * draws later. So the name is said here, and the kernel's DECLARE line reports
 * how many draws had already happened when it arrived -- which is the
 * measurement, and it is 0 or it is not.
 *
 * Nothing here needs a device, a queue, a texture or a surface: the request is
 * a name and nothing else. That is deliberate, because at +load none of those
 * exist yet.
 */
static bool gDeclareTried;

static void
op2_declare_once(void)
{
	struct op2_kmd_submit in;
	struct op2_kmd_submit_out out;
	size_t outSize;
	io_connect_t conn;
	kern_return_t kr;

	if (gDeclareTried) {
		return;
	}
	gDeclareTried = true;

	conn = op2_connection();
	if (conn == 0) {
		/*
		 * Say so rather than return silently: a boot with no DECLARE
		 * line must be distinguishable from a boot whose DECLARE was
		 * refused, and this is the third case.
		 */
		op2_log(@"b554: no user client -- the name cannot be declared");
		return;
	}

	memset(&in, 0, sizeof(in));
	in.version = 1;
	in.kind    = OP2_KMD_SUB_DECLARE;
	strncpy(in.fsName, OP2_DECLARE_NAME, sizeof(in.fsName) - 1);

	memset(&out, 0, sizeof(out));
	outSize = sizeof(out);
	kr = IOConnectCallStructMethod(conn, OP2_KMD_SEL_SUBMIT,
	    &in, sizeof(in), &out, &outSize);
	/*
	 * out.status, not kr, is where a refusal is reported (b515): IOKit does
	 * not copy the structure output back on an error return, so the call
	 * succeeds and the request is refused in the structure. Reading kr
	 * alone would call every correct refusal a transport failure.
	 */
	op2_log(@"b554: DECLARE \"%s\" -> kr 0x%x ok %u status 0x%x",
	    OP2_DECLARE_NAME, (unsigned)kr, out.ok, (unsigned)out.status);
}

/*
 * Log each distinct selector once, then count. A render loop calls the same
 * handful of methods thousands of times; without this the console would carry
 * nothing else. The order of these lines is the order of first use, which is
 * the call sequence this boot exists to capture.
 */
#define OP2_SEEN_SLOTS 512
static const char *gSeenName[OP2_SEEN_SLOTS];
static uint32_t    gSeenCount[OP2_SEEN_SLOTS];

static void
op2_note_once(const char *who, const char *sel)
{
	uint32_t h = 2166136261u;
	const char *p;

	for (p = sel; *p != '\0'; p++) {
		h = (h ^ (uint8_t)*p) * 16777619u;
	}
	h &= (OP2_SEEN_SLOTS - 1);

	if (gSeenName[h] != NULL && strcmp(gSeenName[h], sel) == 0) {
		gSeenCount[h]++;
		return;
	}
	if (gSeenName[h] == NULL) {
		gSeenName[h] = sel;
		gSeenCount[h] = 1;
		op2_log(@"CALL   %s %s", who, sel);
		return;
	}
	/* Collision: report it rather than silently dropping a selector. */
	op2_log(@"CALL   %s %s (slot %u busy with %s after %u calls)",
	    who, sel, h, gSeenName[h], gSeenCount[h]);
}

/*
 * The real type encoding for a selector, taken from the protocols the loader
 * itself asserts on. This is worth doing properly rather than defaulting to
 * "@@:": the encoding is what tells us, from a log we can only read once,
 * whether CoreAnimation wanted a texture, a count, or a float.
 *
 * Both protocols are already added to the device class because MTLAddDevice
 * requires conformance, so this costs nothing extra.
 */
static const char *
op2_sel_types(SEL sel)
{
	/*
	 * Every protocol a dummy can be asked to conform to, not just the two the
	 * device class needs. b492 showed why this matters: `pixelFormat` is
	 * declared on MTLTexture, so with only MTLDevice/MTLDeviceSPI in this
	 * list it fell to the "@@:" default, returned a POINTER for an enum, and
	 * backboardd died on `pixelFormat (4301506624) is not a valid
	 * MTLPixelFormat`. A wrong kind here is worse than no kind.
	 */
	static const char *proto_names[] = {
		"MTLDeviceSPI", "MTLDevice",
		"MTLTexture", "MTLBuffer", "MTLResource",
		"MTLCommandQueue", "MTLCommandBuffer", "MTLCommandEncoder",
		"MTLRenderCommandEncoder", "MTLComputeCommandEncoder",
		"MTLBlitCommandEncoder", "MTLParallelRenderCommandEncoder",
		"MTLRenderPipelineState", "MTLComputePipelineState",
		"MTLDepthStencilState", "MTLSamplerState",
		"MTLLibrary", "MTLFunction",
		"MTLTextureDescriptor", "MTLRenderPassDescriptor",
		"MTLCommandQueueDescriptor", "MTLRenderPipelineDescriptor",
		"MTLSamplerDescriptor", "MTLDepthStencilDescriptor",
	};
	int i;

	for (i = 0; i < (int)(sizeof(proto_names) / sizeof(proto_names[0])); i++) {
		Protocol *p = objc_getProtocol(proto_names[i]);
		struct objc_method_description md;

		if (p == NULL) {
			continue;
		}
		md = protocol_getMethodDescription(p, sel, NO, YES);
		if (md.types != NULL) {
			return md.types;
		}
		md = protocol_getMethodDescription(p, sel, YES, YES);
		if (md.types != NULL) {
			return md.types;
		}
	}
	return NULL;
}

/*
 * +1, deliberately.
 *
 * These IMPs are installed on selectors that CoreAnimation treats as owning
 * factories (newTextureWithDescriptor:, newBufferWithLength:options:, ...), so
 * the caller will release the result. Under ARC a plain `return [[X alloc]
 * init]` from a function returning id is autoreleased (+0), and a +0 object
 * handed to a caller that releases it is an over-release -- a crash inside the
 * render server, which is the one failure this boot cannot afford because it
 * would be indistinguishable from the stub being wrong. Returning +1 is also
 * the safe direction for any +0 selector: it leaks rather than dangles.
 */
static id __attribute__((ns_returns_retained))
op2_dummy(void)
{
	OP2MetalDummy *d = [[OP2MetalDummy alloc] init];

	d->pixelFormat = 80;    /* MTLPixelFormatBGRA8Unorm */
	d->width  = 1;
	d->height = 1;
	d->length = 4096;
	return d;
}

/*
 * A BUFFER DUMMY THAT HAS STORAGE
 * ------------------------------
 * b493 reached `newBufferWithLength:options:` and then `contents`, which the
 * resolver answered with 0, and the very next instruction wrote 32 bytes to
 * NULL (far=0, esr=0x92000045 = write, translation fault, level 1; x2=0x20).
 *
 * So -contents is not a question about identity -- it is memory the framework
 * writes THROUGH, and no value short of real writable memory is correct. Each
 * buffer gets its own allocation, because two buffers aliasing would make the
 * vertex data recorded at the draw call belong to whichever buffer was created
 * last.
 *
 * The budget exists because a render loop creates buffers continuously and
 * nothing here ever frees them (backboardd is restarted by the crash it is
 * being driven into, but not reliably). Once the budget is spent, a single
 * shared scratch block is grown to the largest request seen and handed out
 * instead: correctness of CONTENTS is lost, but the size stays right, so a
 * write cannot run off the end.
 */
#define OP2_BUF_BUDGET (32UL * 1024 * 1024)
static unsigned long gBufBudget = OP2_BUF_BUDGET;
static void         *gScratch;
static unsigned long gScratchLen;

static id __attribute__((ns_returns_retained))
op2_dummy_buffer(unsigned long len)
{
	OP2MetalDummy *d = op2_dummy();

	d->length = len;
	if (len != 0 && len <= gBufBudget) {
		d->bytes = calloc(1, len);
		if (d->bytes != NULL) {
			gBufBudget -= len;
			d->bytesLen = len;
		}
	}
	if (d->bytes == NULL) {
		if (len > gScratchLen) {
			free(gScratch);
			gScratch = calloc(1, len);
			gScratchLen = gScratch != NULL ? len : 0;
		}
		d->bytes    = gScratch;
		d->bytesLen = gScratchLen;
	}
	return d;
}

/*
 * The display list's payload, printed as numbers rather than as a pointer.
 * Bounded hard: IOLog truncates near 250 characters, so 8 values is what fits
 * on a line that still says which selector produced it.
 */
static void
op2_log_floats(const char *tag, const void *p, unsigned long n)
{
	const float *f = (const float *)p;
	char buf[128];
	int  k = 0;
	unsigned long i;

	if (p == NULL || n < 4) {
		op2_log(@"  %s (none)", tag);
		return;
	}
	buf[0] = '\0';
	for (i = 0; i + 4 <= n && i < 32; i += 4) {
		k += snprintf(buf + k, sizeof(buf) - (size_t)k, "%s%.2f",
		    i == 0 ? "" : " ", (double)f[i / 4]);
		if (k > (int)sizeof(buf) - 24) {
			break;
		}
	}
	op2_log(@"  %s [%lu B] %s", tag, n, buf);
}

static void
op2_log_u16(const char *tag, const void *p, unsigned long n)
{
	const uint16_t *v = (const uint16_t *)p;
	char buf[128];
	int  k = 0;
	unsigned long i;

	if (p == NULL || n < 2) {
		op2_log(@"  %s (none)", tag);
		return;
	}
	buf[0] = '\0';
	for (i = 0; i + 2 <= n && i < 32; i += 2) {
		k += snprintf(buf + k, sizeof(buf) - (size_t)k, "%s%u",
		    i == 0 ? "" : " ", (unsigned)v[i / 2]);
		if (k > (int)sizeof(buf) - 24) {
			break;
		}
	}
	op2_log(@"  %s [%lu B] %s", tag, n, buf);
}

/*
 * The function names, each once. This is the one datum rung F4 cannot work
 * without: QuartzCore asks for a name out of default.metallib, so the set of
 * names IS the set of ir3 shaders the driver has to provide. A selector is
 * logged once by op2_note_once; a name needs its own set, because every name
 * arrives through the same selector.
 */
#define OP2_NAME_SLOTS 32
static const char *gName[OP2_NAME_SLOTS];
static uint32_t    gNameCount;

static void
op2_note_name(const char *n)
{
	uint32_t i;

	if (n == NULL) {
		return;
	}
	for (i = 0; i < gNameCount; i++) {
		if (strcmp(gName[i], n) == 0) {
			return;
		}
	}
	if (gNameCount >= OP2_NAME_SLOTS) {
		op2_log(@"FUNCTION %s (name table full at %u)", n, gNameCount);
		return;
	}
	gName[gNameCount++] = n;
	op2_log(@"FUNCTION %s (%u so far)", n, gNameCount);
}

/* Argument lines are capped the same way: the first few say what the work is,
 * the rest say only that it repeats. */
#define OP2_ARG_LOGS 24
static uint32_t gArgLogs;

/*
 * b649 -- ASK BEFORE SENDING. b648 died here, and the mechanism is worth
 * stating in full because the damage was total and the cause was one line.
 *
 * `op2_msg_ul(..., "count")` on the vertex attribute array sent a selector
 * the runtime object does not implement. The class is not the documented
 * `MTLVertexAttributeDescriptorArray`; it is
 * `MTLVertexAttributeDescriptorArrayInternal`, and it has no `-count`. The
 * send raised NSInvalidArgumentException, nothing caught it, and backboardd
 * TERMINATED -- 27 times in one boot, once per respawn:
 *
 *   |backboardd| -[MTLVertexAttributeDescriptorArrayInternal count]:
 *               unrecognized selector sent to instance 0x103d17cc0
 *
 * A probe that can kill the process it probes measures nothing at all, and
 * the failure is indistinguishable from the client declining to draw. So the
 * guard belongs in the HELPER, not at each call site: a getter that is
 * absent returns 0/nil and the caller's existing nil checks handle it.
 *
 * This is a logging change and nothing else -- `op2_new_pipeline` still
 * returns `op2_dummy()`, so the pipeline the client gets is byte-identical
 * to b648's. The only difference is that the client survives to use it.
 */
static bool
op2_responds(id obj, const char *sel)
{
	if (obj == nil) {
		return false;
	}
	return ((bool (*)(id, SEL, SEL))objc_msgSend)(obj,
	    sel_registerName("respondsToSelector:"), sel_registerName(sel));
}

/* Typed message send, so a descriptor's own getters can be read without
 * importing Metal headers (no framework is linked -- see build.sh). */
static unsigned long
op2_msg_ul(id obj, const char *sel)
{
	if (!op2_responds(obj, sel)) {
		return 0;
	}
	return ((unsigned long (*)(id, SEL))objc_msgSend)
	    (obj, sel_registerName(sel));
}

/* b648 -- the two typed sends the vertex descriptor needs: one returning an
 * object, and one taking an index. The array accessors are
 * -objectAtIndexedSubscript:, so a send with no argument would read garbage. */
static id
op2_msg_id(id obj, const char *sel)
{
	if (!op2_responds(obj, sel)) {
		return nil;
	}
	return ((id (*)(id, SEL))objc_msgSend)(obj, sel_registerName(sel));
}

static id
op2_msg_id1(id obj, const char *sel, unsigned long a0)
{
	if (!op2_responds(obj, sel)) {
		return nil;
	}
	return ((id (*)(id, SEL, unsigned long))objc_msgSend)
	    (obj, sel_registerName(sel), a0);
}

static unsigned long
op2_msg_ul1(id obj, const char *sel, unsigned long a0)
{
	if (obj == nil) {
		return 0;
	}
	return ((unsigned long (*)(id, SEL, unsigned long))objc_msgSend)
	    (obj, sel_registerName(sel), a0);
}

/*
 * b648 -- M6.3, THE ONE THING THE CLIENT'S DRAW CANNOT BE INTERPRETED WITHOUT.
 *
 * The client issues ONE quad -- `count=6 itype=0`, indices `0 1 2 2 3 0`,
 * viewport 1242x2208 -- and `drawIndexedPrimitives` drops it. To make that
 * submit, the kernel has to put the client's VERTICES in the vertex page, and
 * it cannot do that without knowing three numbers the plugin has never
 * recorded: the vertex STRIDE, and the OFFSET and FORMAT of the position
 * attribute inside a vertex.
 *
 * Those three live in the pipeline descriptor's `vertexDescriptor`, and this
 * method has returned a dummy without reading anything since b493 -- the log
 * says so on every frame: `MISS O newRenderPipelineStateWithDescriptor:error:
 * ... -> dummy`.
 *
 * WHY THIS BOOT ONLY RECORDS. The stride could be inferred by staring at the
 * logged floats, and that is precisely the kind of inference this project has
 * paid for repeatedly (`RULES.md`: a premise quoted from a comment is not a
 * measurement). A wrong stride produces a draw that retires, writes pixels and
 * means nothing -- the failure mode that looks exactly like success. So this
 * boot measures the three numbers and draws nothing new.
 *
 * EVERY SEND IS GUARDED BY A NIL CHECK, and the descriptor is only read when
 * the client actually supplied one. A crash here is a boot that never reaches
 * the log, which costs a cycle and tells nothing.
 */
#define OP2_PIPE_LOGS 8
static uint32_t gPipeLogs;

/*
 * b650 -- M6.3's three remembered facts, declared here because
 * op2_new_pipeline (below) is what learns the stride, and the draw stub that
 * sends them is much further down. See op2_submit_quad for what they mean.
 */
static const uint8_t *gVB0;
static unsigned long  gVB0Len;
static unsigned long  gVStride;
static uint32_t       gQuadTried;

/*
 * b665 -- THE DRAW-LIST BOOT.
 *
 * b650-b664 established what the KERNEL does with a draw. They never
 * established that the CLIENT produces more than one of them, because
 * `gQuadTried` made the plugin a one-shot: the first draw was forwarded and
 * every later one returned immediately. That was the right call while the
 * question was "can one draw be decoded at all", and it is the wrong call now:
 * the goal is wallpaper and animation, and an animation is many draws per
 * second. A driver that forwards exactly one draw per boot can render exactly
 * one frame, forever.
 *
 * So this boot counts and forwards a BOUNDED number of draws and logs every
 * one it sees. The bound exists because the ring is a 256 KiB circular buffer
 * that keeps the TAIL: an unbounded number of submissions would push the
 * early evidence out and leave a capture that describes only the last frame.
 *
 *   gDrawsSeen  every client draw, counted whether forwarded or not
 *   gQuadsSent  how many were actually put on the wire
 *
 * The pair is the measurement. `gDrawsSeen` alone says the client is drawing;
 * `gQuadsSent` says the kernel saw them. If the two diverge, the plugin is the
 * gate; if `gDrawsSeen` is 1, CoreAnimation really is drawing once and the
 * problem is upstream of here.
 */
#define OP2_QUAD_MAX     16U   /* submissions per boot, bounded for the ring */
#define OP2_DRAW_LOG     48U   /* one line per draw, then a periodic summary */
#define OP2_DRAW_SUMMARY 256U  /* summary every N draws after the log cap */

static uint32_t gDrawsSeen;
static uint32_t gQuadsSent;

static id __attribute__((ns_returns_retained))
op2_new_pipeline(id self, SEL _cmd, id desc, id *err)
{
	(void)self;
	(void)_cmd;
	(void)err;

	if (desc != nil && gPipeLogs < OP2_PIPE_LOGS) {
		id vd = op2_msg_id(desc, "vertexDescriptor");
		id fn = op2_msg_id(desc, "fragmentFunction");
		id vfn = op2_msg_id(desc, "vertexFunction");
		const char *fname = "?";
		const char *vname = "?";
		unsigned long stride = 0, nattr = 0, i;
		/* b649: read once, printed after the summary line. */
		unsigned long aFmt[4] = { 0, 0, 0, 0 };
		unsigned long aOff[4] = { 0, 0, 0, 0 };
		unsigned long aBuf[4] = { 0, 0, 0, 0 };

		if (fn != nil) {
			const char *s = ((const char *(*)(id, SEL))objc_msgSend)
			    (op2_msg_id(fn, "name"),
			    sel_registerName("UTF8String"));
			if (s != NULL) {
				fname = s;
			}
		}
		if (vfn != nil) {
			const char *s = ((const char *(*)(id, SEL))objc_msgSend)
			    (op2_msg_id(vfn, "name"),
			    sel_registerName("UTF8String"));
			if (s != NULL) {
				vname = s;
			}
		}
		gPipeLogs++;
		if (vd == nil) {
			/*
			 * No vertex descriptor is a RESULT, not a failure: a
			 * pipeline that fetches from buffers has one, and a
			 * pipeline that does not says so by its absence.
			 */
			op2_log(@"PIPE %u NO vertexDescriptor vs %s fs %s",
			    gPipeLogs, vname, fname);
			return op2_dummy();
		}
		stride = op2_msg_ul(
		    op2_msg_id1(op2_msg_id(vd, "layouts"),
		    "objectAtIndexedSubscript:", 0), "stride");
		/*
		 * b650 -- the stride is the vertex spacing the CLIENT declared,
		 * and the draw stub needs it to know how far apart its four
		 * vertices are. Recorded even when it is 0, because 0 is a
		 * measurement too: a 0 here makes op2_submit_quad refuse by
		 * name instead of sending four overlapping vertices.
		 */
		gVStride = stride;
		/*
		 * b649 -- THE ATTRIBUTES ARE READ FIRST, AND THE SUMMARY LINE
		 * REPORTS HOW MANY ANSWERED.
		 *
		 * b648 asked the array for `-count`, which this runtime does
		 * not implement, and the exception killed backboardd (see
		 * op2_responds). The count is now MEASURED -- the number of
		 * slots that returned an object -- instead of REQUESTED, which
		 * is the stronger of the two anyway: a class that answers
		 * `-count` can still answer it wrongly, and the loop below is
		 * the only thing that actually walks the array.
		 *
		 * The reads happen before the summary line so the line's shape
		 * is unchanged for every existing reader, and the per-attribute
		 * lines still follow it in index order.
		 */
		for (i = 0; i < 4; i++) {
			id a = op2_msg_id1(op2_msg_id(vd, "attributes"),
			    "objectAtIndexedSubscript:", i);

			if (a == nil) {
				break;
			}
			aFmt[i] = op2_msg_ul(a, "format");
			aOff[i] = op2_msg_ul(a, "offset");
			aBuf[i] = op2_msg_ul(a, "bufferIndex");
			nattr++;
		}
		op2_log(@"PIPE %u vstride %lu attr %lu vs %s fs %s",
		    gPipeLogs, stride, nattr, vname, fname);
		/*
		 * Every layout's stride, not just buffer 0's. An attribute
		 * names its `bufferIndex`, and reading layout 0 while the
		 * position came from buffer 1 would be the b562 defect again:
		 * two numbers that must be compared and never were.
		 */
		for (i = 0; i < 3; i++) {
			id l = op2_msg_id1(op2_msg_id(vd, "layouts"),
			    "objectAtIndexedSubscript:", i);

			if (l == nil) {
				break;
			}
			op2_log(@"  PIPE layout %lu stride %lu",
			    i, op2_msg_ul(l, "stride"));
		}
		/*
		 * b648 -- FOUR ATTRIBUTES UNCONDITIONALLY, NOT `count` OF THEM.
		 *
		 * `MTLVertexAttributeDescriptorArray` is documented with
		 * `-objectAtIndexedSubscript:` and no `-count`, so a loop
		 * bounded by that selector would print the stride and no
		 * attribute at all -- the flash that carries this costs a
		 * 2.9 GB system write, and finding that out afterwards would
		 * cost a second one. An unset slot answers nil and every
		 * getter below is nil-safe, so reading four always is the
		 * same work as reading `nattr` of them.
		 *
		 * b649: the loop above is that read, and it is bounded by the
		 * constant 4. `nattr` is its OUTPUT, not its bound.
		 */
		for (i = 0; i < nattr; i++) {
			op2_log(@"  PIPE attr %lu fmt %lu off %lu buf %lu",
			    i, aFmt[i], aOff[i], aBuf[i]);
		}
	}
	return op2_dummy();
}

/* An object-returning stub: never nil, so no assert downstream fires. */
static id __attribute__((ns_returns_retained))
op2_stub_obj(id self, SEL _cmd, ...){
	op2_note_once("dummy", sel_getName(_cmd));
	return op2_dummy();
}

/* A scalar-returning stub: zero. */
static id
op2_stub_zero(id self, SEL _cmd, ...)
{
	op2_note_once("zero", sel_getName(_cmd));
	return nil;
}

/* A floating-point stub, because x0=0 does not put 0.0 in d0. */
static double
op2_stub_fp(id self, SEL _cmd, ...)
{
	op2_note_once("fp", sel_getName(_cmd));
	return 0.0;
}

/*
 * Install the right stub for an unknown selector on cls, using the protocol's
 * encoding when there is one. Shared by the device class and the dummy class,
 * so a message to a dummy behaves exactly like a message to the device.
 */
static BOOL
op2_resolve_common(Class cls, SEL sel)
{
	const char *types = op2_sel_types(sel);
	IMP  imp;
	char kind;

	if (types == NULL) {
		types = "@@:";
	}

	switch (types[0]) {
	case '@': kind = 'O'; imp = (IMP)op2_stub_obj;  break;
	case 'd':
	case 'f': kind = 'F'; imp = (IMP)op2_stub_fp;   break;
	default:  kind = 'V'; imp = (IMP)op2_stub_zero; break;
	}

	op2_log(@"MISS %c %s types=%s -> %s", kind, sel_getName(sel), types,
	    kind == 'O' ? "dummy" : (kind == 'F' ? "0.0" : "0"));

	class_addMethod(cls, sel, imp, types);
	return YES;
}

/*
 * MTLViewport is six doubles. It is declared here rather than imported because
 * this bundle links no framework and has no Metal headers (see build.sh); the
 * encoding b493 printed -- `{?=dddddd}` -- is the check that this layout is
 * the one the caller uses.
 */
typedef struct {
	double ox, oy, w, h, zn, zf;
} op2_viewport_t;

/*
 * b650 -- M6.3, THE CLIENT'S OWN GEOMETRY.
 *
 * Three things have to be remembered between the calls that CoreAnimation makes
 * separately, because the draw is where they meet and it is last:
 *
 *   setVertexBuffer:offset:atIndex:0   the vertex storage, PAST its offset
 *   newRenderPipelineState...          the stride the vertices are spaced by
 *   drawIndexedPrimitives...           the indices, and the moment to send
 *
 * `gVB0` points into the dummy buffer's storage, which is real memory the
 * client wrote through `-contents` (b493's fix). `gVB0Len` is what is left from
 * the bound offset, so a copy cannot read past it. The globals themselves are
 * declared next to gPipeLogs, because op2_new_pipeline learns the stride.
 *
 * BOUNDED, NOT ONE-SHOT (b665). Until b664 this forwarded exactly one draw and
 * then returned. That was correct while the question was "can one draw be
 * decoded", and it is wrong now: an animation is many draws per second, and a
 * driver that forwards one draw per boot renders one frame forever. So the cap
 * is `OP2_QUAD_MAX` submissions rather than one. It is still a CAP and not
 * "every draw", because the ring keeps the tail -- an unbounded stream would
 * push the early evidence out of the capture. The first draw remains the one
 * b649's `DRAW indexed ... off=320` identifies.
 */
static void
op2_submit_quad(unsigned long count, unsigned long itype,
    const void *idx, unsigned long idxLen)
{
	struct op2_kmd_submit in;
	struct op2_kmd_submit_out out;
	size_t outSize;
	io_connect_t conn;
	kern_return_t kr;
	unsigned long vbytes;

	if (gQuadsSent >= OP2_QUAD_MAX) {
		return;
	}
	if (gVB0 == NULL || gVStride == 0UL) {
		/*
		 * A refusal, and it says which half was missing. "No vertices"
		 * and "no stride" are different defects: the first means the
		 * client bound nothing at index 0, the second means no pipeline
		 * was built through the overridden method, and only the second
		 * would implicate b649's recording.
		 */
		op2_log(@"b650 QUAD -- NOT SENT: vb %s stride %lu. The draw is "
		    "real (count %lu itype %lu) but the geometry is not",
		    gVB0 == NULL ? "none" : "present", gVStride, count, itype);
		return;
	}
	conn = op2_connection();
	if (conn == 0) {
		op2_log(@"b650 QUAD -- NOT SENT: no user client");
		return;
	}
	gQuadTried = 1U;
	gQuadsSent++;

	vbytes = gVStride * (unsigned long)OP2_KMD_VMAX_VERTS;
	if (vbytes > (unsigned long)OP2_KMD_VMAX_BYTES) {
		vbytes = (unsigned long)OP2_KMD_VMAX_BYTES;
	}
	if (vbytes > gVB0Len) {
		vbytes = gVB0Len;
	}

	memset(&in, 0, sizeof(in));
	in.version = 1;
	in.kind    = OP2_KMD_SUB_QUAD;
	in.vCount  = OP2_KMD_VMAX_VERTS;
	in.vStride = (uint32_t)gVStride;
	in.vBytes  = (uint32_t)vbytes;
	in.iCount  = (uint32_t)count;
	in.iBytes  = (uint32_t)((idxLen < (unsigned long)OP2_KMD_IMAX_BYTES) ?
	    idxLen : (unsigned long)OP2_KMD_IMAX_BYTES);
	if (vbytes != 0UL) {
		memcpy(in.vData, gVB0, (size_t)vbytes);
	}
	if (in.iBytes != 0U && idx != NULL) {
		memcpy(in.iData, idx, (size_t)in.iBytes);
	}

	memset(&out, 0, sizeof(out));
	outSize = sizeof(out);
	kr = IOConnectCallStructMethod(conn, OP2_KMD_SEL_SUBMIT,
	    &in, sizeof(in), &out, &outSize);
	op2_log(@"b650 QUAD -> kr 0x%x ok %u vGot %u iGot %u | sent vBytes %u "
	    "iBytes %u stride %lu count %lu itype %lu vbAvail %lu",
	    (unsigned)kr, (unsigned)out.ok, (unsigned)out.vGot,
	    (unsigned)out.iGot, (unsigned)in.vBytes, (unsigned)in.iBytes,
	    gVStride, count, itype, gVB0Len);
}

@implementation OP2MetalDummy

+ (BOOL)resolveInstanceMethod:(SEL)sel
{
	return op2_resolve_common(self, sel);
}

/*
 * THE ONE STUB THAT MUST NOT RETURN A DUMMY
 * -----------------------------------------
 * b490 crashed backboardd in QuartzCore, and the disassembly of the function
 * that returned NULL explains it exactly. QuartzCore's queue-creation
 * function (QuartzCore +0xFE818) does:
 *
 *   1853c592c  "newCommandQueue"   -> queue = [device newCommandQueue]
 *   1853c593c  str x0, [x8, #0x28]      ; the queue
 *   1853c5944  "setLabel:"
 *   1853c5960  "device"           -> x0 = [queue device]
 *   1853c5968  cmp x0, x23              ; *** compared with the device ***
 *   1853c5974  cbz w0, <error path>     ; mismatch -> NULL, and the caller
 *                                       ;   dereferences it without a check
 *
 * A fresh dummy fails that comparison, so the function returns NULL and
 * QuartzCore +0x44e6c does `ldr x8,[x0]` with x0 == NULL. So -device is the
 * single selector where "answer with a dummy" is wrong: it has to answer with
 * the object that was asked for. MTLCommandQueue, MTLCommandBuffer and
 * MTLResource all declare it, so one implementation covers every dummy.
 */
- (id)device
{
	op2_note_once("dummy", "device");
	return gDevice;
}

/*
 * The getters CoreAnimation reads as NUMBERS. Answered from the carried
 * fields rather than from the resolver, because the resolver cannot know that
 * `pixelFormat` is an enum and not an object -- its type encoding is on
 * MTLTexture, which is not one of the protocols added to this class.
 */
- (unsigned long)pixelFormat
{
	return pixelFormat;
}

- (unsigned long)width
{
	return width;
}

- (unsigned long)height
{
	return height;
}

- (unsigned long)length
{
	return length;
}

/*
 * RUNG F2: RECORD THE WORK INSTEAD OF DISCARDING IT
 * -------------------------------------------------
 * Everything above answers a question. These answer the same way but also
 * write down what was asked for, because the b493 trace shows CoreAnimation
 * gets as far as a draw call and the arguments are the only thing F4 can be
 * built from:
 *
 *   setVertexBuffer:offset:atIndex:            the vertex data
 *   drawIndexedPrimitives:...indexBuffer:...   the topology and the indices
 *   setViewport:                               the target rectangle
 *   newFunctionWithName:constantValues:error:  the shader NAME
 *
 * The encodings are the ones b493 printed, so each signature here is copied
 * from the log rather than from memory:
 *
 *   setVertexBuffer:offset:atIndex:   v40@0:8@16Q24Q32
 *   setViewport:                      v64@0:8{?=dddddd}16
 *   drawIndexedPrimitives:...         v56@0:8Q16Q24Q32@40Q48
 */
- (void *)contents
{
	return bytes;
}

- (void)didModifyRange:(NSRange)range
{
	(void)range;
}

- (void)setVertexBuffer:(id)buf offset:(unsigned long)off atIndex:(unsigned long)idx
{
	OP2MetalDummy *b = (OP2MetalDummy *)buf;

	/*
	 * b650 -- index 0 is the buffer every attribute names (`buf 0` in all
	 * four `PIPE attr` lines), so it is the one the quad has to carry. The
	 * pointer is taken PAST `off`: b649's log shows `idx=0 off=64`, and
	 * reading from the buffer's base would have sent 64 bytes of whatever
	 * precedes the vertices.
	 */
	if (idx == 0UL && b != nil && b->bytes != NULL) {
		if (off < b->bytesLen) {
			gVB0 = (const uint8_t *)b->bytes + off;
			gVB0Len = b->bytesLen - off;
		} else {
			gVB0 = NULL;
			gVB0Len = 0UL;
		}
	}
	if (gArgLogs < OP2_ARG_LOGS) {
		gArgLogs++;
		op2_log(@"  setVertexBuffer idx=%lu off=%lu len=%lu", idx, off,
		    (unsigned long)b->length);
		op2_log_floats("vertex bytes", (const char *)b->bytes + off,
		    b->bytesLen > off ? b->bytesLen - off : 0);
	}
}

- (void)setFragmentBuffer:(id)buf offset:(unsigned long)off atIndex:(unsigned long)idx
{
	if (gArgLogs < OP2_ARG_LOGS) {
		gArgLogs++;
		op2_log(@"  setFragmentBuffer idx=%lu off=%lu", idx, off);
	}
}

- (void)setVertexBufferOffset:(unsigned long)off atIndex:(unsigned long)idx
{
	if (gArgLogs < OP2_ARG_LOGS) {
		gArgLogs++;
		op2_log(@"  setVertexBufferOffset idx=%lu off=%lu", idx, off);
	}
}

- (void)setFragmentBufferOffset:(unsigned long)off atIndex:(unsigned long)idx
{
	if (gArgLogs < OP2_ARG_LOGS) {
		gArgLogs++;
		op2_log(@"  setFragmentBufferOffset idx=%lu off=%lu", idx, off);
	}
}

- (void)drawIndexedPrimitives:(unsigned long)type indexCount:(unsigned long)count
    indexType:(unsigned long)itype indexBuffer:(id)ib indexBufferOffset:(unsigned long)off
{
	OP2MetalDummy *b = (OP2MetalDummy *)ib;

	/*
	 * b665 -- COUNTED FIRST, LOGGED INDEPENDENTLY OF gArgLogs.
	 *
	 * The argument log caps at OP2_ARG_LOGS so the ring stays readable, but a
	 * draw count suppressed by that cap would make this boot measure nothing
	 * while still looking healthy -- the b654 failure shape. So the count is
	 * its own, and every draw is one line until OP2_DRAW_LOG, then a summary.
	 */
	gDrawsSeen++;
	if (gDrawsSeen <= OP2_DRAW_LOG) {
		op2_log(@"b665 DRAW #%u indexed type=%lu count=%lu itype=%lu "
		    "off=%lu vb %s stride %lu sent %u", gDrawsSeen, type, count,
		    itype, off, gVB0 == NULL ? "none" : "present", gVStride,
		    gQuadsSent);
	} else if ((gDrawsSeen % OP2_DRAW_SUMMARY) == 0U) {
		op2_log(@"b665 DRAWS %u seen, %u sent, %u past the cap",
		    gDrawsSeen, gQuadsSent, gDrawsSeen - gQuadsSent);
	}

	if (gArgLogs < OP2_ARG_LOGS) {
		gArgLogs++;
		/* MTLIndexType: 0 = UInt16, 1 = UInt32. */
		op2_log(@"  DRAW indexed type=%lu count=%lu itype=%lu off=%lu",
		    type, count, itype, off);
		if (itype == 0) {
			op2_log_u16("index bytes", (const char *)b->bytes + off, count * 2);
		} else {
			op2_log_floats("index bytes (as u32)", (const char *)b->bytes + off,
			    count * 4);
		}
	}
	/*
	 * b650 -- THE SUBMIT. Outside the gArgLogs guard on purpose: the log cap
	 * exists to keep the ring readable, and a submission suppressed by it
	 * would make this boot measure nothing while still looking healthy. The
	 * submission is one-shot, so it costs one line either way.
	 */
	op2_submit_quad(count, itype,
	    (b != nil && b->bytes != NULL && off < b->bytesLen) ?
	    (const char *)b->bytes + off : NULL,
	    (b != nil && off < b->bytesLen) ? b->bytesLen - off : 0UL);
}

- (void)drawPrimitives:(unsigned long)type vertexStart:(unsigned long)start
    vertexCount:(unsigned long)count
{
	/*
	 * b665 -- the NON-INDEXED path, counted separately. It is still not
	 * forwarded: op2_submit_quad carries an index buffer, and a draw with no
	 * indices needs a different submission shape that has never been tested.
	 * Logging it is what tells us whether CoreAnimation uses this path at
	 * all -- if every frame is indexed, there is nothing here to build.
	 */
	gDrawsSeen++;
	if (gDrawsSeen <= OP2_DRAW_LOG) {
		op2_log(@"b665 DRAW #%u direct type=%lu start=%lu count=%lu "
		    "(not forwarded: no index buffer)", gDrawsSeen, type, start,
		    count);
	}
	if (gArgLogs < OP2_ARG_LOGS) {
		gArgLogs++;
		op2_log(@"  DRAW type=%lu start=%lu count=%lu", type, start, count);
	}
}

- (void)setViewport:(op2_viewport_t)vp
{
	if (gArgLogs < OP2_ARG_LOGS) {
		gArgLogs++;
		op2_log(@"  setViewport %.1f,%.1f %.1fx%.1f z=%.2f..%.2f",
		    vp.ox, vp.oy, vp.w, vp.h, vp.zn, vp.zf);
	}
}

- (void)setRenderPipelineState:(id)ps
{
	if (gArgLogs < OP2_ARG_LOGS) {
		gArgLogs++;
		op2_log(@"  setRenderPipelineState %p", ps);
	}
}

/*
 * THE SHADER NAME. b493 shows the library is asked for a function and the
 * answer is discarded, so the name is the entire content of that call -- and
 * it is what rung F4 must map to an ir3 shader. Logged once per distinct name
 * rather than once per frame.
 */
- (id)newFunctionWithName:(NSString *)name constantValues:(id)cv error:(id *)err
{
	if (name != nil) {
		op2_note_name([(NSString *)name UTF8String]);
	}
	return op2_dummy();
}

- (id)newFunctionWithName:(NSString *)name
{
	if (name != nil) {
		op2_note_name([(NSString *)name UTF8String]);
	}
	return op2_dummy();
}

/*
 * COMPLETION, SO THAT NOTHING WAITS FOR EVER
 * -----------------------------------------
 * b493 shows `addCompletedHandler:` is registered on this command buffer. A
 * stub that never calls it is a stub that turns "render" into "hang" for any
 * caller that waits on a semaphore the handler would signal -- and a hang
 * produces no crash line, which is the one failure a boot cannot diagnose.
 * So commit calls it, once, and status reports Completed (4) so a poll
 * terminates.
 */
- (void)addCompletedHandler:(id)h
{
	if (handler == nil) {
		handler = [h copy];
	}
}

- (void)commit
{
	op2_note_once("dummy", "commit");
	/*
	 * F4: the first commit is where the kernel gets asked to write into the
	 * surface. Before the handler, because the handler is what would let a
	 * waiter proceed -- if the fill is going to block, it must block here
	 * where the log can still say so.
	 */
	op2_fill_once();
	if (handler != nil) {
		void (^blk)(id) = (void (^)(id))handler;

		handler = nil;
		blk(self);
	}
}

- (unsigned long)status
{
	return 4;   /* MTLCommandBufferStatusCompleted */
}

/*
 * The submission the compositor actually uses. b494's trace shows
 * `commitAndWaitUntilSubmitted` and never a plain `commit`, so the F4 fill
 * hangs off this as well -- whichever fires first wins, because the fill is
 * once per process.
 *
 * It keeps returning a dummy rather than nil: the selector is SPI, its return
 * type is not in any protocol (the resolver logged `@@:`), and a non-nil answer
 * is the one that was already proven not to break the caller.
 */
- (id)commitAndWaitUntilSubmitted
{
	op2_note_once("dummy", "commitAndWaitUntilSubmitted");
	op2_fill_once();
	return op2_dummy();
}

- (id)error
{
	return nil;
}

- (NSString *)description
{
	return @"<OP2MetalDummy>";
}

@end

/*
 * The device class needs the same hook, but it is installed as a method on the
 * metaclass rather than written in source (the class does not exist until
 * +load). +resolveInstanceMethod: is BOOL(Class, SEL, SEL) while
 * op2_resolve_common is BOOL(Class, SEL), so this wrapper exists rather than
 * casting an IMP across two different signatures.
 */
static BOOL
op2_resolve_device(Class self, SEL _cmd, SEL sel)
{
	return op2_resolve_common(self, sel);
}

/*
 * -initWithAcceleratorPort: is the ONLY initialiser the loader calls, and its
 * argument is the accelerator SERVICE (an io_service_t), not an io_connect_t.
 *
 * b489 proved that calling through to MTLIOAccelDevice's implementation
 * returns nil (see the header comment: the 600-byte reply names no symbol, so
 * _dlsym fails). So call _MTLDevice's -init instead -- read at 0x182fc76c0,
 * which touches no accelerator state -- and then state the verdict
 * MTLAddDevice is about to compute for itself.
 *
 * ns_returns_retained matches init's +1 convention: this IMP is installed as a
 * method, so the caller owns the result and will release it (the loader does
 * exactly that at 0x182fd8664).
 */
static id __attribute__((ns_returns_retained))
op2_device_init(id self, SEL _cmd, unsigned int port)
{
	Class  sup;
	struct objc_super s;
	id     dev;
	Protocol *mtl;
	Protocol *spi;
	BOOL okM, okS;

	op2_log(@"-initWithAcceleratorPort:%#x (stub route, super init only)", port);

	sup = class_getSuperclass(object_getClass(self));
	op2_log(@"  super = %s", sup != Nil ? class_getName(sup) : "NIL");
	if (sup == Nil) {
		op2_log(@"  REFUSING device: no superclass");
		return nil;
	}

	/*
	 * NOT _cmd. We are deliberately not running the accelerator
	 * initialiser; we run the plain -init that resolves up to _MTLDevice.
	 */
	s.receiver    = self;
	s.super_class = sup;
	dev = ((id (*)(struct objc_super *, SEL))objc_msgSendSuper)
	    (&s, sel_registerName("init"));

	op2_log(@"  [super init] -> %s", dev != nil ? "non-nil" : "NIL");
	if (dev == nil) {
		op2_log(@"  REFUSING device: -init returned nil");
		return nil;
	}

	/* State the verdict MTLAddDevice is about to compute for itself. */
	mtl = objc_getProtocol("MTLDevice");
	spi = objc_getProtocol("MTLDeviceSPI");
	okM = mtl != NULL && [dev conformsToProtocol:mtl];
	okS = spi != NULL && [dev conformsToProtocol:spi];

	op2_log(@"  device ready, MTLDevice=%d MTLDeviceSPI=%d", okM, okS);
	if (!okM || !okS) {
		/* Refuse rather than let MTLAddDevice brk #1. */
		op2_log(@"  REFUSING device: conformance missing");
		return nil;
	}

	/*
	 * Publish it before returning: -[OP2MetalDummy device] must answer with
	 * this object, because QuartzCore compares the two pointers (b490).
	 */
	gDevice = dev;
	op2_log(@"  device published for -device, %s",
	    gDevice != nil ? "ok" : "NIL");
	return dev;
}

/*
 * The three methods a base class implements but that need the connection we do
 * not have. Each returns a dummy so CoreAnimation keeps going.
 */
static id __attribute__((ns_returns_retained))
op2_new_command_queue(id self, SEL _cmd, ...)
{
	op2_note_once("dev", sel_getName(_cmd));
	return op2_dummy();
}

static id __attribute__((ns_returns_retained))
op2_new_event(id self, SEL _cmd, ...)
{
	op2_note_once("dev", sel_getName(_cmd));
	return op2_dummy();
}

/*
 * -featureProfile: is what -initLimits switches on, and only the vendor class
 * implements it. Saying 0 explicitly is better than letting the resolver
 * discover it: the log then states that the limits came from the fallback
 * branch rather than from a profile we never read.
 */
static unsigned long
op2_feature_profile(id self, SEL _cmd)
{
	op2_note_once("dev", sel_getName(_cmd));
	return 0;
}

/* A readable device name in every log line that includes it. */
static id
op2_device_name(id self, SEL _cmd)
{
	op2_note_once("dev", sel_getName(_cmd));
	return @"OP2 Adreno 306 (stub)";
}

/*
 * MTLIOAccelDevice -maxBufferLength reads deviceRef, which is nil here. A
 * message to nil is harmless but yields 0, and a device advertising a zero
 * maximum buffer length makes callers give up before they ask for anything --
 * which would hide the very calls this boot wants. So say a real number.
 */
static unsigned long
op2_max_buffer_length(id self, SEL _cmd)
{
	op2_note_once("dev", sel_getName(_cmd));
	return 256UL * 1024 * 1024;
}

/*
 * THE LIBRARY FACTORIES, WHICH ARE THE LAST ONES THAT CAN STILL RETURN NIL
 * -----------------------------------------------------------------------
 * b490 crashed backboardd in QuartzCore +0x44e6c, and the shape of it is
 * unambiguous:
 *
 *   18530bde8  bl  0x182fd9e28            ; _MTLCreateSystemDefaultDevice
 *   18530bdf0  cbz x0, <bail>             ; it is NULL-checked -- and non-nil
 *   18530be08  bl  0x1853c5818            ; f(device, nil, 0, 1, nil)
 *   18530be0c  str x0, [x19, #0x228]      ; stored WITHOUT a check
 *   18530be68  ldr x0, [x19, #0x228]
 *   18530be6c  ldr x8, [x0]               ; x0 == NULL -> data abort, far=0
 *
 * So the device was accepted, and the very next device-based factory returned
 * nil. Every other device factory is already answered by a dummy, by override
 * or by the resolver; the only ones left that run for real are these, because
 * _MTLDevice implements them (0x182fc7aac, 0x182fc7f10, 0x182fc8074,
 * 0x182fc8088, 0x182fc7f7c, 0x182fc7ad4) and an implemented method never
 * reaches +resolveInstanceMethod:. They all end up loading a .metallib
 * through a GPU compiler service that has no accelerator behind it, so nil is
 * the expected answer here -- and QuartzCore does not check it.
 *
 * This is the same rule as everywhere else in this file, applied to the last
 * group that was missed: never return nil from a factory. Note what it costs
 * in honesty -- a dummy library means the pipeline will be asked for a
 * function that cannot exist, so the trace after this point is about the
 * SHAPE of CoreAnimation's work, not about a render that could succeed.
 */
static id __attribute__((ns_returns_retained))
op2_new_library(id self, SEL _cmd, ...)
{
	op2_note_once("dev", sel_getName(_cmd));
	return op2_dummy();
}

/*
 * Textures carry the descriptor's own numbers. This is the first stub in the
 * file that is really a (very small) implementation rather than a refusal:
 * b492 reached `newTextureWithDescriptor:iosurface:plane:` and then died on
 * `pixelFormat (4301506624) is not a valid MTLPixelFormat`, because the
 * texture answered a getter with a pointer. Reading the values back out of
 * the descriptor costs two message sends and makes the object consistent with
 * what was asked for.
 *
 * `surface` is the IOSurface CA wants rendered into -- the address that
 * rung F3 has to resolve to a physical page. It is logged here because this
 * is the first place in the sequence where it is visible.
 */
static uint32_t op2_tex_calls;

/*
 * RUNG F3: NAME THE SURFACE
 * -------------------------
 * The plugin is handed an IOSurfaceRef, which is a pointer into this process
 * and means nothing to the kernel's surface table. The kernel's own log names
 * surfaces by id (`OP2 SURF: create id 2 1242x2208 ...`), so the two halves of
 * F3 are only joinable if the plugin can say which id its pointer is.
 *
 * IOSurfaceGetID is the public API for exactly that, and IOSurface.framework is
 * already loaded in SpringBoard/backboardd (CoreAnimation uses it), so a
 * dynamic lookup is enough -- this bundle links no framework on purpose.
 */
typedef unsigned int (*op2_isid_fn)(void *);

static unsigned int
op2_surface_id(void *surface)
{
	static op2_isid_fn fn;
	static bool       tried;

	if (surface == NULL) {
		return 0;
	}
	if (!tried) {
		tried = true;
		fn = (op2_isid_fn)dlsym(RTLD_DEFAULT, "IOSurfaceGetID");
		if (fn == NULL) {
			op2_log(@"  IOSurfaceGetID -> NOT FOUND");
		}
	}
	return fn != NULL ? fn(surface) : 0;
}

/*
 * RUNG F4, FIRST INCREMENT: A FILL THAT PROVES THE PLUMBING
 * ---------------------------------------------------------
 * This is the smallest submission that exercises the whole chain -- an id from
 * F3, a physical address resolved by the kernel, a CP ring submission, a
 * fence, and a value that has to be readable back out of the same surface.
 *
 * It runs ONCE, at the first -commit, and it paints a band at the top of the
 * composite surface. That choice is deliberate: the surface is one SpringBoard
 * is about to turn into the wallpaper image, so if the fill lands and the image
 * path works, the band is visible on the panel. A fill into a scratch buffer
 * would prove the same plumbing and show nothing.
 *
 * The colour is BLUE, and b497 is the boot that proved it. 0xFF0000FF is a
 * 32-bit word, so little-endian memory holds it as FF 00 00 FF -- B=0xFF,
 * G=0x00, R=0x00, A=0xFF. The comment here used to say "BGRA: B=00 G=00 R=FF",
 * which read the word in the wrong byte order and predicted red. The panel
 * showed a blue horizontal line at the top, which is what settled it: the
 * pixel format is not a convention to be reasoned about, it is an observation.
 */
#define OP2_FILL_CHUNKS 8
/*
 * 256 words per chunk, and the reason is no longer throughput.
 *
 * b497 measured "~0.24 ms per single-word write" and it was wrong: the fences
 * had been written 32 KB past the end of the ring, so the CP was chasing a
 * bogus write pointer and the wait measured the bug. b499, with the cursor
 * fixed, measured 256 words in 0.3-13 ms -- three orders of magnitude cheaper.
 * So the 64 KB version of this fill was never expensive; it was broken.
 *
 * What b499 had to prove was that the chunks which do NOT start at ring offset
 * 0 land, because that is the only condition under which the index bug showed
 * itself. Eight chunks of 256 words does that seven times over, in ~0.5 s, and
 * 6240 ring dwords never wraps. Widening the band to 64 KB is a cosmetic
 * change that should now be cheap, and it is deliberately not part of the boot
 * that fixes the bug: one question per boot.
 */
#define OP2_FILL_WORDS  256
#define OP2_FILL_BYTES  (OP2_FILL_WORDS * 4)

static void
op2_fill_once(void)
{
	struct op2_kmd_submit in;
	struct op2_kmd_submit_out out;
	size_t outSize;
	io_connect_t conn;
	uint32_t i, ok = 0, landed = 0, wrong = 0;

	if (gFillTried) {
		return;
	}
	gFillTried = true;

	if (gSurfaceId == 0) {
		op2_log(@"F4: no surface id -- nothing to fill");
		return;
	}
	conn = op2_connection();
	if (conn == 0) {
		op2_log(@"F4: no user client -- cannot submit");
		return;
	}

	for (i = 0; i < OP2_FILL_CHUNKS; i++) {
		kern_return_t kr;

		memset(&in, 0, sizeof(in));
		in.version    = 1;
		in.kind       = OP2_KMD_SUB_FILL;
		in.surface_id = gSurfaceId;
		in.offset     = i * OP2_FILL_BYTES;
		in.words      = OP2_FILL_WORDS;
		in.pattern    = 0xFF0000FFu;   /* little-endian: B=FF G=00 R=00 A=FF
		                                * = opaque BLUE. Measured on the
		                                * panel in b497, not assumed. */

		memset(&out, 0, sizeof(out));
		outSize = sizeof(out);
		kr = IOConnectCallStructMethod(conn, OP2_KMD_SEL_SUBMIT,
		    &in, sizeof(in), &out, &outSize);
		if (kr != KERN_SUCCESS) {
			op2_log(@"F4: fill %u -> kr 0x%x", i, (unsigned)kr);
			break;
		}
		ok     += out.ok;
		landed += out.landed;
		wrong  += out.wrong;
		if (i == 0) {
			op2_log(@"F4: fill id %u phys 0x%llx words %u ok %u "
			    "fences %u/4 wrong %u first 0x%08x %u us",
			    gSurfaceId, (unsigned long long)out.phys,
			    out.words, out.ok, out.landed, out.wrong,
			    out.first, out.us);
		}
	}
	op2_log(@"F4: %u/%u fills, %u fences, %u wrong of %u dwords",
	    ok, i, landed, wrong, ok * OP2_FILL_WORDS);

	/*
	 * The draw runs last, after the fills, so the two experiments cannot
	 * contaminate each other's read-back: the fill's band is the first 2048
	 * dwords of the surface and the draw's box is the top-left 64x64, so
	 * they overlap in rows 0..1 only, and the draw's own before-image is
	 * taken after the fills have landed.
	 */
	op2_draw_once();

	/*
	 * F4b-2a runs after the draw for the same reason the draw runs after
	 * the fills: each submission must overwrite a box whose before-image
	 * is already established, so its read-back is about itself.
	 */
	op2_shaded_once();
}

/*
 * RUNG F4b-1: THE 3D PIPE DRAWS INTO THE SURFACE
 * ----------------------------------------------
 * F4a's fill proved the chain id -> phys -> ring -> fence -> read-back. It did
 * not involve the render backend at all: CP_MEM_WRITE is the command
 * processor writing one dword at an address, and it would work identically if
 * the 3D pipe were dead.
 *
 * This asks the one question a fill cannot. The draw stream that has run since
 * b420 is pointed at the surface: its target address is the surface's physical
 * address and its pitch is the surface's bytesPerRow. The stream derives the
 * framebuffer dimension, the BUF_INFO pitch, BIN_WIDTH, both scissors and
 * MRT0.BUF_BASE from those two inputs, so the pixels it writes land in a box
 * whose stride is a property of the surface.
 *
 * The verdict is the footprint. A fill changes N contiguous dwords; a draw at
 * the surface's stride changes box x box dwords and nothing else. The kernel
 * counts both, and `outside` is the guard: if the address or the pitch were
 * misdecoded, the box would read zero and the count would be a lie, so the
 * kernel also checksums every dword outside the box.
 *
 * One boot, one question: this proves the target. Swapping in the ca_uber_*
 * programs is F4b-2, and it is a different question -- whether the programs
 * the display list names are the ones that run.
 */
#define OP2_DRAW_BOX 64

static void
op2_draw_once(void)
{
	struct op2_kmd_submit in;
	struct op2_kmd_submit_out out;
	size_t outSize;
	io_connect_t conn;
	kern_return_t kr;

	if (gDrawTried) {
		return;
	}
	gDrawTried = true;

	if (gSurfaceId == 0) {
		op2_log(@"F4b: no surface id -- nothing to draw into");
		return;
	}
	conn = op2_connection();
	if (conn == 0) {
		op2_log(@"F4b: no user client -- cannot submit");
		return;
	}

	memset(&in, 0, sizeof(in));
	in.version    = 1;
	in.kind       = OP2_KMD_SUB_DRAW;
	in.surface_id = gSurfaceId;
	in.words      = OP2_DRAW_BOX;   /* the box edge, in pixels */

	memset(&out, 0, sizeof(out));
	outSize = sizeof(out);
	kr = IOConnectCallStructMethod(conn, OP2_KMD_SEL_SUBMIT,
	    &in, sizeof(in), &out, &outSize);
	if (kr != KERN_SUCCESS) {
		op2_log(@"F4b: draw -> kr 0x%x", (unsigned)kr);
		return;
	}
	op2_log(@"F4b: control fences %u/4 changed %u/%u first 0x%08x; "
	    "surface id %u phys 0x%llx box %u ok %u fences %u/4 changed %u/%u "
	    "box r%u-%u c%u-%u outside %u first 0x%08x %u us",
	    out.ctlLanded, out.ctlChanged, out.ctlTotal, out.ctlFirst,
	    gSurfaceId, (unsigned long long)out.phys, out.box, out.ok,
	    out.landed, out.changed, out.total, out.minRow, out.maxRow,
	    out.minCol, out.maxCol, out.outside, out.first, out.us);

	/*
	 * b505 -- the tail ladder, on its own line so the runner can count it.
	 * `wait zpass flush` are the three waiting packets between the draw and
	 * the last fence, in order; a 0 means the CP never got past that one.
	 */
	op2_log(@"F4b: tail wait %u zpass %u flush %u", out.tailWait,
	    out.tailZpass, out.tailFlush);

	/*
	 * The verdict, on one line, because a verdict spread over four log
	 * lines is a verdict the runner can test only in pieces. `outside` is
	 * tested first: a change outside the box means the stream wrote at a
	 * stride that is not the surface's, and then the box count is not a
	 * statement about the target.
	 */
	if (out.ctlLanded != 4) {
		/*
		 * The control did not retire, so the surface was never drawn
		 * into and its numbers mean nothing. Say that, rather than
		 * reporting "changed 0" as if it were a fact about the surface.
		 *
		 * b505 -- and say WHERE it stopped, which is the one thing the
		 * four-fence ladder could never report: all three waiting
		 * packets sat between the same pair of fences.
		 */
		op2_log(@"F4b: NO SURFACE VERDICT -- the control draw into the "
		    "kernel's own page retired %u/4 fences (tail wait %u zpass "
		    "%u flush %u: %@), so the DRAW is what hangs and surface %u "
		    "was never tested",
		    out.ctlLanded, out.tailWait, out.tailZpass, out.tailFlush,
		    (out.tailWait == 0) ? @"the PIPE never went idle"
		        : ((out.tailZpass == 0) ? @"the Z pass counter never "
		            "arrived" : @"blocked at the cache flush"),
		    gSurfaceId);
	} else if (out.outside != 0) {
		op2_log(@"F4b: NO VERDICT -- something changed outside the box, "
		    "so the stream wrote at a stride that is not the surface's "
		    "and changed %u/%u inside it", out.changed, out.total);
	} else if (out.ok == 0 || out.landed != 4) {
		op2_log(@"F4b: NO VERDICT -- the draw did not retire (ok %u "
		    "fences %u/4)", out.ok, out.landed);
	} else if (out.changed == 0) {
		op2_log(@"F4b: NO VERDICT -- the draw retired, %u/%u fences "
		    "landed, and the box is untouched: the target is reachable "
		    "by a fill (F4a) and not by the RB", out.landed, 4);
	} else {
		op2_log(@"F4b: the 3D pipe wrote %u/%u dwords into the box "
		    "r%u-%u c%u-%u at the surface's own pitch, and 0 outside it",
		    out.changed, out.total, out.minRow, out.maxRow,
		    out.minCol, out.maxCol);
	}
}

/*
 * RUNG F4b-2a: DOES THE NAME SELECT THE PROGRAM?  (b514 asked, b515 answers)
 * -----------------------------------------------------------------------
 * b514 WIRED the mapping and proved the refusal, but it did not prove the
 * program ran. Its read-back was:
 *
 *   fo0  first 0xffffffff  MATCH      <- but changed 0/4096
 *   fo1  first 0xffffffff  MISMATCH   <- changed 0/4096
 *
 * and the draw before them had already put 0xffffffff in that box. So fo0's
 * MATCH was INHERITED: the right value was there to be found, not written. The
 * control draw in the fo1 submission -- a full 64x64 into the driver's own page,
 * in the SAME submission, with 0.5 sitting at page offset 984 -- still produced
 * 0xffffffff and changed 4096/4096.
 *
 * That is the answer to a different question than b514 was asking, and it is
 * worth more than the one it asked: THE SP DOES NOT EXECUTE THE BYTES AT PAGE
 * OFFSET 984. The driver has written the fragment program twice since b343 -- the
 * page copy from drawPrepare() and a block-6 CP_LOAD_STATE upload from the
 * stream builder -- and the two have always held the same bytes, so no boot
 * could tell which one ran.
 *
 * SO THIS RUNG PUTS 0.5 IN ONE COPY AND 1.0 IN THE OTHER, three times:
 *
 *   arm 0  page@984 = 0.5, upload = 1.0     expect 0x80808080 if the page runs
 *   arm 1  upload   = 0.5, page@984 = 1.0   expect 0x80808080 if the upload runs
 *   arm 2  BOTH     = 0.5                   the CONTROL
 *
 * b515 RAN those three and every one read 0xffffffff -- INCLUDING arm 2. With
 * 0.5 in both copies, a full-surface control still produced 1.0, so the FS
 * executes neither. b516 adds the two arms that can still explain it:
 *
 *   arm 3  the FS's OWN page, program at offset 0, OBJ_OFFSET 0
 *          -> grey means the FS reads OBJ_START+OBJ_OFFSET and the hand-decoded
 *             SHADEROBJOFFSET field was the defect; white means the FS reads
 *             the shared page regardless.
 *   arm 4  the SELECTED program at offset 0 of the shared page (the VS's slot)
 *          -> grey means the FS reads offset 0, which is what drawPrepare's own
 *             comment has implied since b343 ("both stages run the same
 *             program"); the geometry moves with it, so "nothing drawn" is a
 *             different and equally useful answer.
 *
 * b516 RAN 3 AND 4 AND BOTH READ 0xffffffff -- and arm 4 left the geometry
 * unchanged, so the VS does not read offset 0 either. The reason is a #define:
 * A306_D4_BIND_IN_DRAW is 0, so the drawing submission emits NO SP register and
 * NO CP_LOAD_STATE upload at all. The SP runs on the state stage 2b gave it at
 * INIT, and fetches are cached per address (b436), so rewriting the page at the
 * same address returns the old bytes. Every arm so far rewrote a cached address.
 *
 *   arm 5  OWN PAGE + THE TWO ADDRESS REGISTERS, emitted in the draw.
 *          b344 wedged with the FULL bind (fences 2/4); this writes only
 *          SP_FS_OBJ_OFFSET and SP_FS_OBJ_START, so it is a different experiment.
 *            grey       -> per-draw program selection works, and this is the fix.
 *            4/4 but white -> the SP does not re-fetch even at a new address.
 *            fences < 4/4  -> one of these two writes is what b344 wedged on.
 *
 * Arm 2 is what makes a null result readable: if it also reads 0xffffffff then
 * 0.5 never reaches the output at all and the location was never the question.
 * Without it, arms 0 and 1 both failing would be ambiguous between "wrong copy"
 * and "0.5 does not survive this pipe".
 *
 * ALL THREE USE THE SAME NAME (fo1). The name->program mapping is already
 * wired; this round is about where the selected program has to be. The kernel
 * prefills the measured window with 0xa5a5a5a5 before each arm, so `changed` is
 * a count of dwords THAT submission wrote and cannot be inherited either.
 *
 * THE FOURTH SUBMISSION IS STILL THE GUARD: a name the table does not carry must
 * be REFUSED by name, with ok 0 and kIOReturnNotFound in the status. b514 got
 * that wrong in the reporting (the kernel returned an error, IOKit then did not
 * deliver the structure output, and a CORRECT refusal was logged as "ACCEPTED
 * (WRONG -- the table defaulted)"). The kernel now returns success for a refusal
 * it made deliberately, so this line can be believed.
 */
#define OP2_SHADED_BOX 64
static void
op2_shaded_once(void)
{
	/*
	 * b518 -- two more arms, and both ask a question the six before them
	 * could not.
	 *
	 * Arm 6 moves no instruction. kFsConst c0.xy is texel 4 (white) and
	 * kFsConstZero c0.xy is texel 12 (black), so a fragment program that
	 * READS c0 changes colour when the load names the block at page+128 --
	 * and one that does not (both of b514's programs are immediates)
	 * cannot. b476 already measured this on the panel path: the zero block
	 * turned a white rect black. So arm 6 separates "the SP is executing a
	 * latched immediate program" from "the white is not the fragment
	 * program's output at all", using an instrument that moves an ADDRESS
	 * and therefore cannot be answered by b436's per-address fetch cache.
	 *
	 * Arm 7 is b517's arm 5 plus one packet: CP_LOAD_STATE type SHADER.
	 * b408 is the boot that says what that packet means here -- the upload
	 * carried kIr3MovOne, the page carried kIr3FsProbe, and the PAGE
	 * program ran. That is "the payload is not the program", not "the
	 * packet does nothing": the packet is the one thing that can tell the
	 * SP a program changed, and BUFFER mode then refetches from OBJ_START.
	 * If the box turns grey, the latch was the absence of a load.
	 *
	 * Arm 6 has no expected colour: kFsConstZero holds a coordinate, not a
	 * colour, so its pass condition is only that the value CHANGED. That
	 * is a real condition -- it is exactly what all six earlier arms
	 * failed -- but it must not be written as MATCH against a constant
	 * that was chosen after the fact.
	 */
	/*
	 * b520 -- b519 settled the transport question in the NEGATIVE. An
	 * INDIRECT shader load was emitted from a page holding 0.5 (arm 8) and
	 * from one holding 0.25 (arm 9), both retired 4/4, and both boxes stayed
	 * 0xffffffff -- while arm 6, in the same boot, still moved the constant
	 * block and still changed the colour. So the constant file is re-read per
	 * draw and the program is not. That is the normal shape of the hardware:
	 * constants are data, the program is loaded into the SP's instruction
	 * store at BIND time.
	 *
	 * The question is therefore no longer "which packet" but "what does a
	 * bind say that this stream never says". stateProbe() writes seven things
	 * the drawing submission writes none of; the address pair b517 proved
	 * safe is not among them. Arms 10-12 add one declaration at a time to
	 * that safe base:
	 *
	 *   10  HLSQ_VS/FS_CONTROL   CONSTLENGTH, CONSTSTARTOFFSET, INSTRLENGTH
	 *   11  0x22e0..0x22e2       CTRL_REG0 (mode, SHADERLENGTH),
	 *                            CTRL_REG1 (CONSTLEN, footprint), OBJ_OFFSET
	 *   12  both
	 *   13  the whole op2_c3_shader_bind -- and then the address pair again,
	 *       because the bind points the FS at the SHARED page whose +984
	 *       holds kIr3MovOne: a bind that worked and a bind that did nothing
	 *       would both read 0xffffffff, so its colour would mean nothing
	 *
	 * Arm 13 is last because it is the one b344 saw wedge the pipe.
	 */
	/*
	 * b536 -- SIXTEEN SLOTS, AND THE GUARD MOVES TO 14.
	 *
	 * Slot 14 is the guard (an unknown name, refused before any draw);
	 * slot 15 is the new arm, and it is LAST because it is the one that can
	 * wedge. b520's arm 13 wedged the CP permanently and every measurement
	 * after it read 0/0, so an arm that can wedge must not sit in front of
	 * anything worth reading -- including the guard's own verdict.
	 */
	static const uint32_t kWhere[16] = {
		0u, 1u, 2u, 3u, 4u, 5u, 6u, 7u, 8u, 9u, 10u, 11u, 12u, 13u,
		0u,   /* slot 14: the guard, refused by name before it is used */
		14u   /* slot 15: b536, the bind in a submission with no draw  */
	};
	static const char *const kArm[16] = {
		"page@984=0.5 upload=1.0",
		"upload=0.5   page@984=1.0",
		"both=0.5     (b515 control)",
		"OWN PAGE@0   OBJ_OFFSET 0",
		"shared page OFFSET 0",
		"OWN PAGE + 2-REG REBIND",
		"CONST@128    predict BLACK",
		"ARM 5 + FS SHADER LOAD",
		"ARM 7, LOAD BY ADDRESS",
		"ARM 8, name fo2 -> 0.25",
		"ARM 9 + HLSQ STAGE CONTROL",
		"ARM 9 + SP_FS_CTRL_REG0",
		"ARM 9 + HLSQ + FS_CTRL",
		"THE WHOLE BIND, LAST",
		"GUARD fo9 (refused by name)",
		"PLAIN DRAW, AFTER THE INIT BIND (b540)",
	};
	/*
	 * b519 -- the name is per arm now, because arms 8 and 9 are the per-NAME
	 * claim itself: one code path, two names, two colours. Arm 9 asks for
	 * fo2 (0.25) rather than fo0 (1.0) on purpose: the program already
	 * running produces 0xffffffff, so a control expecting 0xffffffff could
	 * pass with nothing having happened. 0x40404040 cannot be inherited.
	 */
	static const char *const kName[16] = {
		"ca_uber_fragment_lp0_cp0_fo1",
		"ca_uber_fragment_lp0_cp0_fo1",
		"ca_uber_fragment_lp0_cp0_fo1",
		"ca_uber_fragment_lp0_cp0_fo1",
		"ca_uber_fragment_lp0_cp0_fo1",
		"ca_uber_fragment_lp0_cp0_fo1",
		"ca_uber_fragment_lp0_cp0_fo1",
		"ca_uber_fragment_lp0_cp0_fo1",
		"ca_uber_fragment_lp0_cp0_fo1",
		"ca_uber_fragment_lp0_cp0_fo2",
		"ca_uber_fragment_lp0_cp0_fo1",
		"ca_uber_fragment_lp0_cp0_fo1",
		"ca_uber_fragment_lp0_cp0_fo1",
		"ca_uber_fragment_lp0_cp0_fo1",
		"ca_uber_fragment_lp0_cp0_fo1",   /* slot 14: guard, unused */
		/*
		 * b536 -- fo2, not fo1, and the choice is the experiment.
		 * The FS page will hold 0.25 (kIr3MovQuarter) while the
		 * block-6 upload holds 0.5 (kIr3CopyConst), so a bind that
		 * loads can be read as WHICH copy the SP took: 0x40404040
		 * is the page, 0x80808080 is the upload, and 0xffffffff --
		 * the value already on screen -- is neither. fo1 would put
		 * 0.5 in the page too and make the two copies agree, which
		 * is exactly the ambiguity b515 was built to remove.
		 */
		"ca_uber_fragment_lp0_cp0_fo2",   /* slot 15: b536 */
	};
	/*
	 * Arm 6's prediction is a colour nobody has measured on THIS path, so
	 * it is judged on the change and not on the value. Every other arm
	 * predicts a dword that is the same under every channel order.
	 */
	static const bool kChangedOnly[16] = {
		false, false, false, false, false, false, true, false,
		false, false, false, false, false, false,
		false,   /* slot 14: guard, never reaches the verdict */
		false    /* slot 15: b540 -- a plain draw now, so it is judged
		          * against 0x80808080 like arms 0..5 and 7..13. If the
		          * INIT bind loaded the program, this arm goes grey
		          * with them; if it stays white, ordering was not the
		          * reason either.                         */
	};
	static const uint32_t kExpect[16] = {
		0x80808080u, 0x80808080u, 0x80808080u, 0x80808080u,
		0x80808080u, 0x80808080u, 0x00000000u, 0x80808080u,
		0x80808080u, 0x40404040u, 0x80808080u, 0x80808080u,
		0x80808080u, 0x80808080u,
		0x00000000u,   /* slot 14: guard, unused */
		0x80808080u    /* slot 15: b540 -- a plain draw, after the bind */
	};
	struct op2_kmd_submit in;
	struct op2_kmd_submit_out out;
	size_t outSize;
	io_connect_t conn;
	uint32_t i, p;

	if (gShadedPass >= OP2_SHADED_PASSES) {
		return;
	}

	/*
	 * b537 -- WHICH BUNDLE IS THIS, SAID OUT LOUD.
	 *
	 * b536's arm 15 never reported and the boot went silent, which is
	 * consistent with two very different worlds: the arm ran and blocked in
	 * the kernel, or the device is still running the b535 bundle and there
	 * is no arm 15 to run. Those cannot be told apart from the arm table,
	 * because both bundles print arms 0..13 and the guard identically.
	 *
	 * This line is the difference: 15 slots is the b535 bundle, 16 is this
	 * one. It costs one line and it makes every later line attributable.
	 *
	 * b538 -- AND IT NOW CARRIES THE TARGET. b537 answered "which bundle"
	 * and could not answer "which surface", which turned out to be the
	 * same question wearing a different hat: the sweep drew into the
	 * display for one pass and into a 256x1 helper for the other fourteen.
	 * A sweep line that names the target and its size makes the refusal
	 * count readable in the same breath as the arm table.
	 *
	 * b539 -- THE LATCH IS NOW ITS OWN NAME, AND THE SWEEP REPEATS.
	 *
	 * b538 gave the box latch to `gSurfaceId`, which the F4 fill also
	 * uses, so sixteen SpringBoard processes lost their fill ("no surface
	 * id -- nothing to fill") to a change meant for the arm sweep alone.
	 * The two questions are different and now have different names:
	 * gSurfaceId is "the last surface, any size" (fills, as before b538)
	 * and gBoxSurfaceId is "the first surface that can hold the box"
	 * (the sweep).
	 *
	 * The pass count is the other half. b538 fixed the refusals and still
	 * produced ONE sample per arm, because only backboardd ever latches a
	 * qualifying surface and `gShadedTried` let it sweep once. The
	 * measurement was correct and singular. Eight passes make it eight.
	 * The pass is incremented only when a sweep actually runs, so a
	 * process that bails out for want of a target has not spent one.
	 */
	for (p = 0; p < OP2_SHADED_PASSES; p++) {
		/*
		 * The guards come BEFORE the pass is counted, so "8 passes"
		 * means eight sweeps and not eight attempts -- a process with
		 * no qualifying surface would otherwise spend its whole budget
		 * printing NO TARGET.
		 */
		if (gBoxSurfaceId == 0) {
			op2_log(@"F4b-2a: b539 NO TARGET -- %u textures carried a "
			    @"surface and none could hold a %u box, so every arm "
			    @"would be refused before it was submitted",
			    gBoxRejected, (unsigned)OP2_SHADED_BOX);
			return;
		}
		conn = op2_connection();
		if (conn == 0) {
			op2_log(@"F4b-2a: no user client -- cannot submit");
			return;
		}

		gShadedPass++;

		op2_log(@"F4b-2a: b540 sweep %u/%u: %u slots, guard at 14, "
		    @"arm 15 last, target %u (%ux%u, %u rejected)",
		    gShadedPass, (unsigned)OP2_SHADED_PASSES,
		    (unsigned)(sizeof(kWhere) / sizeof(kWhere[0])),
		    gBoxSurfaceId, gBoxW, gBoxH, gBoxRejected);

		for (i = 0; i < 16; i++) {
		kern_return_t kr;
		const bool guard = (i == 14);

		memset(&in, 0, sizeof(in));
		in.version    = 1;
		in.kind       = OP2_KMD_SUB_SHADED;
		in.surface_id = gBoxSurfaceId;
		in.words      = OP2_SHADED_BOX;
		in.fsWhere    = guard ? 0u : kWhere[i];
		strncpy(in.fsName,
		    guard ? "ca_uber_fragment_lp0_cp0_fo9"      /* unknown */
		          : kName[i],
		    sizeof(in.fsName) - 1);
		strncpy(in.vsName, "ca_uber_vertex_lp0", sizeof(in.vsName) - 1);

		memset(&out, 0, sizeof(out));
		outSize = sizeof(out);
		kr = IOConnectCallStructMethod(conn, OP2_KMD_SEL_SUBMIT,
		    &in, sizeof(in), &out, &outSize);

		/*
		 * The guard is judged on the STATUS, not on the transport. Since
		 * b515 the kernel returns success for a refusal it made on
		 * purpose, so `kr` is not the carrier and must not be tested
		 * first -- b514's version did test it first and the refusal was
		 * reported as "ACCEPTED (WRONG)".
		 *
		 * The test is still fail-closed: a call that never reached the
		 * method leaves `out` all zero, which does not equal the refusal
		 * signature, so it reports ACCEPTED (WRONG) rather than passing.
		 */
		if (guard) {
			bool refused = (out.ok == 0 &&
			    out.status == (uint32_t)kIOReturnNotFound);
			op2_log(@"F4b-2a: fo9 -> kr 0x%x ok %u status 0x%x %@",
			    (unsigned)kr, out.ok, (unsigned)out.status,
			    refused
			        ? @"REFUSED BY NAME (correct)"
			        : @"ACCEPTED (WRONG -- the table defaulted)");
			continue;
		}
		if (kr != KERN_SUCCESS) {
			op2_log(@"F4b-2a: arm %u -> kr 0x%x", i, (unsigned)kr);
			continue;
		}

		/*
		 * MATCH REQUIRES A WRITE. `changed` is the part of this test
		 * that b514 was missing: a value that can be found without being
		 * written is not evidence about the program.
		 *
		 * b518 -- and a pass that names a value chosen after the fact is
		 * not evidence either. Arm 6's block holds a texture coordinate,
		 * so its condition is "the value changed", printed as CHANGED /
		 * UNCHANGED rather than folded into MATCH.
		 */
		if (kChangedOnly[i]) {
			op2_log(@"F4b-2a: arm %u [%s] -> ok %u fences %u/4 "
			    @"changed %u/%u first 0x%08x %@",
			    i, kArm[i], out.ok, out.landed, out.changed,
			    out.total, out.first,
			    (out.ok != 0 && out.landed == 4 &&
			        out.changed > 0)
			        ? @"CHANGED" : @"UNCHANGED");
			continue;
		}
		op2_log(@"F4b-2a: arm %u [%s] -> ok %u fences %u/4 changed %u/%u "
		    @"first 0x%08x expect 0x%08x %@",
		    i, kArm[i], out.ok, out.landed, out.changed, out.total,
		    out.first, kExpect[i],
		    (out.ok != 0 && out.landed == 4 && out.changed > 0 &&
		        out.first == kExpect[i])
		        ? @"MATCH" : @"MISMATCH");
		}
	}
}

static id __attribute__((ns_returns_retained))
op2_texture_from(id desc, void *surface, unsigned long plane, SEL _cmd)
{
	OP2MetalDummy *d = op2_dummy();
	unsigned long pf = op2_msg_ul(desc, "pixelFormat");
	unsigned long w  = op2_msg_ul(desc, "width");
	unsigned long h  = op2_msg_ul(desc, "height");

	if (pf != 0) {
		d->pixelFormat = pf;
	}
	if (w != 0) {
		d->width = w;
	}
	if (h != 0) {
		d->height = h;
	}
	op2_note_once("dev", sel_getName(_cmd));
	if (op2_tex_calls < 4) {
		op2_tex_calls++;
		op2_log(@"  texture pf=%lu %lux%lu surface=%p id=%u plane=%lu",
		    pf, w, h, surface, op2_surface_id(surface), plane);
	}
	if (surface != NULL) {
		uint32_t sid = op2_surface_id(surface);

		/*
		 * b538 -- THE TARGET IS CHOSEN BY SIZE, ONCE, AND NEVER
		 * REPLACED.
		 *
		 * b537 assigned `gSurfaceId = sid` for EVERY texture that
		 * carried a surface, so the name meant "the last IOSurface any
		 * texture was created from". That is not a selection, it is an
		 * accident of allocation order. Before the first swap it
		 * happened to be the display -- surface 2, 1242x2208, pitch
		 * 5120 -- and the sweep measured one real pass. After the swap
		 * SpringBoard created a 256x1 helper, the latch moved to it
		 * (128 dwords against a box of 64x64 = 4096), and the kernel's
		 * b524 guard refused 210 of the 210 later arm draws. The arm
		 * table came out with one sample per arm instead of fifteen,
		 * and nothing in the plugin said so.
		 *
		 * The latch now takes the FIRST texture whose descriptor can
		 * hold the box, and never replaces it. Every pass of every
		 * sweep draws into the same surface, so a difference between
		 * two passes cannot be a difference of target -- and the test
		 * is the property the kernel's guard tests, not the order the
		 * system allocated in.
		 *
		 * A descriptor that reports no size is NOT a candidate: falling
		 * back to "latch it anyway" is exactly the bug above. It is
		 * counted and printed so a boot that latches nothing says why.
		 */
		if (sid != 0) {
			/*
			 * The old rule, unchanged, for the fill and every
			 * other path that only needs *a* surface.
			 */
			gSurfaceId = sid;

			/*
			 * And the box latch, which only the arm sweep reads.
			 */
			if (gBoxSurfaceId == 0) {
				if (w >= OP2_SHADED_BOX &&
				    h >= OP2_SHADED_BOX) {
					gBoxSurfaceId = sid;
					gBoxW = (uint32_t)w;
					gBoxH = (uint32_t)h;
					op2_log(@"b539 box target: surface "
					    @"%u from a %lux%lu texture holds "
					    @"a %u box -- latched once, never "
					    @"replaced", sid, w, h,
					    (unsigned)OP2_SHADED_BOX);
				} else {
					gBoxRejected++;
					if (gBoxRejected <= 8) {
						op2_log(@"b539 box target: "
						    @"surface %u from a %lux%lu "
						    @"texture cannot hold a %u "
						    @"box -- NOT latched (%u "
						    @"rejected so far)", sid,
						    w, h,
						    (unsigned)OP2_SHADED_BOX,
						    gBoxRejected);
					}
				}
			}
		}
	}
	return d;
}

static id __attribute__((ns_returns_retained))
op2_new_texture3(id self, SEL _cmd, id desc, void *surface, unsigned long plane)
{
	return op2_texture_from(desc, surface, plane, _cmd);
}

static id __attribute__((ns_returns_retained))
op2_new_texture1(id self, SEL _cmd, id desc)
{
	return op2_texture_from(desc, NULL, 0, _cmd);
}

/*
 * Buffers. The vendor class implements this one (AGXA8Device 0x1a16ef12c), so
 * it reached the resolver and got a dummy with no storage -- and b493 shows
 * exactly what the caller does next: `contents`, then a 32-byte write to the
 * NULL that came back. The length is carried into the dummy so -contents can
 * hand out a block that is actually that big.
 *
 * The bytes variant is NOT overridden: _MTLDevice implements it as
 * `newBufferWithLength:` + a memcpy into -contents, which is why b493 shows
 * `newBufferWithLength:options:` immediately followed by `contents` and no
 * MISS line for `newBufferWithBytes:length:options:` at all. Fixing contents
 * is therefore the fix for both spellings.
 */
static uint32_t gBufLogs;

static id __attribute__((ns_returns_retained))
op2_new_buffer(id self, SEL _cmd, unsigned long len, unsigned long options)
{
	op2_note_once("dev", sel_getName(_cmd));
	if (gBufLogs < 8) {
		gBufLogs++;
		op2_log(@"  buffer len=%lu options=%#lx", len, options);
	}
	return op2_dummy_buffer(len);
}

/*
 * Build the device class.
 *
 * Returns Nil if Metal is not loaded in this process (it always is -- the
 * caller is Metal itself) or if the class pair cannot be allocated.
 */
static Class
op2_make_device_class(void)
{
	Class base, dev;

	base = NSClassFromString(@OP2_BASE_CLASS);
	op2_log(@"base class %s -> %s", OP2_BASE_CLASS,
	    base != Nil ? "found" : "MISSING");
	if (base == Nil) {
		return Nil;
	}

	/* A second load (the bundle can be asked for more than once) must not
	 * try to create the class twice: objc_allocateClassPair returns NULL
	 * when the name is taken. */
	dev = NSClassFromString(@OP2_DEVICE_CLASS);
	if (dev != Nil) {
		op2_log(@"%s already exists", OP2_DEVICE_CLASS);
		return dev;
	}

	dev = objc_allocateClassPair(base, OP2_DEVICE_CLASS, 0);
	if (dev == Nil) {
		op2_log(@"objc_allocateClassPair(%s, %s) -> NIL",
		    OP2_BASE_CLASS, OP2_DEVICE_CLASS);
		return Nil;
	}

	class_addMethod(dev, sel_registerName("initWithAcceleratorPort:"),
	    (IMP)op2_device_init, "@@:I");

	/*
	 * object_getClass(dev) is the METACLASS. +resolveInstanceMethod: is a
	 * class method, so adding it to `dev` itself would install an instance
	 * method of that name and the runtime would never call it.
	 */
	class_addMethod(object_getClass(dev),
	    sel_registerName("resolveInstanceMethod:"),
	    (IMP)op2_resolve_device, "c@::");

	/*
	 * The choke point: -newCommandQueue is a tail call to this with a
	 * default descriptor, and newCommandQueueWithMaxCommandBufferCount:
	 * builds one too, so overriding the descriptor variant covers all
	 * three spellings.
	 */
	class_addMethod(dev, sel_registerName("newCommandQueueWithDescriptor:"),
	    (IMP)op2_new_command_queue, "@@:@");
	class_addMethod(dev, sel_registerName("newEvent"),
	    (IMP)op2_new_event, "@@:");
	class_addMethod(dev, sel_registerName("newFence"),
	    (IMP)op2_new_event, "@@:");
	class_addMethod(dev,
	    sel_registerName("newIndirectCommandBufferWithDescriptor:maxCommandCount:options:"),
	    (IMP)op2_new_event, "@@:@@Q");

	class_addMethod(dev, sel_registerName("featureProfile"),
	    (IMP)op2_feature_profile, "Q@:");
	class_addMethod(dev, sel_registerName("name"),
	    (IMP)op2_device_name, "@@:");
	class_addMethod(dev, sel_registerName("maxBufferLength"),
	    (IMP)op2_max_buffer_length, "Q@:");

	/*
	 * b648 -- M6.3. The pipeline factory, explicitly rather than through
	 * the resolver, because the descriptor it is handed is the only place
	 * the client's vertex layout exists. Until now this method fell
	 * through to `op2_stub_obj` and returned a dummy without reading
	 * anything, which is why every draw since b493 has been a log line
	 * rather than a submission.
	 *
	 * Unconditional marker, own word (PIPE), so a preflight can tell
	 * "wrong image" from "the client built no pipeline".
	 */
	op2_log(@"b648 M6.3n PIPE -- the pipeline descriptor's vertex layout "
	    "is now recorded: vstride, and each attribute's format, offset and "
	    "buffer index. The client's draw cannot be submitted without them, "
	    "and inferring them from the logged floats would be a guess");
	class_addMethod(dev, sel_registerName("newRenderPipelineStateWithDescriptor:error:"),
	    (IMP)op2_new_pipeline, "@@:@:");

	/*
	 * The library factories. _MTLDevice implements all six, so none of
	 * them would ever reach the resolver -- and each one returns nil on a
	 * device with no accelerator, which is the b490 crash.
	 */
	class_addMethod(dev, sel_registerName("newDefaultLibrary"),
	    (IMP)op2_new_library, "@@:");
	class_addMethod(dev, sel_registerName("newLibraryWithFile:error:"),
	    (IMP)op2_new_library, "@@:@@");
	class_addMethod(dev, sel_registerName("newLibraryWithURL:error:"),
	    (IMP)op2_new_library, "@@:@@");
	class_addMethod(dev, sel_registerName("newLibraryWithData:error:"),
	    (IMP)op2_new_library, "@@:@@");
	class_addMethod(dev, sel_registerName("newLibraryWithSource:options:error:"),
	    (IMP)op2_new_library, "@@:@@@");
	class_addMethod(dev, sel_registerName("newDefaultLibraryWithBundle:error:"),
	    (IMP)op2_new_library, "@@:@@");

	/*
	 * Textures, explicitly rather than through the resolver: these carry the
	 * descriptor's numbers so that a later `pixelFormat`/`width`/`height`
	 * agrees with what was requested. b492 died exactly there.
	 */
	class_addMethod(dev, sel_registerName("newTextureWithDescriptor:iosurface:plane:"),
	    (IMP)op2_new_texture3, "@@:@@Q");
	class_addMethod(dev, sel_registerName("newTextureWithDescriptor:"),
	    (IMP)op2_new_texture1, "@@:@");

	/*
	 * Buffers carry their length, so -contents can hand out storage of that
	 * size. b493: without this the write of 32 vertex bytes went to NULL.
	 */
	class_addMethod(dev, sel_registerName("newBufferWithLength:options:"),
	    (IMP)op2_new_buffer, "@@:QQ");

	/*
	 * Both protocols are inherited from MTLIOAccelDevice, but adding them
	 * by name costs nothing and makes the answer independent of what the
	 * base class happens to declare on this iOS build. MTLAddDevice
	 * asserts on both at lines 582 and 583.
	 */
	{
		Protocol *mtl = objc_getProtocol("MTLDevice");
		Protocol *spi = objc_getProtocol("MTLDeviceSPI");

		op2_log(@"protocol MTLDevice -> %s",
		    mtl != NULL ? "found" : "MISSING");
		op2_log(@"protocol MTLDeviceSPI -> %s",
		    spi != NULL ? "found" : "MISSING");
		if (mtl != NULL) {
			class_addProtocol(dev, mtl);
		}
		if (spi != NULL) {
			class_addProtocol(dev, spi);
		}
	}

	objc_registerClassPair(dev);

	op2_log(@"created %s (%s subclass), MTLDevice=%d MTLDeviceSPI=%d",
	    OP2_DEVICE_CLASS, OP2_BASE_CLASS,
	    [dev conformsToProtocol:objc_getProtocol("MTLDevice")],
	    [dev conformsToProtocol:objc_getProtocol("MTLDeviceSPI")]);

	/*
	 * The guard itself, evaluated the way the loader evaluates it. If this
	 * line says 0 the loader will return at 0x182fd8628 and the boot is
	 * over before it started -- so say it out loud.
	 */
	op2_log(@"guard isSubclassOfClass:%s -> %d", OP2_BASE_CLASS,
	    [dev isSubclassOfClass:base]);

	return dev;
}

/*
 * The class that carries +load. It exists at compile time; OP2MetalDevice
 * cannot, because MTLIOAccelDevice has no header.
 */
@interface OP2MetalLoader : NSObject
@end

@implementation OP2MetalLoader

+ (void)load
{
	op2_log(@"plugin loaded (pid %d %s)", getpid(), getprogname());

	/*
	 * b554 -- the name, first, before the device class and before any draw.
	 * This is the earliest moment this plugin executes, and b552 measured
	 * that it is 65 draws ahead of the first fetch. Everything below this
	 * line is about making a device the framework will accept; this line is
	 * about the program that device's draws will run.
	 */
	op2_declare_once();

	gDeviceClass = op2_make_device_class();
	op2_log(@"+load done, device class %s",
	    gDeviceClass != Nil ? "ready" : "MISSING");

	/*
	 * b486's lesson: ask the questions the loader asks, after it has
	 * returned, so the probe cannot re-enter the load. These four lines
	 * say whether the class is reachable through the two lookups and
	 * whether it passes the guard.
	 */
	dispatch_async(dispatch_get_main_queue(), ^{
		NSBundle *b = [NSBundle bundleWithPath:OP2_BUNDLE_PATH];
		id principal;

		op2_log(@"probe: bundle %s", b != nil ? "found" : "NIL");
		if (b == nil) {
			return;
		}
		op2_log(@"probe: infoDictionary %lu key(s)",
		    (unsigned long)[[b infoDictionary] count]);

		principal = [b objectForInfoDictionaryKey:@"NSPrincipalClass"];
		op2_log(@"probe: NSPrincipalClass = %s",
		    principal != nil ? [(NSString *)principal UTF8String] : "NIL");

		op2_log(@"probe: classNamed: -> %s",
		    class_getName([b classNamed:@OP2_DEVICE_CLASS]));
		op2_log(@"probe: principalClass -> %s",
		    class_getName([b principalClass]));
		op2_log(@"probe: done");
	});
}

/*
 * Foundation asks a class where it lives. The default is "not implemented",
 * which is why b486's stub answered nil -- and a nil here is one way
 * -[NSBundle classNamed:] concludes a class is not in the bundle. Returning
 * our own bundle is the honest answer: the class is in it.
 */
+ (NSBundle *)bundleForClass
{
	op2_log(@"+bundleForClass -> %s", OP2_BUNDLE_PATH);
	return [NSBundle bundleWithPath:OP2_BUNDLE_PATH];
}

@end
