#ifndef KRE_PROC_UTIL_H
#define KRE_PROC_UTIL_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Validates a process-name field read from `size` kernel bytes (typically 33)
/// as printable ASCII with a NUL terminator and 1..max_len characters.
/// Returns the string length, or 0 when the field is empty, non-printable,
/// unterminated, or longer than max_len.
size_t kreproc_name_valid_length(const uint8_t *bytes, size_t size,
                                 size_t max_len);

/// Case-insensitive substring match over the process name and the textual
/// forms of pid, uid, gid, and kernel address (with or without 0x).
/// An empty/NULL search matches every process. Returns 1 on match, 0 otherwise.
int kreproc_matches_search(const char *name, uint32_t pid, uint32_t uid,
                           uint32_t gid, uint64_t kaddr, const char *search);

#ifdef __cplusplus
}
#endif

#endif /* KRE_PROC_UTIL_H */
