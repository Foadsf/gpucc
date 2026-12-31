// type_info of the types that every C++ program shares: T, T* and const T* for each built-in T. gpucc's linker compiles
// this file when a program needs them and no library has them (libstdc++ does).
typedef struct { const void *const *kind; const char *name; } Type;
typedef struct { const void *const *kind; const char *name; long flags; const void *to; } Pointer;

extern const void *const _ZTVN10__cxxabiv123__fundamental_type_infoE[], *const _ZTVN10__cxxabiv119__pointer_type_infoE[];

#define T(n) \
    __attribute__((weak)) const char _ZTS##n[] = #n, _ZTSP##n[] = "P" #n, _ZTSPK##n[] = "PK" #n; \
    __attribute__((weak)) const Type _ZTI##n = { &_ZTVN10__cxxabiv123__fundamental_type_infoE[2], _ZTS##n }; \
    __attribute__((weak)) const Pointer _ZTIP##n = { &_ZTVN10__cxxabiv119__pointer_type_infoE[2], _ZTSP##n, 0, &_ZTI##n }; \
    __attribute__((weak)) const Pointer _ZTIPK##n = { &_ZTVN10__cxxabiv119__pointer_type_infoE[2], _ZTSPK##n, 1, &_ZTI##n };
T(v) T(b) T(c) T(a) T(h) T(s) T(t) T(i) T(j) T(l) T(m) T(x) T(y) T(n) T(o) T(f) T(d) T(e) T(g) T(w) T(Ds) T(Di) T(Du) T(Dn)
