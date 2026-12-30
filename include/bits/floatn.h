#ifndef _BITS_FLOATN_H
#define _BITS_FLOATN_H

/* Takes the place of the C library's header, which says for GNU C that there is a type _Float128. */
#define __HAVE_FLOAT128 0
#define __HAVE_DISTINCT_FLOAT128 0
#define __HAVE_FLOAT64X 1
#define __HAVE_FLOAT64X_LONG_DOUBLE 1
#include <bits/floatn-common.h>

#endif
