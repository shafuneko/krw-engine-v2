#ifndef KRE_VNODE_WALK_H
#define KRE_VNODE_WALK_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define KREVNODE_HARD_MAX_DEPTH 32
#define KREVNODE_HARD_MAX_NAME_BYTES 256
#define KREVNODE_HARD_MAX_PATH_BYTES 1024

typedef struct {
    void *context;
    /// Reads `size` bytes at mapped kernel/aperture address. Returns 1 on
    /// success, 0 on failure.
    int (*read_memory)(void *context, uint64_t address, void *out, size_t size);
    /// Resolves a raw (possibly PAC-signed/tagged/aperture) pointer into a
    /// readable address. Returns 1 and writes *resolved on success.
    int (*resolve_pointer)(void *context, uint64_t raw, uint64_t *resolved);
} KREVnodeWalkOps;

typedef struct {
    uint32_t name_offset;
    uint32_t parent_offset;
    uint32_t max_depth;       ///< max named path components (clamped 1..32)
    uint32_t max_name_bytes;  ///< max name bytes including NUL (clamped 2..256)
    uint32_t max_path_bytes;  ///< max full path bytes excluding NUL (clamped 2..1024)
} KREVnodeWalkLimits;

/// Builds an absolute path from a proc.p_textvp raw pointer by walking
/// vnode.v_parent -> vnode.v_name. Defensive: visited-set cycle detection,
/// max depth/name/path limits, 8-byte alignment checks, bounded NUL-terminated
/// string reads, and fail-closed behavior (returns 0) on any invalid pointer,
/// read failure, cycle, missing terminator, '/' in a component, or overflow.
///
/// On success writes a NUL-terminated path to `out` and returns its length.
/// Returns 0 on failure (out receives an empty string when out_capacity > 0).
size_t krevnode_build_path(uint64_t textvp_raw,
                           const KREVnodeWalkOps *ops,
                           const KREVnodeWalkLimits *limits,
                           char *out, size_t out_capacity);

#ifdef __cplusplus
}
#endif

#endif /* KRE_VNODE_WALK_H */
