#ifndef HARBOR_VISIBILITY_H
#define HARBOR_VISIBILITY_H

#include "apr_pools.h"
#include <string.h>
#include <unistd.h>
#include <sys/attr.h>
#include <sys/stat.h>

/* Strip only this browser option, leaving Apache's original sorting and
 * wildcard parser intact. Apache accepts both & and ; between arguments. */
static const char *harbor_index_args(apr_pool_t *pool, const char *query, int *show_hidden)
{
    if (!query || !strstr(query, "showHidden=")) return query;
    char *remaining = apr_palloc(pool, strlen(query) + 1);
    char *write = remaining;
    int found = 0;
    while (*query) {
        size_t length = strcspn(query, "&;");
        const char key[] = "showHidden=";
        if (length >= sizeof(key) - 1 && !memcmp(query, key, sizeof(key) - 1)) {
            if (!found) {
                *show_hidden = length == sizeof(key) && query[sizeof(key) - 1] == '1';
                found = 1;
            }
        } else if (length) {
            if (write != remaining) *write++ = '&';
            memcpy(write, query, length);
            write += length;
        }
        query += length;
        if (*query) ++query;
    }
    *write = '\0';
    return remaining;
}

static int harbor_file_is_hidden(const char *name, const char *path)
{
    if (name[0] == '.') return 1;

    /* Finder's invisible bit is bit 14 of the big-endian 16-bit flags at
     * offset 8 in FinderInfo. getattrlist reads it and st_flags together. */
    struct attrlist wanted = { .bitmapcount = ATTR_BIT_MAP_COUNT,
                               .commonattr = ATTR_CMN_FNDRINFO | ATTR_CMN_FLAGS };
    struct {
        uint32_t size;
        unsigned char finder_info[32];
        uint32_t flags;
    } attrs = {0};
    if (getattrlist(path, &wanted, &attrs, sizeof(attrs), FSOPT_NOFOLLOW) == 0 &&
        attrs.size == sizeof(attrs)) {
        return (attrs.flags & UF_HIDDEN) != 0 || (attrs.finder_info[8] & 0x40) != 0;
    }

    /* A remote filesystem may not implement FinderInfo. Its BSD flags can
     * still identify hidden items; omit entries that vanished during listing. */
    struct stat info;
    return lstat(path, &info) != 0 || (info.st_flags & UF_HIDDEN) != 0;
}
#endif
