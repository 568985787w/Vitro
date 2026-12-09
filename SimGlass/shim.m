// shim.dylib (iOS simulator), inserted into the glass helper by host.m, after SimRun's approach (MIT):
//  * com.apple.IOSurface.Remote and com.apple.metal.simulator connect to the host's listeners, whose ports the host
//    left in mach_ports_register slots 0 and 1 (what launchd_sim's lookup would give).
//  * com.apple.MTLCompilerService, a sim XPC service launchd_sim would start: spawned once with this dylib, whose
//    xpc_main replacement turns it into an anonymous listener and sends the listener's port back through the special
//    port the parent gave it as its bootstrap port. It ends with the helper.
#import <Foundation/Foundation.h>
#include <xpc/xpc.h>
#include <mach/mach.h>
#include <spawn.h>
#include <signal.h>
#include <fcntl.h>
#include <dlfcn.h>
extern char **environ;
xpc_endpoint_t xpc_endpoint_create_mach_port_4sim(mach_port_t);
xpc_endpoint_t xpc_endpoint_create(xpc_connection_t);
extern xpc_connection_t sr_create_mach_service(const char *, dispatch_queue_t, uint64_t) __asm("_xpc_connection_create_mach_service");
extern xpc_connection_t sr_create(const char *, dispatch_queue_t) __asm("_xpc_connection_create");
extern void sr_xpc_main(void (*)(xpc_connection_t)) __asm("_xpc_main");

static int verbose(void) { return getenv("SIMGLASS_VERBOSE") != NULL; }
static volatile pid_t gCompiler;

static mach_port_t slot(int i) {
  mach_port_t *ports = NULL;
  mach_msg_type_number_t n = 0;
  if (mach_ports_lookup(mach_task_self(), &ports, &n) || (unsigned)i >= n) return MACH_PORT_NULL;
  return ports[i];
}
static xpc_connection_t __attribute__((ns_returns_retained)) from_port(mach_port_t p, dispatch_queue_t q) {
  mach_port_mod_refs(mach_task_self(), p, MACH_PORT_RIGHT_SEND, 1);
  xpc_connection_t c = xpc_connection_create_from_endpoint(xpc_endpoint_create_mach_port_4sim(p));
  if (q) xpc_connection_set_target_queue(c, q);
  return c;
}
static xpc_connection_t __attribute__((ns_returns_retained)) my_create_mach_service(const char *name, dispatch_queue_t q, uint64_t flags) {
  int i = !strcmp(name, "com.apple.IOSurface.Remote") ? 0 : !strcmp(name, "com.apple.metal.simulator") ? 1 : -1;
  if (i >= 0) {
    mach_port_t p = slot(i);
    if (verbose()) fprintf(stderr, "[shim] %s -> slot %d port %#x\n", name, i, p);
    if (p) return from_port(p, q);
  }
  return sr_create_mach_service(name, q, flags);
}

typedef struct { mach_msg_header_t h; mach_msg_body_t b; mach_msg_port_descriptor_t p; } PortMsg;
typedef struct { PortMsg m; mach_msg_trailer_t t; } PortMsgIn;

static void end_compiler(void) {
  pid_t p = gCompiler;
  if (p > 0) kill(p, SIGTERM);
}
static void on_term(int sig) {
  end_compiler();
  signal(sig, SIG_DFL);
  raise(sig);
}

static mach_port_t compiler_port(void) {
  static mach_port_t port;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    char path[1024];
    snprintf(path, sizeof path, "%s/System/Library/Frameworks/Metal.framework/XPCServices/MTLCompilerService.xpc/MTLCompilerService", getenv("DYLD_ROOT_PATH") ?: "");
    mach_port_t rp;
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &rp);
    mach_port_insert_right(mach_task_self(), rp, rp, MACH_MSG_TYPE_MAKE_SEND);
    posix_spawnattr_t a;
    posix_spawnattr_init(&a);
    posix_spawnattr_setspecialport_np(&a, rp, TASK_BOOTSTRAP_PORT);
    // Only stdin/out/err: the helper's pipes to Vitro must close when the helper ends.
    posix_spawnattr_setflags(&a, POSIX_SPAWN_CLOEXEC_DEFAULT);
    posix_spawn_file_actions_t files;
    posix_spawn_file_actions_init(&files);
    for (int fd = 0; fd <= 2; fd++)
      if (fcntl(fd, F_GETFD) != -1) posix_spawn_file_actions_addinherit_np(&files, fd);
    NSMutableArray *env = [NSMutableArray array];
    for (char **e = environ; *e; e++)
      if (strncmp(*e, "XPC_FLAGS=", 10)) [env addObject:@(*e)];
    [env addObjectsFromArray:@[ @"SIMGLASS_ROLE=xpcservice", @"XPC_FLAGS=0x2", @"MallocNanoZone=1" ]];
    char *cenv[256];
    int n = 0;
    for (NSString *s in env)
      if (n < 255) cenv[n++] = strdup(s.UTF8String);
    cenv[n] = NULL;
    char *argv[] = { path, NULL };
    pid_t pid;
    int st = posix_spawn(&pid, path, &files, &a, argv, cenv);
    if (st) {
      fprintf(stderr, "[shim] spawning %s: %s\n", path, strerror(st));
      return;
    }
    gCompiler = pid;
    atexit(end_compiler);
    signal(SIGTERM, on_term);
    signal(SIGINT, on_term);
    PortMsgIn in = {0};
    kern_return_t kr = mach_msg(&in.m.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof in, rp, 20000, MACH_PORT_NULL);
    if (kr) {
      fprintf(stderr, "[shim] no listener from the compiler service: %s\n", mach_error_string(kr));
      return;
    }
    port = in.m.p.name;
    if (verbose()) fprintf(stderr, "[shim] MTLCompilerService pid %d -> listener %#x\n", pid, port);
  });
  return port;
}
static xpc_connection_t __attribute__((ns_returns_retained)) my_create(const char *name, dispatch_queue_t q) {
  if (name && !strcmp(name, "com.apple.MTLCompilerService")) {
    mach_port_t p = compiler_port();
    if (p) return from_port(p, q);
  }
  return sr_create(name, q);
}
// In the spawned service: its handler on an anonymous listener, whose port goes to the parent.
static void my_xpc_main(void (*handler)(xpc_connection_t)) {
  if (!getenv("SIMGLASS_ROLE")) {
    sr_xpc_main(handler);
    return;
  }
  xpc_connection_t l = sr_create(NULL, NULL);
  // One queue for all peers: the compiler is not written for concurrent connections.
  dispatch_queue_t peers = dispatch_queue_create("peers", DISPATCH_QUEUE_SERIAL);
  xpc_connection_set_event_handler(l, ^(xpc_object_t peer) {
    if (xpc_get_type(peer) != XPC_TYPE_CONNECTION) return;
    xpc_connection_set_target_queue(peer, peers);
    handler(peer);
  });
  xpc_connection_activate(l);
  mach_port_t (*copy)(xpc_endpoint_t) = dlsym(RTLD_DEFAULT, "xpc_endpoint_copy_listener_port_4sim");
  mach_port_t lp = copy ? copy(xpc_endpoint_create(l)) : MACH_PORT_NULL;
  mach_port_t bp = MACH_PORT_NULL;
  task_get_special_port(mach_task_self(), TASK_BOOTSTRAP_PORT, &bp);
  PortMsg m = {0};
  m.h.msgh_bits = MACH_MSGH_BITS_SET(MACH_MSG_TYPE_COPY_SEND, 0, 0, MACH_MSGH_BITS_COMPLEX);
  m.h.msgh_size = sizeof m;
  m.h.msgh_remote_port = bp;
  m.b.msgh_descriptor_count = 1;
  m.p.name = lp;
  m.p.disposition = MACH_MSG_TYPE_COPY_SEND;
  m.p.type = MACH_MSG_PORT_DESCRIPTOR;
  kern_return_t kr = mach_msg(&m.h, MACH_SEND_MSG, sizeof m, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL);
  if (verbose()) fprintf(stderr, "[shim] service listener %#x sent: %s\n", lp, mach_error_string(kr));
  pid_t parent = getppid();
  dispatch_source_t ds = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, parent, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
  dispatch_source_set_event_handler(ds, ^{ exit(0); });   // ends with the helper
  dispatch_resume(ds);
  if (getppid() != parent) exit(0);
  dispatch_main();
}
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *n, *o; } interposers[] = {
  { (const void *)my_create_mach_service, (const void *)sr_create_mach_service },
  { (const void *)my_create, (const void *)sr_create },
  { (const void *)my_xpc_main, (const void *)sr_xpc_main },
};
