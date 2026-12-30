#include "proc_util.h"

#include <stdio.h>
#include <string.h>

static int kreproc_ascii_lower(int c) {
    if (c >= 'A' && c <= 'Z') return c - 'A' + 'a';
    return c;
}

static int kreproc_contains_ci(const char *haystack, const char *needle) {
    if (!haystack || !needle) return 0;
    size_t needle_len = strlen(needle);
    if (needle_len == 0) return 1;
    size_t hay_len = strlen(haystack);
    if (needle_len > hay_len) return 0;
    for (size_t i = 0; i + needle_len <= hay_len; ++i) {
        size_t j = 0;
        while (j < needle_len &&
               kreproc_ascii_lower((unsigned char)haystack[i + j]) ==
                   kreproc_ascii_lower((unsigned char)needle[j])) {
            ++j;
        }
        if (j == needle_len) return 1;
    }
    return 0;
}

size_t kreproc_name_valid_length(const uint8_t *bytes, size_t size,
                                 size_t max_len) {
    if (!bytes || size == 0 || max_len == 0) return 0;
    // Empty or non-printable leading byte: invalid, callers fall back to the
    // alternate name field (p_name vs p_comm).
    if (bytes[0] < 0x20 || bytes[0] > 0x7e) return 0;
    size_t len = 0;
    while (len < size && bytes[len] != 0) {
        if (bytes[len] < 0x20 || bytes[len] > 0x7e) return 0;
        ++len;
    }
    if (len == 0 || len > max_len) return 0;
    if (len == size) return 0;  // No NUL terminator inside the read window.
    return len;
}

int kreproc_matches_search(const char *name, uint32_t pid, uint32_t uid,
                           uint32_t gid, uint64_t kaddr, const char *search) {
    if (!search || !*search) return 1;
    if (kreproc_contains_ci(name ? name : "", search)) return 1;

    char number[32];
    snprintf(number, sizeof(number), "%u", pid);
    if (kreproc_contains_ci(number, search)) return 1;
    snprintf(number, sizeof(number), "%u", uid);
    if (kreproc_contains_ci(number, search)) return 1;
    snprintf(number, sizeof(number), "%u", gid);
    if (kreproc_contains_ci(number, search)) return 1;

    snprintf(number, sizeof(number), "0x%llx", (unsigned long long)kaddr);
    if (kreproc_contains_ci(number, search)) return 1;
    if (kreproc_contains_ci(number + 2, search)) return 1;
    snprintf(number, sizeof(number), "%llx", (unsigned long long)kaddr);
    if (kreproc_contains_ci(number, search)) return 1;
    return 0;
}
