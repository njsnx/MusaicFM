#import <Foundation/Foundation.h>
#import "Preferences.h"
int main(void) {
    @autoreleasepool {
        Preferences *p = Preferences.preferences;
        printf("process=%s\nhost=%d\nshared_snapshot=%d\nrows=%ld\nmode=%lu\nartwork_count=%lu\ncredentials_present=%d\n",
            NSProcessInfo.processInfo.processName.UTF8String, Preferences.isScreenSaverHost, p.usesSharedSnapshot,
            (long)p.rows, (unsigned long)p.mode, (unsigned long)p.artworks.count,
            p.spotifyToken.length > 0 || p.spotifyRefresh.length > 0);
        return p.usesSharedSnapshot && p.rows == 4 && p.mode == 2 && p.artworks.count == 96 && !p.spotifyToken.length ? 0 : 1;
    }
}
