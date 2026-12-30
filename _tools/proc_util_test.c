// Host-side unit test for process name validation and search filtering.
// Build & run: clang -std=c11 -Wall -Wextra -Iengine engine/proc_util.c _tools/proc_util_test.c -o proc_util_test
#include "proc_util.h"

#include <stdio.h>
#include <string.h>

static int failures = 0;

static void check(const char *name, int condition) {
    if (condition) {
        printf("PASS %s\n", name);
    } else {
        printf("FAIL %s\n", name);
        failures++;
    }
}

int main(void) {
    uint8_t field[33];
    memset(field, 0, sizeof(field));

    // p_comm-style short field (max 16 chars).
    memcpy(field, "KRWEngine", 10);
    check("valid p_comm length", kreproc_name_valid_length(field, 33, 16) == 9);

    // p_name-style longer field (max 32 chars).
    memset(field, 0, sizeof(field));
    memcpy(field, "LongGameProcessName", 20);
    check("valid p_name length", kreproc_name_valid_length(field, 33, 32) == 19);
    check("p_name rejected by 16-byte comm limit",
          kreproc_name_valid_length(field, 33, 16) == 0);

    // Empty leading byte -> invalid (fallback path in engine_process).
    memset(field, 0, sizeof(field));
    check("empty name rejected", kreproc_name_valid_length(field, 33, 32) == 0);

    // Non-printable leading byte -> invalid.
    field[0] = 0x01;
    field[1] = 'a';
    field[2] = 0;
    check("non-printable leading byte rejected",
          kreproc_name_valid_length(field, 33, 32) == 0);

    // Non-printable embedded byte -> invalid.
    memset(field, 0, sizeof(field));
    memcpy(field, "ab\x7f" "cd", 6);
    check("non-printable embedded byte rejected",
          kreproc_name_valid_length(field, 33, 32) == 0);

    // Unterminated 32-byte name with no NUL in window -> invalid.
    memset(field, 'A', sizeof(field));
    check("unterminated 33-byte name rejected",
          kreproc_name_valid_length(field, 33, 32) == 0);

    // Exactly 32 printable chars + NUL at index 32 -> valid.
    memset(field, 'A', 32);
    field[32] = 0;
    check("32-char p_name accepted",
          kreproc_name_valid_length(field, 33, 32) == 32);

    // 16-char p_comm + NUL immediately followed by adjacent p_name bytes is
    // still read correctly because validation stops at the first NUL.
    memset(field, 0, sizeof(field));
    memcpy(field, "0123456789abcdef", 16);
    field[16] = 0;
    memcpy(field + 17, "LongGameName", 12);
    check("16-char p_comm with adjacent p_name bytes",
          kreproc_name_valid_length(field, 33, 16) == 16);

    // Search matching: name, pid, uid, gid, kaddr, case-insensitive.
    check("empty search matches", kreproc_matches_search("SpringBoard", 54, 501, 501, 0xfffffe000b868940ULL, ""));
    check("name substring", kreproc_matches_search("SpringBoard", 54, 501, 501, 0x1234, "spring"));
    check("pid match", kreproc_matches_search("SpringBoard", 54, 501, 501, 0x1234, "54"));
    check("uid match", kreproc_matches_search("SpringBoard", 54, 501, 501, 0x1234, "501"));
    check("gid match", kreproc_matches_search("SpringBoard", 54, 501, 601, 0x1234, "601"));
    check("kaddr hex with 0x", kreproc_matches_search("SpringBoard", 54, 501, 501, 0xfffffe000b868940ULL, "0xfffffe000b86"));
    check("kaddr hex without 0x", kreproc_matches_search("SpringBoard", 54, 501, 501, 0xfffffe000b868940ULL, "fffffe000b86"));
    check("no match", !kreproc_matches_search("SpringBoard", 54, 501, 501, 0x1234, "zzz"));

    printf("proc_util_test: %s (%d failure(s))\n",
           failures == 0 ? "ALL PASS" : "FAILED", failures);
    return failures == 0 ? 0 : 1;
}
