// KuwoBridge 0.1.0 — minimal LiveContainer tweak probe.
//
// Question under test: can Kuwo Music's own process read its own
// nowPlayingInfo via [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo?
//
// Rules (see KUWO_BRIDGE_MECHANISM.md):
//  - No hooking, no swizzling, no MediaRemote, no private entitlements,
//    no network. Only Foundation + MediaPlayer (public framework).
//  - Constructor does only: bundle-id prefix check + start a GCD timer.
//    No UIKit anywhere.
//  - Poll every 2s with a GCD timer (no NSTimer), write a JSON snapshot
//    (overwrite) + append a log line, both into the shared Documents dir
//    (LC_HOME_PATH/Documents, same as LCProbe). Without LC_HOME_PATH,
//    fall back to our own Documents dir and note it in the log.
//  - Writes are NON-atomic on purpose: LCProbe's atomic port-file writes
//    failed 11x on device with a ".tmp permission denied" error
//    (2026-11-27), so we never use NSDataWritingAtomic here.

#import <Foundation/Foundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <dispatch/dispatch.h>

#define KB_VERSION @"0.1.0"
#define KB_BUNDLE_PREFIX @"com.yeelion.kwplayer"
#define KB_SNAPSHOT_NAME @"KuwoBridgeSnapshot.json"
#define KB_LOG_NAME @"KuwoBridge.log"

static NSString *gKBDocumentsDir = nil;
static BOOL gKBUsedLCHomePath = NO;
static NSString *gKBSnapshotPath = nil;
static NSString *gKBLogPath = nil;
static dispatch_source_t gKBTimer = nil;
static long gKBPollCount = 0;

#pragma mark - Paths

static NSString *KBResolveDocumentsDir(void) {
    // Same lookup LCProbe uses: LC_HOME_PATH env var + Documents.
    const char *lcHome = getenv("LC_HOME_PATH");
    if (lcHome != NULL && lcHome[0] != '\0') {
        gKBUsedLCHomePath = YES;
        return [[NSString stringWithUTF8String:lcHome]
                stringByAppendingPathComponent:@"Documents"];
    }
    gKBUsedLCHomePath = NO;
    NSArray<NSString *> *dirs = NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES);
    return dirs.firstObject ?: NSTemporaryDirectory();
}

#pragma mark - Logging

static NSString *KBNowString(void) {
    static NSDateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ssZZZZZ";
    });
    return [formatter stringFromDate:[NSDate date]];
}

static void KBLog(NSString *format, ...) {
    if (gKBLogPath == nil) return;
    va_list args;
    va_start(args, format);
    NSString *body = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSString *line = [NSString stringWithFormat:@"[%@] %@\n", KBNowString(), body];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (data == nil) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:gKBLogPath]) {
        // Non-atomic create; append below handles the rest.
        [data writeToFile:gKBLogPath atomically:NO];
        return;
    }
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:gKBLogPath];
    if (fh == nil) return;
    @try {
        [fh seekToEndOfFile];
        [fh writeData:data];
    } @catch (NSException *e) {
        // Logging must never crash the host app.
    } @finally {
        [fh closeFile];
    }
}

#pragma mark - Polling

static id KBJSONValue(id value) {
    if (value == nil || value == [NSNull null]) return [NSNull null];
    if ([value isKindOfClass:[NSString class]] ||
        [value isKindOfClass:[NSNumber class]]) {
        return value;
    }
    // Anything else (artwork etc.) — we do not request those keys, but
    // never let an unexpected type break JSON serialization.
    return [value description] ?: [NSNull null];
}

static void KBPoll(void) {
    @autoreleasepool {
        gKBPollCount++;
        NSDictionary *info = nil;
        @try {
            info = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
        } @catch (NSException *e) {
            KBLog(@"poll #%ld EXCEPTION reading nowPlayingInfo: %@", gKBPollCount, e.reason);
            return;
        }

        NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
        NSMutableDictionary *snap = [NSMutableDictionary dictionary];
        snap[@"probe"] = @"KuwoBridge";
        snap[@"version"] = KB_VERSION;
        snap[@"bundleId"] = bundleId;
        snap[@"ts"] = @([[NSDate date] timeIntervalSince1970]);
        snap[@"time"] = KBNowString();
        snap[@"lcHomePathUsed"] = @(gKBUsedLCHomePath);
        snap[@"documentsDir"] = gKBDocumentsDir ?: @"";
        snap[@"poll"] = @(gKBPollCount);
        snap[@"nowPlaying"] = @(info != nil);
        snap[@"title"] = KBJSONValue(info[MPMediaItemPropertyTitle]);
        snap[@"artist"] = KBJSONValue(info[MPMediaItemPropertyArtist]);
        snap[@"album"] = KBJSONValue(info[MPMediaItemPropertyAlbumTitle]);
        snap[@"duration"] = KBJSONValue(info[MPMediaItemPropertyPlaybackDuration]);
        snap[@"elapsed"] = KBJSONValue(info[MPNowPlayingInfoPropertyElapsedPlaybackTime]);
        snap[@"rate"] = KBJSONValue(info[MPNowPlayingInfoPropertyPlaybackRate]);

        NSError *jsonError = nil;
        NSData *json = [NSJSONSerialization dataWithJSONObject:snap
                                                       options:NSJSONWritingPrettyPrinted |
                                                               NSJSONWritingSortedKeys
                                                         error:&jsonError];
        if (json != nil) {
            // Deliberately non-atomic (see header comment: atomic writes
            // failed on device in LCProbe).
            NSError *writeError = nil;
            BOOL ok = [json writeToFile:gKBSnapshotPath
                                options:0
                                  error:&writeError];
            if (!ok) {
                KBLog(@"poll #%ld snapshot write FAILED: %@", gKBPollCount, writeError.localizedDescription);
            }
        } else {
            KBLog(@"poll #%ld snapshot JSON FAILED: %@", gKBPollCount, jsonError.localizedDescription);
        }

        id title = snap[@"title"];
        id artist = snap[@"artist"];
        id album = snap[@"album"];
        id duration = snap[@"duration"];
        id elapsed = snap[@"elapsed"];
        id rate = snap[@"rate"];
        KBLog(@"poll #%ld nowPlaying=%@ title=%@ artist=%@ album=%@ duration=%@ elapsed=%@ rate=%@",
              gKBPollCount, info != nil ? @"yes" : @"no",
              title == [NSNull null] ? @"(nil)" : title,
              artist == [NSNull null] ? @"(nil)" : artist,
              album == [NSNull null] ? @"(nil)" : album,
              duration == [NSNull null] ? @"(nil)" : duration,
              elapsed == [NSNull null] ? @"(nil)" : elapsed,
              rate == [NSNull null] ? @"(nil)" : rate);
    }
}

#pragma mark - Entry point

__attribute__((constructor, used))
static void KuwoBridgeInit(void) {
    @autoreleasepool {
        gKBDocumentsDir = KBResolveDocumentsDir();
        gKBSnapshotPath = [gKBDocumentsDir stringByAppendingPathComponent:KB_SNAPSHOT_NAME];
        gKBLogPath = [gKBDocumentsDir stringByAppendingPathComponent:KB_LOG_NAME];

        NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
        KBLog(@"KuwoBridge %@ loaded, bundleId=%@, LC_HOME_PATH=%@, dir=%@",
              KB_VERSION, bundleId ?: @"(nil)",
              gKBUsedLCHomePath ? @"present" : @"absent (fell back to own Documents)",
              gKBDocumentsDir);

        // Double safety net (the folder selection in LC is the first):
        // only run inside Kuwo Music. Any other guest: log and stay idle.
        if (bundleId == nil || ![bundleId hasPrefix:KB_BUNDLE_PREFIX]) {
            KBLog(@"bundleId does not start with %@ — staying idle", KB_BUNDLE_PREFIX);
            return;
        }

        dispatch_queue_t queue = dispatch_queue_create("com.guhailong.kuwobridge.poll",
                                                       DISPATCH_QUEUE_SERIAL);
        gKBTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
        if (gKBTimer == nil) {
            KBLog(@"ERROR: could not create GCD timer");
            return;
        }
        dispatch_source_set_timer(gKBTimer,
                                  dispatch_time(DISPATCH_TIME_NOW, 0),
                                  (uint64_t)(2ull * NSEC_PER_SEC),
                                  (uint64_t)(500ull * NSEC_PER_MSEC));
        dispatch_source_set_event_handler(gKBTimer, ^{
            KBPoll();
        });
        dispatch_resume(gKBTimer);
        KBLog(@"polling started (every 2s, GCD timer)");
    }
}
