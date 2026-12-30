#include "vnode_walk.h"

#include <string.h>

static uint32_t krevnode_clamp(uint32_t value, uint32_t minimum,
                               uint32_t maximum) {
    if (value < minimum) return minimum;
    if (value > maximum) return maximum;
    return value;
}

static int krevnode_read_cstring(const KREVnodeWalkOps *ops, uint64_t raw,
                                 uint32_t max_bytes, char *out, size_t *len_out) {
    if (!out || max_bytes < 2 || max_bytes > KREVNODE_HARD_MAX_NAME_BYTES) {
        return 0;
    }
    uint64_t resolved = 0;
    if (!ops->resolve_pointer(ops->context, raw, &resolved) || resolved == 0) {
        return 0;
    }
    uint8_t chunk[16];
    size_t done = 0;
    while (done < max_bytes) {
        size_t want = max_bytes - done;
        if (want > sizeof(chunk)) want = sizeof(chunk);
        if (want == 0) break;
        if (!ops->read_memory(ops->context, resolved + done, chunk, want)) {
            return 0;
        }
        for (size_t i = 0; i < want; ++i) {
            uint8_t byte = chunk[i];
            if (byte == 0) {
                size_t length = done + i;
                if (length == 0) return 0;
                out[length] = '\0';
                *len_out = length;
                return 1;
            }
            if (byte == '/') return 0;
            out[done + i] = (char)byte;
        }
        done += want;
    }
    out[max_bytes - 1] = '\0';
    return 0;
}

size_t krevnode_build_path(uint64_t textvp_raw, const KREVnodeWalkOps *ops,
                           const KREVnodeWalkLimits *limits, char *out,
                           size_t out_capacity) {
    if (!out || out_capacity == 0) return 0;
    out[0] = '\0';
    if (!ops || !ops->read_memory || !ops->resolve_pointer || !limits) return 0;
    if (limits->name_offset == 0 && limits->parent_offset == 0) return 0;
    if (limits->name_offset > 0x1000 || limits->parent_offset > 0x1000) return 0;

    uint32_t max_depth = krevnode_clamp(limits->max_depth, 1,
                                        KREVNODE_HARD_MAX_DEPTH);
    uint32_t max_name = krevnode_clamp(limits->max_name_bytes, 2,
                                       KREVNODE_HARD_MAX_NAME_BYTES);
    uint32_t max_path = krevnode_clamp(limits->max_path_bytes, 2,
                                       KREVNODE_HARD_MAX_PATH_BYTES);
    size_t effective_path_cap = max_path;
    if (out_capacity - 1 < effective_path_cap) {
        effective_path_cap = out_capacity - 1;
    }
    if (effective_path_cap < 1) return 0;

    uint64_t vnode = 0;
    if (!ops->resolve_pointer(ops->context, textvp_raw, &vnode) || vnode == 0) {
        return 0;
    }

    uint64_t visited[KREVNODE_HARD_MAX_DEPTH + 1];
    uint32_t visited_count = 0;
    char components[KREVNODE_HARD_MAX_DEPTH][KREVNODE_HARD_MAX_NAME_BYTES];
    uint32_t component_lengths[KREVNODE_HARD_MAX_DEPTH];
    uint32_t component_count = 0;
    size_t total_bytes = 1;  // leading '/'
    int reached_root = 0;

    // Allow max_depth named components plus one final iteration to observe
    // the root vnode whose parent is NULL/self.
    for (uint32_t depth = 0; depth <= max_depth; ++depth) {
        if (vnode == 0 || (vnode & 7ULL) != 0) return 0;
        for (uint32_t i = 0; i < visited_count; ++i) {
            if (visited[i] == vnode) return 0;
        }
        if (visited_count >= KREVNODE_HARD_MAX_DEPTH + 1) return 0;
        visited[visited_count++] = vnode;

        uint64_t raw_name = 0, raw_parent = 0;
        if (limits->parent_offset == limits->name_offset + 8) {
            uint64_t fields[2] = {0, 0};
            if (!ops->read_memory(ops->context,
                                  vnode + (uint64_t)limits->name_offset,
                                  fields, sizeof(fields))) {
                return 0;
            }
            raw_name = fields[0];
            raw_parent = fields[1];
        } else {
            if (!ops->read_memory(ops->context,
                                  vnode + (uint64_t)limits->name_offset,
                                  &raw_name, sizeof(raw_name))) {
                return 0;
            }
            if (!ops->read_memory(ops->context,
                                  vnode + (uint64_t)limits->parent_offset,
                                  &raw_parent, sizeof(raw_parent))) {
                return 0;
            }
        }

        if (raw_parent == 0) {
            reached_root = 1;
            break;
        }
        uint64_t parent = 0;
        if (!ops->resolve_pointer(ops->context, raw_parent, &parent) ||
            parent == 0 || (parent & 7ULL) != 0) {
            return 0;
        }
        if (parent == vnode) {
            reached_root = 1;
            break;
        }

        if (component_count >= max_depth) return 0;
        char name[KREVNODE_HARD_MAX_NAME_BYTES];
        size_t name_len = 0;
        if (!krevnode_read_cstring(ops, raw_name, max_name, name, &name_len) ||
            name_len == 0 || name_len > max_name - 1) {
            return 0;
        }
        if (name_len > (size_t)max_path) return 0;
        // Reject "." and ".." components to avoid ambiguous paths.
        if ((name_len == 1 && name[0] == '.') ||
            (name_len == 2 && name[0] == '.' && name[1] == '.')) {
            return 0;
        }
        if (total_bytes + name_len + 1 > effective_path_cap + 1) {
            return 0;
        }
        memcpy(components[component_count], name, name_len + 1);
        component_lengths[component_count] = (uint32_t)name_len;
        component_count++;
        total_bytes += name_len + 1;
        vnode = parent;
    }

    if (!reached_root || component_count == 0) return 0;
    size_t path_length = total_bytes - 1;  // drop the trailing separator
    if (path_length == 0 || path_length > effective_path_cap ||
        path_length + 1 > out_capacity) {
        return 0;
    }
    size_t position = 0;
    out[position++] = '/';
    for (int index = (int)component_count - 1; index >= 0; --index) {
        size_t length = component_lengths[index];
        memcpy(out + position, components[index], length);
        position += length;
        if (index > 0) out[position++] = '/';
    }
    out[position] = '\0';
    return position;
}
