// Minimal jinsb terminus krw.h mock for the host-side engine test.
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, KRWStatus) {
    KRWStatusOK = 0,
    KRWStatusNotReady = -1,
    KRWStatusInvalidArgument = -2,
    KRWStatusOutOfRange = -3,
    KRWStatusPrimitiveFailed = -4,
};

typedef struct {
    uint64_t kernelSlide;
    uint64_t kernelBase;
} KRWInfo;

int krw_kreadbuf(uint64_t kaddr, void *output, size_t size);
int krw_kwritebuf(uint64_t kaddr, const void *input, size_t size);
BOOL krw_is_ready(void);
KRWInfo krw_info(void);
NSString *krw_last_error(void);
