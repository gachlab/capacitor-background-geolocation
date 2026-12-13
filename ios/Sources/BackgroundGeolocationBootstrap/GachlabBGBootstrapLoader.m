// SPDX-License-Identifier: MIT
// Copyright (c) 2026 gachlab

#import "GachlabBGBootstrapLoader.h"
#import <UIKit/UIKit.h>

@implementation GachlabBGBootstrapLoader

// Swift has no `+load`, and the host app's delegate is not ours to touch, so
// this is the one place a plugin can be sure to run on a launch that never
// builds the Capacitor bridge. `+load` only subscribes: the real work waits for
// the launch notification, when UIKit and the app delegate are in place.
//
// The Swift side is reached by its runtime name rather than imported, so this
// target needs no dependency on the Swift one. A test pins that name.
+ (void)load {
    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidFinishLaunchingNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
        Class bootstrap = NSClassFromString(@"GachlabBGBootstrap");
        SEL start = NSSelectorFromString(@"start");
        if ([bootstrap respondsToSelector:start]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            [bootstrap performSelector:start];
#pragma clang diagnostic pop
        } else {
            NSLog(@"[BackgroundGeolocation] GachlabBGBootstrap not linked; native start-up skipped");
        }
    }];
}

@end
