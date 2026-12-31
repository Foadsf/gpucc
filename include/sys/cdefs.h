// glibc removes __attribute__ for compilers that do not define __GNUC__, and with it packed, aligned, constructor and
// all others from the program. gpucc knows them.
#include_next <sys/cdefs.h>
#undef __attribute__
