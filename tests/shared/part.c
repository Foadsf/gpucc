// Compiled many times with other values of PART, all together
#include "parts.h"
#define CAT_(a, b) a##b
#define CAT(a, b) CAT_(a, b)
int CAT(part_, PART)(int v) {
    struct outer o = {.fields.common.tgid = PART};
    memcpy(o.name, wide(PART), 8);
    return (int)registers(v, PART, 2) + member(&o, v) + (o.name[0] == (PART & 1 ? 't' : 0xe9)) + choose(PART) + in_section + renamed(PART);
}
