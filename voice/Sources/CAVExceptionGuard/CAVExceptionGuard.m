#import "CAVExceptionGuard.h"

int trout_player_play_safely(AVAudioPlayerNode *player, char **outReason) {
    if (outReason != NULL) {
        *outReason = NULL;
    }
    @try {
        [player play];
        return 1;
    } @catch (NSException *exception) {
        if (outReason != NULL && exception.reason != NULL) {
            *outReason = strdup(exception.reason.UTF8String);
        }
        return 0;
    }
}