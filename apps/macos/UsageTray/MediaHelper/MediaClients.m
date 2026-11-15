// Streams what every MediaRemote client is playing, one JSON line per change.
//
// Runs inside /usr/bin/perl (usagetray-media-clients.pl), which macOS still
// lets read MediaRemote — the same route as the vendored mediaremote-adapter,
// which only reports the one client the system considers active. This reports
// all of them, so the notch can show YouTube Music while a YouTube video is
// what the system last heard from (design.md §12.4).
//
// The private functions' shapes were measured on macOS 27.2:
//   MRMediaRemoteGetNowPlayingClients(queue, ^(CFArrayRef clients))
//   MRNowPlayingPlayerPathCreate(origin, client, player)
//   MRMediaRemoteGetNowPlayingInfoForPlayer(path, NULL, queue, ^(CFDictionaryRef, void *))

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <signal.h>
#include <stdio.h>

typedef void (*GetClients_t)(dispatch_queue_t, void (^)(CFArrayRef));
typedef void *(*GetLocalOrigin_t)(void);
typedef void *(*PathCreate_t)(void *, void *, void *);
typedef void (*InfoForPlayer_t)(void *, void *, dispatch_queue_t, void (^)(CFDictionaryRef, void *));

static const NSTimeInterval kInterval = 1.0;
static const int64_t kTimeout = (int64_t)(1.5 * NSEC_PER_SEC);

static void emit(NSDictionary *object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    if (!data) return;
    fwrite(data.bytes, 1, data.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static id string(id value) {
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

static id number(id value) {
    return [value isKindOfClass:[NSNumber class]] ? value : nil;
}

__attribute__((visibility("default"))) void dropsini_media_clients_stream(void) {
    // A closed pipe — the app quit or crashed — ends this process.
    signal(SIGPIPE, SIG_DFL);

    void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    GetClients_t getClients = mr ? dlsym(mr, "MRMediaRemoteGetNowPlayingClients") : NULL;
    GetLocalOrigin_t getOrigin = mr ? dlsym(mr, "MRMediaRemoteGetLocalOrigin") : NULL;
    PathCreate_t pathCreate = mr ? dlsym(mr, "MRNowPlayingPlayerPathCreate") : NULL;
    InfoForPlayer_t infoForPlayer = mr ? dlsym(mr, "MRMediaRemoteGetNowPlayingInfoForPlayer") : NULL;
    if (!getClients || !getOrigin || !pathCreate || !infoForPlayer) {
        emit(@{@"error": @"MediaRemote symbols missing"});
        exit(2);
    }

    dispatch_queue_t queue = dispatch_queue_create("dropsini.media-clients", DISPATCH_QUEUE_SERIAL);
    NSMutableDictionary<NSString *, NSData *> *sentArtwork = [NSMutableDictionary dictionary];
    NSData *lastSent = nil;

    while (1) {
        @autoreleasepool {
            dispatch_semaphore_t gotClients = dispatch_semaphore_create(0);
            __block NSArray *clients = @[];
            getClients(queue, ^(CFArrayRef list) {
                if (list) clients = [(__bridge NSArray *)list copy];
                dispatch_semaphore_signal(gotClients);
            });
            dispatch_semaphore_wait(gotClients, dispatch_time(DISPATCH_TIME_NOW, kTimeout));

            void *origin = getOrigin();
            NSMutableArray *entries = [NSMutableArray array];
            NSMutableDictionary<NSString *, NSString *> *artworkThisTime = [NSMutableDictionary dictionary];

            for (id client in clients) {
                NSString *bundle = [client respondsToSelector:@selector(bundleIdentifier)] ? string([client performSelector:@selector(bundleIdentifier)]) : nil;
                if (!bundle) continue;
                NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithObject:bundle forKey:@"bundleIdentifier"];
                if ([client respondsToSelector:@selector(displayName)]) {
                    NSString *name = string([client performSelector:@selector(displayName)]);
                    if (name) entry[@"displayName"] = name;
                }

                void *path = pathCreate(origin, (__bridge void *)client, NULL);
                if (!path) continue;
                dispatch_semaphore_t gotInfo = dispatch_semaphore_create(0);
                __block NSDictionary *info = nil;
                infoForPlayer(path, NULL, queue, ^(CFDictionaryRef dict, void *unused) {
                    if (dict) info = [(__bridge NSDictionary *)dict copy];
                    dispatch_semaphore_signal(gotInfo);
                });
                dispatch_semaphore_wait(gotInfo, dispatch_time(DISPATCH_TIME_NOW, kTimeout));
                CFRelease(path);

                if (info) {
                    id title = string(info[@"kMRMediaRemoteNowPlayingInfoTitle"]);
                    if (title) entry[@"title"] = title;
                    id artist = string(info[@"kMRMediaRemoteNowPlayingInfoArtist"]);
                    if (artist) entry[@"artist"] = artist;
                    id album = string(info[@"kMRMediaRemoteNowPlayingInfoAlbum"]);
                    if (album) entry[@"album"] = album;
                    id duration = number(info[@"kMRMediaRemoteNowPlayingInfoDuration"]);
                    if (duration) entry[@"duration"] = duration;
                    id elapsed = number(info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"]);
                    if (elapsed) entry[@"elapsedTime"] = elapsed;
                    id rate = number(info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"]);
                    if (rate) entry[@"playbackRate"] = rate;
                    id timestamp = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
                    if ([timestamp isKindOfClass:[NSDate class]]) entry[@"timestamp"] = @([(NSDate *)timestamp timeIntervalSince1970]);
                    NSData *artwork = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                    if ([artwork isKindOfClass:[NSData class]] && ![artwork isEqual:sentArtwork[bundle]]) {
                        sentArtwork[bundle] = artwork;
                        artworkThisTime[bundle] = [artwork base64EncodedStringWithOptions:0];
                    }
                }
                [entries addObject:entry];
            }

            // Only what changed is worth a line: compare without the artwork,
            // which is sent once per new cover.
            NSData *comparable = [NSJSONSerialization dataWithJSONObject:entries options:NSJSONWritingSortedKeys error:nil];
            if (artworkThisTime.count > 0 || ![comparable isEqual:lastSent]) {
                lastSent = comparable;
                for (NSMutableDictionary *entry in entries) {
                    NSString *art = artworkThisTime[entry[@"bundleIdentifier"]];
                    if (art) entry[@"artworkData"] = art;
                }
                emit(@{@"clients": entries});
            }
        }
        [NSThread sleepForTimeInterval:kInterval];
    }
}
