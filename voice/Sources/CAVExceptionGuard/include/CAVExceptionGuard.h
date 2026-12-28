#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Calls -[AVAudioPlayerNode play] inside an Objective-C @try/@catch.
///
/// AVAudioPlayerNode can raise "player did not see an IO cycle" as an
/// Objective-C exception — most often after the host AVAudioEngine has been
/// paused and restarted several times. Swift cannot catch NSException, so an
/// uncaught throw terminates the whole helper process (which Trout sees as the
/// socket closing with EOF). This shim turns that throw into a return value.
///
/// @param player The node to start.
/// @param outReason If non-NULL, receives a malloc'd C string describing the
///        exception reason on failure; the caller must free() it.
/// @return 1 if play() succeeded, 0 if an exception was caught.
int trout_player_play_safely(AVAudioPlayerNode *player, char *_Nullable *outReason);

NS_ASSUME_NONNULL_END