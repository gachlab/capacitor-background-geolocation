// SPDX-License-Identifier: MIT
// Copyright (c) 2026 gachlab

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs the plugin's native start-up on every app launch, with no code in the
/// host app. See `BGBootstrap` (Swift) for why.
@interface GachlabBGBootstrapLoader : NSObject
@end

NS_ASSUME_NONNULL_END
