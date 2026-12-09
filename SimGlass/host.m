// vitro-simglass-host (macOS): runs the iOS simulator's glass helper without booting a simulator.
//
//   vitro-simglass-host <runtime root> <version> <build> <helper> <shim.dylib> <home>
//
// The sim side of Metal and IOSurface talks to the host through XPC services launchd_sim would provide. Here they are
// served from this process (after SimRun's gpuhost, MIT): an IOSurfaceRemoteServer and MTLSimImplementation, each on
// an anonymous sim2host XPC listener, their ports left in mach_ports_register slots 0 and 1 for the helper's shim
// (shim.m) to connect to. The helper is then spawned with the environment launchd_sim would give it. It inherits
// fds 0–4: 3 and 4 are Vitro's request and reply pipes (Helper.swift). This process ends with Vitro (its parent) and
// with the helper.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <xpc/xpc.h>
#include <dlfcn.h>
#include <spawn.h>
#include <signal.h>
#include <fcntl.h>
#include <mach/mach.h>

@interface IOSurfaceRemoteServer : NSObject
- (instancetype)initWithListener:(xpc_connection_t)listener options:(NSDictionary *)options;
@end
xpc_endpoint_t xpc_endpoint_create(xpc_connection_t);
mach_port_t xpc_endpoint_copy_listener_port_4sim(xpc_endpoint_t);
void xpc_connection_enable_sim2host_4sim(xpc_connection_t);

static id gSurfaces;
static xpc_connection_t gSurfaceListener, gMetalListener;
static pid_t gChild;

static mach_port_t listener_port(xpc_connection_t l) {
  xpc_endpoint_t e = xpc_endpoint_create(l);
  return e ? xpc_endpoint_copy_listener_port_4sim(e) : MACH_PORT_NULL;
}

static void end(int status) {
  if (gChild > 0) kill(gChild, SIGTERM);
  _exit(status);
}

int main(int argc, char **argv) {
  @autoreleasepool {
    if (argc < 7) {
      fprintf(stderr, "usage: %s <runtime root> <version> <build> <helper> <shim> <home>\n", argv[0]);
      return 64;
    }
    NSString *root = @(argv[1]), *version = @(argv[2]), *build = @(argv[3]), *home = @(argv[6]);
    const char *helper = argv[4], *shim = argv[5];

    // Vitro gone (or asking us to stop): the helper goes too.
    signal(SIGTERM, SIG_IGN);
    dispatch_source_t term = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(term, ^{ end(0); });
    dispatch_resume(term);
    pid_t parent = getppid();
    dispatch_source_t orphan = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, parent, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(orphan, ^{ end(0); });
    dispatch_resume(orphan);
    if (getppid() != parent || parent == 1) end(0);

    gSurfaceListener = xpc_connection_create(NULL, dispatch_queue_create("iosurface", DISPATCH_QUEUE_SERIAL));
    xpc_connection_enable_sim2host_4sim(gSurfaceListener);
    gSurfaces = [[NSClassFromString(@"IOSurfaceRemoteServer") alloc] initWithListener:gSurfaceListener options:@{}];
    void *h = dlopen("/System/Library/PrivateFrameworks/MTLSimImplementation.framework/MTLSimImplementation", RTLD_NOW);
    int (*init)(xpc_connection_t, uint64_t, uint64_t) = h ? dlsym(h, "init_with_xpc_connection") : NULL;
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!gSurfaces || !init || !device) {
      fprintf(stderr, "host: IOSurfaceRemoteServer %p, MTLSimImplementation %p, device %p\n", gSurfaces, init, device);
      return 2;
    }
    gMetalListener = xpc_connection_create(NULL, dispatch_get_main_queue());
    xpc_connection_enable_sim2host_4sim(gMetalListener);
    init(gMetalListener, device.registryID, 0);
    mach_port_t ports[2] = { listener_port(gSurfaceListener), listener_port(gMetalListener) };
    kern_return_t kr = mach_ports_register(mach_task_self(), ports, 2);
    if (kr != KERN_SUCCESS) {
      fprintf(stderr, "host: mach_ports_register: %s\n", mach_error_string(kr));
      return 2;
    }

    [[NSFileManager defaultManager] createDirectoryAtPath:[home stringByAppendingPathComponent:@"tmp"]
                              withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableArray<NSString *> *env = [NSMutableArray arrayWithArray:@[
      [@"DYLD_ROOT_PATH=" stringByAppendingString:root],
      [@"SIMULATOR_ROOT=" stringByAppendingString:root],
      [@"IPHONE_SIMULATOR_ROOT=" stringByAppendingString:root],
      [@"SIMULATOR_RUNTIME_VERSION=" stringByAppendingString:version],
      [@"SIMULATOR_RUNTIME_BUILD_VERSION=" stringByAppendingString:build],
      @"SIMULATOR_MODEL_IDENTIFIER=iPhone18,1",
      @"SIMULATOR_DEVICE_NAME=iPhone",
      @"SIMULATOR_UDID=00000000-0000-0000-0000-000000000000",
      [@"SIMULATOR_HOST_HOME=" stringByAppendingString:NSHomeDirectory()],
      [@"HOME=" stringByAppendingString:home],
      [@"CFFIXED_USER_HOME=" stringByAppendingString:home],
      [@"TMPDIR=" stringByAppendingFormat:@"%@/tmp/", home],
      [@"SIMULATOR_SHARED_RESOURCES_DIRECTORY=" stringByAppendingString:home],
      [@"DYLD_INSERT_LIBRARIES=" stringByAppendingString:@(shim)],
    ]];
    if (getenv("SIMGLASS_VERBOSE")) [env addObject:@"SIMGLASS_VERBOSE=1"];
    if (getenv("SIMGLASS_TREE")) [env addObject:[@"SIMGLASS_TREE=" stringByAppendingString:@(getenv("SIMGLASS_TREE"))]];
    char *cenv[32];
    int n = 0;
    for (NSString *e in env) cenv[n++] = strdup(e.UTF8String);
    cenv[n] = NULL;

    // The helper gets fds 0–4 and nothing else of ours.
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);
    posix_spawn_file_actions_t files;
    posix_spawn_file_actions_init(&files);
    for (int fd = 0; fd <= 4; fd++)
      if (fcntl(fd, F_GETFD) != -1) posix_spawn_file_actions_addinherit_np(&files, fd);
    char *args[] = { (char *)helper, NULL };
    int st = posix_spawn(&gChild, helper, &files, &attr, args, cenv);
    if (st) {
      fprintf(stderr, "host: spawning %s: %s\n", helper, strerror(st));
      return 3;
    }
    close(3);
    close(4);
    dispatch_source_t exited = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, gChild, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(exited, ^{
      int s = 0;
      waitpid(gChild, &s, 0);
      if (!WIFEXITED(s) || WEXITSTATUS(s)) fprintf(stderr, "host: helper ended (status %#x)\n", s);
      gChild = 0;
      exit(WIFEXITED(s) ? WEXITSTATUS(s) : 128 + WTERMSIG(s));
    });
    dispatch_resume(exited);
    dispatch_main();
  }
}
