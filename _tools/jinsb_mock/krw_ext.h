// Minimal jinsb krw_ext.h mock for the host-side engine test. Includes the two
// accessors PORTING.md asks jinsb to add.
#import <Foundation/Foundation.h>
#import "krw.h"

typedef struct {
    uint64_t allproc;
    uint32_t procPidOffset;
    uint32_t procROOffset;
    uint32_t procROCredOffset;
    uint32_t credLabelOffset;
    uint32_t labelSandboxOffset;
} KRWProcessLayout;

BOOL krw_process_layout(KRWProcessLayout *layout);
NSString *krw_ext_last_error(void);
int krw_kzero64(uint64_t kaddr);
BOOL krw_ext_socket_carrier(void);
BOOL krw_ext_bulk_useful(void);
BOOL krw_ext_clean_exact_write(void);

// Additions required by engine/kre_backend_jinsb.m (see PORTING.md).
int krw_pid_hash_descriptor(uint64_t *address);
int krw_physical_aperture_globals(uint64_t *countPointerAddress,
                                  uint64_t *tablePointerAddress);
