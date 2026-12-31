#import "kre_kernel_backend.h"

NS_ASSUME_NONNULL_BEGIN

/// Backend A: the existing v3-clean Terminus KRW session
/// (`sources/krw` + `engine/demo_target.m`). This is the backend linked into
/// the standalone KRWEngine app; the engine core talks to it only through
/// `KREKernelBackend`.
FOUNDATION_EXPORT KREKernelBackend *KREBackendTerminusShared(void);
FOUNDATION_EXPORT void KREBackendTerminusInstall(void);

/// YES when a Terminus session is open *and* the live demo_target layout is
/// resolved (the same condition as the app's `KREExploitReady()`).
FOUNDATION_EXPORT BOOL KREBackendTerminusExploitReady(void);

NS_ASSUME_NONNULL_END
