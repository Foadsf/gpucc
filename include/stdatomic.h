#ifndef _GPUCC_STDATOMIC_H
#define _GPUCC_STDATOMIC_H

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

typedef enum {
    memory_order_relaxed = 0,
    memory_order_consume = 1,
    memory_order_acquire = 2,
    memory_order_release = 3,
    memory_order_acq_rel = 4,
    memory_order_seq_cst = 5
} memory_order;

typedef _Atomic _Bool                  atomic_bool;
typedef _Atomic char                   atomic_char;
typedef _Atomic signed char            atomic_schar;
typedef _Atomic unsigned char          atomic_uchar;
typedef _Atomic short                  atomic_short;
typedef _Atomic unsigned short         atomic_ushort;
typedef _Atomic int                    atomic_int;
typedef _Atomic unsigned int           atomic_uint;
typedef _Atomic long                   atomic_long;
typedef _Atomic unsigned long          atomic_ulong;
typedef _Atomic long long              atomic_llong;
typedef _Atomic unsigned long long     atomic_ullong;
typedef _Atomic size_t                 atomic_size_t;
typedef _Atomic ptrdiff_t              atomic_ptrdiff_t;
typedef _Atomic intptr_t               atomic_intptr_t;
typedef _Atomic uintptr_t              atomic_uintptr_t;
typedef _Atomic int_least32_t          atomic_int_least32_t;
typedef _Atomic uint_least32_t         atomic_uint_least32_t;
typedef _Atomic int_least64_t          atomic_int_least64_t;
typedef _Atomic uint_least64_t         atomic_uint_least64_t;
typedef _Atomic int_fast32_t           atomic_int_fast32_t;
typedef _Atomic uint_fast32_t          atomic_uint_fast32_t;
typedef _Atomic int_fast64_t           atomic_int_fast64_t;
typedef _Atomic uint_fast64_t          atomic_uint_fast64_t;
typedef _Atomic intmax_t               atomic_intmax_t;
typedef _Atomic uintmax_t              atomic_uintmax_t;

typedef struct { unsigned char __flag; } atomic_flag;
#define ATOMIC_FLAG_INIT { 0 }
#define ATOMIC_VAR_INIT(val) (val)
#define atomic_init(obj, val) __gpucc_atomic(6, (obj), (val), 0)
#define kill_dependency(y) (y)

#define ATOMIC_BOOL_LOCK_FREE 2
#define ATOMIC_CHAR_LOCK_FREE 2
#define ATOMIC_CHAR16_T_LOCK_FREE 2
#define ATOMIC_CHAR32_T_LOCK_FREE 2
#define ATOMIC_WCHAR_T_LOCK_FREE 2
#define ATOMIC_SHORT_LOCK_FREE 2
#define ATOMIC_INT_LOCK_FREE 2
#define ATOMIC_LONG_LOCK_FREE 2
#define ATOMIC_LLONG_LOCK_FREE 2
#define ATOMIC_POINTER_LOCK_FREE 2
#define atomic_is_lock_free(obj) (sizeof(*(obj)) <= 8)

/* The operations are built into the compiler, see gen_atomic_op in src/gpu_func_codegen.cuh. All of them have at least
   the memory order that was asked for. */
#define atomic_load_explicit(obj, order) __gpucc_atomic(0, (obj))
#define atomic_load(obj) __gpucc_atomic(0, (obj))
#define atomic_store_explicit(obj, val, order) __gpucc_atomic(6, (obj), (val), (order))
#define atomic_store(obj, val) __gpucc_atomic(6, (obj), (val), 5)
#define atomic_exchange_explicit(obj, val, order) __gpucc_atomic(1, (obj), (val))
#define atomic_exchange(obj, val) __gpucc_atomic(1, (obj), (val))

#define atomic_compare_exchange_strong_explicit(obj, exp, des, s, f) __gpucc_atomic(3, (obj), (exp), (des))
#define atomic_compare_exchange_strong(obj, exp, des) __gpucc_atomic(3, (obj), (exp), (des))
#define atomic_compare_exchange_weak_explicit(obj, exp, des, s, f) __gpucc_atomic(3, (obj), (exp), (des))
#define atomic_compare_exchange_weak(obj, exp, des) __gpucc_atomic(3, (obj), (exp), (des))

#define atomic_fetch_add_explicit(obj, arg, order) __gpucc_atomic(22, (obj), (arg))
#define atomic_fetch_add(obj, arg) __gpucc_atomic(22, (obj), (arg))
#define atomic_fetch_sub_explicit(obj, arg, order) __gpucc_atomic(24, (obj), (arg))
#define atomic_fetch_sub(obj, arg) __gpucc_atomic(24, (obj), (arg))
#define atomic_fetch_and_explicit(obj, arg, order) __gpucc_atomic(26, (obj), (arg))
#define atomic_fetch_and(obj, arg) __gpucc_atomic(26, (obj), (arg))
#define atomic_fetch_or_explicit(obj, arg, order) __gpucc_atomic(28, (obj), (arg))
#define atomic_fetch_or(obj, arg) __gpucc_atomic(28, (obj), (arg))
#define atomic_fetch_xor_explicit(obj, arg, order) __gpucc_atomic(30, (obj), (arg))
#define atomic_fetch_xor(obj, arg) __gpucc_atomic(30, (obj), (arg))

#define atomic_thread_fence(order) __gpucc_atomic(2)
#define atomic_signal_fence(order) ((void)0)
#define atomic_flag_test_and_set_explicit(obj, order) ((_Bool)__gpucc_atomic(1, &(obj)->__flag, 1))
#define atomic_flag_test_and_set(obj) ((_Bool)__gpucc_atomic(1, &(obj)->__flag, 1))
#define atomic_flag_clear_explicit(obj, order) __gpucc_atomic(6, &(obj)->__flag, 0, (order))
#define atomic_flag_clear(obj) __gpucc_atomic(6, &(obj)->__flag, 0, 5)

#endif
