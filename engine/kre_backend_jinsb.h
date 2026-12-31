#import "kre_kernel_backend.h"

NS_ASSUME_NONNULL_BEGIN

/// Backend B: adapter from the portable engine to the `shafuneko/jinsb`
/// Kernel / terminus KRW layer. This file compiles to a no-op stub in the
/// v3-clean app (no jinsb `Kernel.h` on the include path) and to the real
/// adapter when dropped into the jinsb fork (or host tests with
/// `KRE_JINSB_PORT` + mock headers).
///
/// Required jinsb additions are listed in PORTING.md; the adapter calls:
///   - existing krw_kreadbuf/kwritebuf/is_ready/info/last_error
///   - existing krw_process_layout / fc_proc / krw_ext_socket_carrier
///   - added krw_pid_hash_descriptor / krw_physical_aperture_globals
FOUNDATION_EXPORT BOOL KREBackendJinsbAvailable(void);
FOUNDATION_EXPORT KREKernelBackend * _Nullable KREBackendJinsbShared(void);
FOUNDATION_EXPORT void KREBackendJinsbInstall(void);

/// Drops the cached jinsb layout offsets. Call before/after jinsb's
/// `kernel_run` opens or closes a kernel session.
FOUNDATION_EXPORT void KREBackendJinsbResetLayout(void);

NS_ASSUME_NONNULL_END
