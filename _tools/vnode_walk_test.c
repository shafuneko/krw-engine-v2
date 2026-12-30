// Host-side unit test for the bounded vnode path walker (engine/vnode_walk.c).
// Build & run: clang -std=c11 -Wall -Wextra -Iengine engine/vnode_walk.c _tools/vnode_walk_test.c -o vnode_walk_test
#include "vnode_walk.h"

#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define NAME_BUF_SIZE 512
#define NAME_OFFSET 0xB8
#define PARENT_OFFSET 0xC0

typedef struct {
    uint64_t addr;
    uint64_t parentRaw;
    uint64_t namePtr;
    uint8_t nameBuf[NAME_BUF_SIZE];
    int failRead;
    int failName;
    int rawName;
} MockNode;

typedef struct {
    MockNode nodes[64];
    int count;
} Mock;

static int failures = 0;

static void check(const char *name, int condition) {
    if (condition) {
        printf("PASS %s\n", name);
    } else {
        printf("FAIL %s\n", name);
        failures++;
    }
}

static uint64_t mock_add(Mock *mock, const char *name, uint64_t parentRaw) {
    int index = mock->count++;
    MockNode *node = &mock->nodes[index];
    memset(node, 0, sizeof(*node));
    node->addr = 0x100000ULL + (uint64_t)index * 0x1000ULL;
    node->namePtr = 0x800000ULL + (uint64_t)index * 0x1000ULL;
    node->parentRaw = parentRaw;
    if (name) {
        size_t length = strlen(name);
        if (length >= NAME_BUF_SIZE) length = NAME_BUF_SIZE - 1;
        memcpy(node->nameBuf, name, length);
        node->nameBuf[length] = '\0';
    }
    return node->addr;
}

static int mock_read(void *ctx, uint64_t address, void *out, size_t size) {
    Mock *mock = ctx;
    for (int i = 0; i < mock->count; ++i) {
        MockNode *node = &mock->nodes[i];
        if (address == node->addr + NAME_OFFSET && size == 16) {
            if (node->failRead) return 0;
            uint64_t fields[2];
            fields[0] = node->rawName ? node->rawName : node->namePtr;
            fields[1] = node->parentRaw;
            memcpy(out, fields, sizeof(fields));
            return 1;
        }
        if (address == node->addr + PARENT_OFFSET && size == 8) {
            if (node->failRead) return 0;
            memcpy(out, &node->parentRaw, sizeof(node->parentRaw));
            return 1;
        }
        if (address == node->addr + NAME_OFFSET && size == 8) {
            if (node->failRead) return 0;
            uint64_t raw = node->rawName ? node->rawName : node->namePtr;
            memcpy(out, &raw, sizeof(raw));
            return 1;
        }
        if (address >= node->namePtr &&
            address < node->namePtr + NAME_BUF_SIZE) {
            if (node->failName) return 0;
            size_t offset = (size_t)(address - node->namePtr);
            if (offset + size > NAME_BUF_SIZE) return 0;
            memcpy(out, node->nameBuf + offset, size);
            return 1;
        }
    }
    return 0;
}

static int mock_resolve(void *ctx, uint64_t raw, uint64_t *resolved) {
    (void)ctx;
    if (raw == 0) {
        *resolved = 0;
        return 0;
    }
    // Return raw unchanged: deliberately allows unaligned/bogus values so the
    // walker's own alignment/read validation is exercised.
    *resolved = raw;
    return 1;
}

static const KREVnodeWalkOps kOps = {
    .context = NULL,
    .read_memory = mock_read,
    .resolve_pointer = mock_resolve,
};

static const KREVnodeWalkLimits kLimits = {
    .name_offset = NAME_OFFSET,
    .parent_offset = PARENT_OFFSET,
    .max_depth = 16,
    .max_name_bytes = 256,
    .max_path_bytes = 1024,
};

static size_t build(Mock *mock, uint64_t start, char *out, size_t cap) {
    KREVnodeWalkOps ops = kOps;
    ops.context = mock;
    return krevnode_build_path(start, &ops, &kLimits, out, cap);
}

int main(void) {
    char path[2048];

    // 1. Valid chain: root <- Game.app <- Game.
    {
        Mock mock = {0};
        uint64_t root = mock_add(&mock, "/", 0);
        uint64_t app = mock_add(&mock, "Game.app", root);
        uint64_t leaf = mock_add(&mock, "Game", app);
        size_t len = build(&mock, leaf, path, sizeof(path));
        check("valid chain", len == strlen("/Game.app/Game") &&
              strcmp(path, "/Game.app/Game") == 0);
    }

    // 2. Two-node parent cycle must fail closed.
    {
        Mock mock = {0};
        uint64_t first = mock_add(&mock, "A", 0);
        uint64_t second = mock_add(&mock, "B", first);
        mock.nodes[0].parentRaw = second;
        check("parent cycle rejected", build(&mock, second, path, sizeof(path)) == 0);
    }

    // 3. Self-parent root is accepted as a root sentinel.
    {
        Mock mock = {0};
        uint64_t root = mock_add(&mock, "/", 0);
        mock.nodes[0].parentRaw = root;
        uint64_t child = mock_add(&mock, "SpringBoard", root);
        size_t len = build(&mock, child, path, sizeof(path));
        check("self-parent root", len == strlen("/SpringBoard") &&
              strcmp(path, "/SpringBoard") == 0);
    }

    // 4. Depth limit: 17 named components rejected, 16 accepted.
    {
        Mock mock = {0};
        uint64_t parent = mock_add(&mock, "/", 0);
        for (int i = 0; i < 17; ++i) {
            char name[32];
            snprintf(name, sizeof(name), "n%02d", i);
            parent = mock_add(&mock, name, parent);
        }
        check("depth 17 rejected", build(&mock, parent, path, sizeof(path)) == 0);
    }
    {
        Mock mock = {0};
        uint64_t parent = mock_add(&mock, "/", 0);
        for (int i = 0; i < 16; ++i) {
            char name[32];
            snprintf(name, sizeof(name), "n%02d", i);
            parent = mock_add(&mock, name, parent);
        }
        size_t len = build(&mock, parent, path, sizeof(path));
        check("depth 16 accepted", len > 0 && len <= 1024 &&
              path[0] == '/');
    }

    // 5. Huge cumulative path > 1024 bytes is rejected.
    {
        Mock mock = {0};
        uint64_t parent = mock_add(&mock, "/", 0);
        char huge[256];
        memset(huge, 'A', 255);
        huge[255] = '\0';
        for (int i = 0; i < 5; ++i) parent = mock_add(&mock, huge, parent);
        check("oversized path rejected", build(&mock, parent, path, sizeof(path)) == 0);
    }

    // 6. Exactly 1024-byte path is accepted (4 * 255 + 4 slashes).
    {
        Mock mock = {0};
        uint64_t parent = mock_add(&mock, "/", 0);
        char huge[256];
        memset(huge, 'B', 255);
        huge[255] = '\0';
        for (int i = 0; i < 4; ++i) parent = mock_add(&mock, huge, parent);
        size_t len = build(&mock, parent, path, sizeof(path));
        check("path boundary 1024 accepted", len == 1024 && strlen(path) == 1024);
        check("small output buffer rejected",
              build(&mock, parent, path, 512) == 0);
    }

    // 7. Name without NUL in the bounded window is rejected.
    {
        Mock mock = {0};
        uint64_t root = mock_add(&mock, "/", 0);
        uint64_t leaf = mock_add(&mock, "", root);
        memset(mock.nodes[1].nameBuf, 'A', NAME_BUF_SIZE);
        check("unterminated name rejected", build(&mock, leaf, path, sizeof(path)) == 0);
    }

    // 8. Invalid pointers and read failures fail closed.
    {
        Mock mock = {0};
        uint64_t root = mock_add(&mock, "/", 0);
        uint64_t leaf = mock_add(&mock, "Game", root);
        mock.nodes[1].rawName = 0x1234;
        check("invalid name pointer rejected", build(&mock, leaf, path, sizeof(path)) == 0);
        mock.nodes[1].rawName = 0;
        mock.nodes[1].parentRaw = 0x1238;
        check("invalid parent pointer rejected", build(&mock, leaf, path, sizeof(path)) == 0);
        mock.nodes[1].parentRaw = root | 1ULL;
        check("unaligned parent pointer rejected", build(&mock, leaf, path, sizeof(path)) == 0);
        mock.nodes[1].parentRaw = root;
        mock.nodes[1].failRead = 1;
        check("vnode read failure rejected", build(&mock, leaf, path, sizeof(path)) == 0);
        mock.nodes[1].failRead = 0;
        mock.nodes[1].failName = 1;
        check("name read failure rejected", build(&mock, leaf, path, sizeof(path)) == 0);
        check("zero start pointer rejected", build(&mock, 0, path, sizeof(path)) == 0);
        check("unaligned start pointer rejected",
              build(&mock, leaf | 1ULL, path, sizeof(path)) == 0);
    }

    // 9. Slash / dot components rejected.
    {
        Mock mock = {0};
        uint64_t root = mock_add(&mock, "/", 0);
        uint64_t bad = mock_add(&mock, "Bad/Name", root);
        check("slash in component rejected", build(&mock, bad, path, sizeof(path)) == 0);
        uint64_t dotdot = mock_add(&mock, "..", root);
        check("dot-dot component rejected", build(&mock, dotdot, path, sizeof(path)) == 0);
        uint64_t dot = mock_add(&mock, ".", root);
        check("dot component rejected", build(&mock, dot, path, sizeof(path)) == 0);
    }

    // 10. Root-only start yields no path (not a useful process path).
    {
        Mock mock = {0};
        uint64_t root = mock_add(&mock, "/", 0);
        check("root-only rejected", build(&mock, root, path, sizeof(path)) == 0);
    }

    printf("vnode_walk_test: %s (%d failure(s))\n",
           failures == 0 ? "ALL PASS" : "FAILED", failures);
    return failures == 0 ? 0 : 1;
}
