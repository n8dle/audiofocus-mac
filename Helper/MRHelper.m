// MediaRemote helper. Loaded into /usr/bin/perl (see mrhelper.pl), because
// since macOS 15.4 only Apple-signed processes may use MediaRemote.
//
// stdout: one JSON line {"players":[...]} whenever the set of players or their
//         state changes. State is re-read when MediaRemote posts a change
//         notification, plus a slow fallback poll for anything it misses.
// stdin:  "send <pid> <bundleId> <command>"  - command to one specific player
//         "current <command>"               - command to the now playing app
// Exits when stdin closes (the app quit).

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <math.h>
#include <unistd.h>

typedef void (*GetClients_t)(dispatch_queue_t, void (^)(NSArray *));
typedef CFStringRef (*ClientBID_t)(id);
typedef int (*ClientPID_t)(id);
typedef id (*LocalOrigin_t)(void);
typedef CFTypeRef (*PathCreate_t)(id, id, id);
typedef void (*StateForPlayer_t)(id, dispatch_queue_t, void (^)(unsigned int));
typedef void (*InfoForPlayer_t)(id, bool, dispatch_queue_t, void (^)(NSDictionary *, id));
typedef void (*CmdsForPlayer_t)(id, dispatch_queue_t, void (^)(NSArray *));
typedef int (*CmdGet_t)(id);
typedef Boolean (*CmdEnabled_t)(id);
typedef void (*SendToPlayer_t)(unsigned int, NSDictionary *, id, unsigned int, dispatch_queue_t,
                               void (^)(unsigned int, NSArray *));
typedef bool (*Send_t)(unsigned int, id);
typedef void (*NowPlayingPID_t)(dispatch_queue_t, void (^)(int));
typedef void (*Register_t)(dispatch_queue_t);

static void *mr;
static dispatch_queue_t workQ, cbQ;
static dispatch_source_t stdinSource, pollTimer;
static NSMutableData *inBuf;
static NSString *lastSig;
static NSString *kTitle, *kDuration, *kElapsed, *kTimestamp, *kRate;

static GetClients_t getClients_;
static ClientBID_t clientBID_;
static ClientPID_t clientPID_;
static LocalOrigin_t localOrigin_;
static PathCreate_t pathCreate_;
static StateForPlayer_t stateForPlayer_;
static InfoForPlayer_t infoForPlayer_;
static CmdsForPlayer_t cmdsForPlayer_;
static CmdGet_t cmdGet_;
static CmdEnabled_t cmdEnabled_;
static SendToPlayer_t sendToPlayer_;
static Send_t send_;
static NowPlayingPID_t nowPlayingPID_;
static Register_t register_;
static dispatch_queue_t notifQ;
static bool pollScheduled;

#define DEBOUNCE_MS 50
#define FALLBACK_POLL_MS 30000  // safety net only: notifications cover start, pause, end and closing

static void poll(void);

/// Coalesces bursts of notifications into one re-read. Runs on workQ.
static void schedulePoll(void) {
    if (pollScheduled) return;
    pollScheduled = true;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, DEBOUNCE_MS * NSEC_PER_MSEC), workQ, ^{
      pollScheduled = false;
      poll();
    });
}

static NSString *strConst(const char *name) {
    NSString *__unsafe_unretained *p = (NSString * __unsafe_unretained *)dlsym(mr, name);
    return p && *p ? *p : @(name);
}

static double num(id v) {
    if (![v respondsToSelector:@selector(doubleValue)]) return 0;
    double d = [v doubleValue];
    return isfinite(d) ? d : 0;
}

static NSArray *getClients(void) {
    __block NSArray *result = nil;
    dispatch_semaphore_t s = dispatch_semaphore_create(0);
    getClients_(cbQ, ^(NSArray *a) {
      result = [a copy];
      dispatch_semaphore_signal(s);
    });
    if (dispatch_semaphore_wait(s, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) != 0) return nil;
    return result ?: @[];
}

static id pathFor(id client) {
    return (__bridge_transfer id)pathCreate_(localOrigin_(), client, nil);
}

static NSString *parentOf(id client) {
    SEL sel = NSSelectorFromString(@"parentApplicationBundleIdentifier");
    if (![client respondsToSelector:sel]) return nil;
    id (*msg)(id, SEL) = (id (*)(id, SEL))[client methodForSelector:sel];
    id p = msg(client, sel);
    return [p isKindOfClass:NSString.class] ? p : nil;
}

static void emit(NSDictionary *d) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    if (!json) return;
    fwrite(json.bytes, 1, json.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static void poll(void) {
    @autoreleasepool {
        NSArray *clients = getClients();
        if (!clients) return;

        // Commands only reliably reach the app macOS elected as "now playing";
        // a command aimed at any other player is delivered to that app instead.
        __block int nowPID = 0;
        dispatch_semaphore_t pidRead = dispatch_semaphore_create(0);
        nowPlayingPID_(cbQ, ^(int pid) {
          nowPID = pid;
          dispatch_semaphore_signal(pidRead);
        });
        dispatch_semaphore_wait(pidRead, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));

        NSMutableArray *players = [NSMutableArray array];
        NSMutableArray *sig = [NSMutableArray array];
        for (id client in clients) {
            NSString *bid = (__bridge NSString *)clientBID_(client);
            if (bid.length == 0) continue;
            int pid = clientPID_(client);
            id path = pathFor(client);
            if (!path) continue;

            __block unsigned state = 0;
            __block NSDictionary *info = nil;
            __block NSArray *cmds = nil;
            dispatch_group_t g = dispatch_group_create();
            dispatch_group_enter(g);
            stateForPlayer_(path, cbQ, ^(unsigned x) {
              state = x;
              dispatch_group_leave(g);
            });
            dispatch_group_enter(g);
            infoForPlayer_(path, false, cbQ, ^(NSDictionary *d, id artwork) {
              info = [d copy];
              dispatch_group_leave(g);
            });
            dispatch_group_enter(g);
            cmdsForPlayer_(path, cbQ, ^(NSArray *a) {
              cmds = [a copy];
              dispatch_group_leave(g);
            });
            if (dispatch_group_wait(g, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) != 0) continue;

            NSMutableArray *enabled = [NSMutableArray array];
            for (id c in cmds) {
                if (cmdEnabled_(c)) [enabled addObject:@(cmdGet_(c))];
            }
            NSString *title = [info[kTitle] isKindOfClass:NSString.class] ? info[kTitle] : @"";
            double duration = num(info[kDuration]);
            double elapsed = num(info[kElapsed]);
            double rate = num(info[kRate]);
            NSDate *ts = [info[kTimestamp] isKindOfClass:NSDate.class] ? info[kTimestamp] : nil;
            if (state == 1 && ts && rate > 0) elapsed += -[ts timeIntervalSinceNow] * rate;

            NSMutableDictionary *p = [@{
                @"pid" : @(pid),
                @"bid" : bid,
                @"state" : @(state),
                @"title" : title,
                @"duration" : @(duration),
                @"elapsed" : @(elapsed),
                @"cmds" : enabled
            } mutableCopy];
            NSString *parent = parentOf(client);
            if (parent) p[@"parent"] = parent;
            [players addObject:p];
            [sig addObject:[NSString stringWithFormat:@"%d|%@|%u|%@|%.0f|%@", pid, bid, state, title,
                                                      duration, [enabled componentsJoinedByString:@","]]];
        }
        [sig addObject:[NSString stringWithFormat:@"now=%d", nowPID]];
        NSString *s = [sig componentsJoinedByString:@"\n"];
        if ([s isEqualToString:lastSig]) return;
        lastSig = s;
        emit(@{@"players" : players, @"nowPlayingPID" : @(nowPID)});
    }
}

static void handleLine(NSString *line) {
    NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
    if (parts.count == 4 && [parts[0] isEqualToString:@"send"]) {
        int pid = parts[1].intValue;
        NSString *bid = parts[2];
        unsigned cmd = (unsigned)parts[3].intValue;
        for (id client in getClients()) {
            if (clientPID_(client) != pid) continue;
            if (![(__bridge NSString *)clientBID_(client) isEqualToString:bid]) continue;
            sendToPlayer_(cmd, nil, pathFor(client), 0, cbQ, ^(unsigned err, NSArray *statuses) {
              if (err) fprintf(stderr, "send %u to %s failed: %u\n", cmd, bid.UTF8String, err);
            });
            break;
        }
    } else if (parts.count == 2 && [parts[0] isEqualToString:@"current"]) {
        send_((unsigned)parts[1].intValue, nil);
    }
    // Report the result quickly instead of waiting for the next poll.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), workQ, ^{ poll(); });
}

static void readStdin(void) {
    char tmp[1024];
    ssize_t n = read(STDIN_FILENO, tmp, sizeof tmp);
    if (n <= 0) exit(0);
    [inBuf appendBytes:tmp length:(NSUInteger)n];
    NSData *nl = [NSData dataWithBytes:"\n" length:1];
    for (;;) {
        NSRange r = [inBuf rangeOfData:nl options:0 range:NSMakeRange(0, inBuf.length)];
        if (r.location == NSNotFound) break;
        NSString *line = [[NSString alloc] initWithData:[inBuf subdataWithRange:NSMakeRange(0, r.location)]
                                               encoding:NSUTF8StringEncoding];
        [inBuf replaceBytesInRange:NSMakeRange(0, r.location + 1) withBytes:NULL length:0];
        if (line.length) handleLine(line);
    }
}

void mrhelper_main(void) {
    mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!mr) {
        fprintf(stderr, "MediaRemote not available\n");
        exit(2);
    }
#define LOAD(var, type, name)                                                                      \
    var = (type)dlsym(mr, name);                                                                   \
    if (!var) {                                                                                    \
        fprintf(stderr, "missing symbol %s\n", name);                                              \
        exit(3);                                                                                   \
    }
    LOAD(getClients_, GetClients_t, "MRMediaRemoteGetNowPlayingClients");
    LOAD(clientBID_, ClientBID_t, "MRNowPlayingClientGetBundleIdentifier");
    LOAD(clientPID_, ClientPID_t, "MRNowPlayingClientGetProcessIdentifier");
    LOAD(localOrigin_, LocalOrigin_t, "MRMediaRemoteGetLocalOrigin");
    LOAD(pathCreate_, PathCreate_t, "MRNowPlayingPlayerPathCreate");
    LOAD(stateForPlayer_, StateForPlayer_t, "MRMediaRemoteGetPlaybackStateForPlayer");
    LOAD(infoForPlayer_, InfoForPlayer_t, "MRMediaRemoteGetNowPlayingInfoForPlayer");
    LOAD(cmdsForPlayer_, CmdsForPlayer_t, "MRMediaRemoteGetSupportedCommandsForPlayer");
    LOAD(cmdGet_, CmdGet_t, "MRMediaRemoteCommandInfoGetCommand");
    LOAD(cmdEnabled_, CmdEnabled_t, "MRMediaRemoteCommandInfoGetEnabled");
    LOAD(sendToPlayer_, SendToPlayer_t, "MRMediaRemoteSendCommandToPlayer");
    LOAD(send_, Send_t, "MRMediaRemoteSendCommand");
    LOAD(nowPlayingPID_, NowPlayingPID_t, "MRMediaRemoteGetNowPlayingApplicationPID");
    LOAD(register_, Register_t, "MRMediaRemoteRegisterForNowPlayingNotifications");
#undef LOAD

    kTitle = strConst("kMRMediaRemoteNowPlayingInfoTitle");
    kDuration = strConst("kMRMediaRemoteNowPlayingInfoDuration");
    kElapsed = strConst("kMRMediaRemoteNowPlayingInfoElapsedTime");
    kTimestamp = strConst("kMRMediaRemoteNowPlayingInfoTimestamp");
    kRate = strConst("kMRMediaRemoteNowPlayingInfoPlaybackRate");

    workQ = dispatch_queue_create("mrhelper.work", DISPATCH_QUEUE_SERIAL);
    cbQ = dispatch_queue_create("mrhelper.callbacks", DISPATCH_QUEUE_SERIAL);
    inBuf = [NSMutableData data];

    stdinSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, workQ);
    dispatch_source_set_event_handler(stdinSource, ^{ readStdin(); });
    dispatch_resume(stdinSource);

    // Change notifications from MediaRemote trigger a (debounced) re-read.
    const bool debug = getenv("MRHELPER_DEBUG") != NULL;
    notifQ = dispatch_queue_create("mrhelper.notifications", DISPATCH_QUEUE_SERIAL);
    [[NSNotificationCenter defaultCenter]
        addObserverForName:nil
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification *n) {
                  NSString *name = n.name;
                  if (![name hasPrefix:@"kMRMediaRemote"] && ![name hasPrefix:@"_MRMediaRemote"]) return;
                  if (debug) fprintf(stderr, "notification %s\n", name.UTF8String);
                  dispatch_async(workQ, ^{ schedulePoll(); });
                }];
    register_(notifQ);

    // Rare safety net in case a notification gets lost (e.g. mediaremoted restarts).
    pollTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, workQ);
    dispatch_source_set_timer(pollTimer, DISPATCH_TIME_NOW, FALLBACK_POLL_MS * NSEC_PER_MSEC,
                              5000 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(pollTimer, ^{ poll(); });
    dispatch_resume(pollTimer);

    dispatch_main();
}
