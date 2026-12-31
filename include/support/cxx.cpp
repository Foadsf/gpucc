// What C++ programs call at run time: new and delete, type_info, dynamic_cast, exceptions, static variables in functions,
// and the exception classes of the standard library. Names and meanings are those of the Itanium C++ ABI and of libstdc++,
// so objects of g++ and clang++ can use them too. gpucc's linker compiles this file when no library has these functions.
//
// It needs a few functions of the C library and, for exceptions, those of unwind.c.
#include <stddef.h>
#include <new>
#include <typeinfo>
#include <stdexcept>

typedef unsigned char u8;
typedef unsigned int u32;
typedef unsigned long u64;

#define SUPPORT extern "C" __attribute__((weak))

extern "C" {
void* malloc(size_t);
void* aligned_alloc(size_t, size_t);
void free(void*);
[[noreturn]] void abort();
long write(int, const void*, size_t);
long syscall(long, ...);
int atexit(void (*)());
int pthread_key_create(unsigned*, void (*)(void*));
int pthread_setspecific(unsigned, const void*);
struct _Unwind_Context;
}
#define strlen __builtin_strlen
#define strcmp __builtin_strcmp
#define memcpy __builtin_memcpy
#define memset __builtin_memset

// ---------------------------------------------------------------- types at run time
// The compiler makes the type_info objects, which have the members of these classes. Their first word, the virtual table,
// says which class it is.
namespace __cxxabiv1 {
class __class_type_info;
struct Bases {   // a search among the base classes of an object
    const __class_type_info* want;       // which class
    const void*              at;         // only the one at this address, if it is not null
    const Bases*             around;     // only those that have what this search looks for as a base
    bool                     no_object;  // a null pointer: there is nothing to read
    const char*              found;      // the first one
    bool                     several;    // there is another one, at another address
    bool                     is_public;  // there is a way to it through public bases only
    bool                     around_public;   // and from it to what `around` looks for
};

class __fundamental_type_info : public std::type_info { public: virtual ~__fundamental_type_info(); };
class __array_type_info       : public std::type_info { public: virtual ~__array_type_info(); };
class __enum_type_info        : public std::type_info { public: virtual ~__enum_type_info(); };
class __function_type_info    : public std::type_info { public: virtual ~__function_type_info(); virtual bool __is_function_p() const; };

class __class_type_info : public std::type_info {
public:
    virtual ~__class_type_info();
    virtual bool __do_catch(const std::type_info*, void**, unsigned) const;
    virtual void look(Bases&, const char* object, bool is_public) const;
    void visit(Bases&, const char* object, bool is_public) const;
};
class __si_class_type_info : public __class_type_info {   // one public base at the start
public:
    const __class_type_info* base;
    virtual ~__si_class_type_info();
    virtual void look(Bases&, const char* object, bool is_public) const;
};
struct __base_class_type_info { const __class_type_info* base; long offset_flags; };   // 1 virtual, 2 public
class __vmi_class_type_info : public __class_type_info {
public:
    unsigned flags, count;
    __base_class_type_info bases[1];
    virtual ~__vmi_class_type_info();
    virtual void look(Bases&, const char* object, bool is_public) const;
};
class __pbase_type_info : public std::type_info {   // 1 const, 2 volatile, 4 restrict, 8 and 16 incomplete, 32 transaction_safe, 64 noexcept
public:
    unsigned flags;
    const std::type_info* pointee;
    virtual ~__pbase_type_info();
    virtual bool __do_catch(const std::type_info*, void**, unsigned) const;
    virtual bool pointee_fits(const __pbase_type_info*, void**, unsigned) const;
};
class __pointer_type_info : public __pbase_type_info {
public:
    virtual ~__pointer_type_info();
    virtual bool __is_pointer_p() const;
    virtual bool pointee_fits(const __pbase_type_info*, void**, unsigned) const;
};
class __pointer_to_member_type_info : public __pbase_type_info {
public:
    const __class_type_info* context;
    virtual ~__pointer_to_member_type_info();
    virtual bool pointee_fits(const __pbase_type_info*, void**, unsigned) const;
};

__fundamental_type_info::~__fundamental_type_info() { }
__array_type_info::~__array_type_info() { }
__enum_type_info::~__enum_type_info() { }
__function_type_info::~__function_type_info() { }
__class_type_info::~__class_type_info() { }
__si_class_type_info::~__si_class_type_info() { }
__vmi_class_type_info::~__vmi_class_type_info() { }
__pbase_type_info::~__pbase_type_info() { }
__pointer_type_info::~__pointer_type_info() { }
__pointer_to_member_type_info::~__pointer_to_member_type_info() { }
bool __function_type_info::__is_function_p() const { return true; }
bool __pointer_type_info::__is_pointer_p() const { return true; }

void __class_type_info::visit(Bases& b, const char* object, bool is_public) const {
    if (*this == *b.want) {
        if (b.at && object != b.at) return;
        Bases inner = {};
        if (b.around) { inner = *b.around; visit(inner, object, true); if (!inner.found) return; }
        if (!b.found) { b.found = object; b.is_public = is_public; b.around_public = inner.is_public; }
        else if (b.found == object) b.is_public = b.is_public || is_public;   // a virtual base, on another way
        else b.several = true;
        return;
    }
    look(b, object, is_public);
}
void __class_type_info::look(Bases&, const char*, bool) const { }
void __si_class_type_info::look(Bases& b, const char* object, bool is_public) const { base->visit(b, object, is_public); }
void __vmi_class_type_info::look(Bases& b, const char* object, bool is_public) const {
    for (unsigned i = 0; i < count; i++) {
        const __base_class_type_info& q = bases[i];
        const long offset = q.offset_flags >> 8;
        const char* at = object + offset;
        if (q.offset_flags & 1) {   // its place is in the virtual table
            // Without an object, any address does that is the same for all ways to this base
            if (b.no_object) at = reinterpret_cast<const char*>(q.base);
            else at = object + *reinterpret_cast<const long*>(*reinterpret_cast<const char* const*>(object) + offset);
        }
        q.base->visit(b, at, is_public && (q.offset_flags & 2));
    }
}

bool __class_type_info::__do_catch(const std::type_info* thrown, void** object, unsigned outer) const {
    if (*this == *thrown) return true;
    if (outer >= 4) return false;   // not for pointers to pointers
    const __class_type_info* from = dynamic_cast<const __class_type_info*>(thrown);
    if (!from) return false;
    Bases b = {this, nullptr, nullptr, !*object, nullptr, false, false, false};
    // An address other than 0, so that `found` says whether there is one
    from->visit(b, b.no_object ? reinterpret_cast<const char*>(16) : static_cast<const char*>(*object), true);
    if (!b.found || b.several || !b.is_public) return false;
    if (!b.no_object) *object = const_cast<char*>(b.found);
    return true;
}
bool __pbase_type_info::__do_catch(const std::type_info* thrown, void** object, unsigned outer) const {
    if (*this == *thrown) return true;
    if (*thrown == typeid(decltype(nullptr))) {
        static const long no_member[2] = {-1, 0}, no_function[2] = {0, 0};
        if (__is_pointer_p()) *object = nullptr;
        else *object = const_cast<long*>(pointee->__is_function_p() ? no_function : no_member);
        return true;
    }
    if (typeid(*this) != typeid(*thrown) || !(outer & 1)) return false;
    const __pbase_type_info* from = static_cast<const __pbase_type_info*>(thrown);
    const unsigned special = 32 | 64, kinds = 1 | 2 | 4;
    if (flags & special & ~from->flags) return false;   // it may drop noexcept, but not add it
    if (from->flags & kinds & ~flags) return false;     // and add const, but not drop it
    if (!(flags & 1)) outer &= ~1u;
    return pointee_fits(from, object, outer);
}
bool __pbase_type_info::pointee_fits(const __pbase_type_info* from, void** object, unsigned outer) const {
    return pointee->__do_catch(from->pointee, object, outer + 2);
}
bool __pointer_type_info::pointee_fits(const __pbase_type_info* from, void** object, unsigned outer) const {
    if (outer < 2 && *pointee == typeid(void)) return !from->pointee->__is_function_p();
    return __pbase_type_info::pointee_fits(from, object, outer);
}
bool __pointer_to_member_type_info::pointee_fits(const __pbase_type_info* from, void** object, unsigned outer) const {
    if (*context != *static_cast<const __pointer_to_member_type_info*>(from)->context) return false;
    return __pbase_type_info::pointee_fits(from, object, outer);
}

// p points to a `from`. Gives the `to` that it is a part of, if there is just one, or else the only `to` of the whole object
SUPPORT void* __dynamic_cast(const void* p, const __class_type_info* from, const __class_type_info* to, ptrdiff_t) {
    const long* table = *static_cast<const long* const*>(p);
    const char* whole = static_cast<const char*>(p) + table[-2];
    const __class_type_info* type = reinterpret_cast<const __class_type_info*>(table[-1]);
    Bases here = {from, p, nullptr, false, nullptr, false, false, false}, down = {to, nullptr, &here, false, nullptr, false, false, false}, side = {to, nullptr, nullptr, false, nullptr, false, false, false};
    type->visit(down, whole, true);
    if (down.found && !down.several && down.around_public) return const_cast<char*>(down.found);
    type->visit(side, whole, true);
    if (!side.found || side.several || !side.is_public) return nullptr;
    type->visit(here, whole, true);
    return here.found && here.is_public ? const_cast<char*>(side.found) : nullptr;
}
}

namespace std {
type_info::~type_info() { }
bool type_info::__is_pointer_p() const { return false; }
bool type_info::__is_function_p() const { return false; }
bool type_info::__do_catch(const type_info* thrown, void**, unsigned) const { return *this == *thrown; }

size_t _Hash_bytes(const void* data, size_t n, size_t seed) {   // MurmurHash64A, as in libstdc++
    const u64 mul = 0xc6a4a7935bd1e995ul;
    const char* p = static_cast<const char*>(data);
    u64 h = seed ^ n * mul, v = 0;
    for (size_t i = n / 8; i; i--, p += 8) { memcpy(&v, p, 8); v *= mul; v ^= v >> 47; h = (h ^ v * mul) * mul; }
    if (n & 7) { v = 0; memcpy(&v, p, n & 7); h = (h ^ v) * mul; }
    h = (h ^ h >> 47) * mul;
    return h ^ h >> 47;
}

// ---------------------------------------------------------------- the exception classes
exception::~exception() noexcept { }
const char* exception::what() const noexcept { return "std::exception"; }
bad_exception::~bad_exception() noexcept { }
const char* bad_exception::what() const noexcept { return "std::bad_exception"; }
bad_alloc::~bad_alloc() noexcept { }
const char* bad_alloc::what() const noexcept { return "std::bad_alloc"; }
bad_array_new_length::~bad_array_new_length() noexcept { }
const char* bad_array_new_length::what() const noexcept { return "std::bad_array_new_length"; }
bad_cast::~bad_cast() noexcept { }
const char* bad_cast::what() const noexcept { return "std::bad_cast"; }
bad_typeid::~bad_typeid() noexcept { }
const char* bad_typeid::what() const noexcept { return "std::bad_typeid"; }

// The text of an exception, which all copies share: a counter, then the characters
static const char* text_new(const char* s) {
    const size_t n = strlen(s) + 1;
    char* p = static_cast<char*>(operator new(n + 8));
    *reinterpret_cast<long*>(p) = 1;
    memcpy(p + 8, s, n);
    return p + 8;
}
static long* text_count(const char* p) { return reinterpret_cast<long*>(const_cast<char*>(p) - 8); }
static const char* text_share(const char* p) noexcept { __atomic_add_fetch(text_count(p), 1, __ATOMIC_RELAXED); return p; }
static void text_drop(const char* p) noexcept { if (__atomic_sub_fetch(text_count(p), 1, __ATOMIC_ACQ_REL) == 0) operator delete(text_count(p)); }

#define WITH_TEXT(C) \
    C::C(const char* s) { text.p = text_new(s); } \
    C::C(const C& o) noexcept : exception(o) { text.p = text_share(o.text.p); } \
    C& C::operator=(const C& o) noexcept { const char* p = text_share(o.text.p); text_drop(text.p); text.p = p; return *this; } \
    C::~C() noexcept { text_drop(text.p); } \
    const char* C::what() const noexcept { return text.p; }
WITH_TEXT(logic_error)
WITH_TEXT(runtime_error)
#define DERIVED(C, B) C::C(const char* s) : B(s) { } C::~C() noexcept { }
DERIVED(domain_error, logic_error)
DERIVED(invalid_argument, logic_error)
DERIVED(length_error, logic_error)
DERIVED(out_of_range, logic_error)
DERIVED(range_error, runtime_error)
DERIVED(overflow_error, runtime_error)
DERIVED(underflow_error, runtime_error)

// ---------------------------------------------------------------- new and delete
const nothrow_t nothrow{};
static new_handler on_new;
new_handler set_new_handler(new_handler f) noexcept { return __atomic_exchange_n(&on_new, f, __ATOMIC_ACQ_REL); }
new_handler get_new_handler() noexcept { return __atomic_load_n(&on_new, __ATOMIC_ACQUIRE); }
}

static void* get_memory(size_t n, size_t align) {
    if (!n) n = 1;
    if (align > 16) {
        n = (n + align - 1) & -align;
        if (!n) throw std::bad_alloc();
    }
    for (;;) {
        if (void* p = align > 16 ? aligned_alloc(align, n) : malloc(n)) return p;
        const std::new_handler f = std::get_new_handler();
        if (!f) throw std::bad_alloc();
        f();
    }
}
#define WEAK __attribute__((weak))
WEAK void* operator new(size_t n) { return get_memory(n, 0); }
WEAK void* operator new[](size_t n) { return operator new(n); }
WEAK void* operator new(size_t n, const std::nothrow_t&) noexcept { try { return operator new(n); } catch (...) { return nullptr; } }
WEAK void* operator new[](size_t n, const std::nothrow_t&) noexcept { try { return operator new[](n); } catch (...) { return nullptr; } }
WEAK void operator delete(void* p) noexcept { free(p); }
WEAK void operator delete[](void* p) noexcept { operator delete(p); }
WEAK void operator delete(void* p, size_t) noexcept { operator delete(p); }
WEAK void operator delete[](void* p, size_t) noexcept { operator delete[](p); }
WEAK void operator delete(void* p, const std::nothrow_t&) noexcept { operator delete(p); }
WEAK void operator delete[](void* p, const std::nothrow_t&) noexcept { operator delete[](p); }
// Those with std::align_val_t, which gpucc does not know yet. Other compilers call them.
SUPPORT void* _ZnwmSt11align_val_t(size_t n, size_t align) { return get_memory(n, align); }
SUPPORT void* _ZnamSt11align_val_t(size_t n, size_t align) { return _ZnwmSt11align_val_t(n, align); }
SUPPORT void* _ZnwmSt11align_val_tRKSt9nothrow_t(size_t n, size_t align, const void*) { try { return _ZnwmSt11align_val_t(n, align); } catch (...) { return nullptr; } }
SUPPORT void* _ZnamSt11align_val_tRKSt9nothrow_t(size_t n, size_t align, const void*) { try { return _ZnamSt11align_val_t(n, align); } catch (...) { return nullptr; } }
SUPPORT void _ZdlPvSt11align_val_t(void* p, size_t) { free(p); }
SUPPORT void _ZdaPvSt11align_val_t(void* p, size_t align) { _ZdlPvSt11align_val_t(p, align); }
SUPPORT void _ZdlPvmSt11align_val_t(void* p, size_t, size_t align) { _ZdlPvSt11align_val_t(p, align); }
SUPPORT void _ZdaPvmSt11align_val_t(void* p, size_t, size_t align) { _ZdaPvSt11align_val_t(p, align); }

// ---------------------------------------------------------------- exceptions
enum Reason { NO_REASON = 0, FOREIGN_CAUGHT = 1, FATAL_2 = 2, FATAL_1 = 3, HANDLER_FOUND = 6, INSTALL = 7, CONTINUE = 8 };
enum { SEARCH = 1, CLEANUP = 2, HANDLER_FRAME = 4, FORCED = 8 };
struct alignas(16) _Unwind_Exception {
    u64 kind;
    void (*cleanup)(Reason, _Unwind_Exception*);
    u64 private_1, private_2;
};
struct Pad { u64 pad, types; const u8* actions; long action; u8 types_how; };   // as in unwind.c
extern "C" {
Reason _Unwind_RaiseException(_Unwind_Exception*);
Reason _Unwind_Resume_or_Rethrow(_Unwind_Exception*);
void _Unwind_DeleteException(_Unwind_Exception*);
void _Unwind_SetGR(_Unwind_Context*, int, u64);
void _Unwind_SetIP(_Unwind_Context*, u64);
u64 _Unwind_GetIPInfo(_Unwind_Context*, int*);
u64 _Unwind_GetLanguageSpecificData(_Unwind_Context*);
u64 _Unwind_GetRegionStart(_Unwind_Context*);
__attribute__((visibility("hidden"))) u64 __gpucc_eh_pointer(u8, const u8**, u64, u64);
__attribute__((visibility("hidden"))) int __gpucc_eh_pad(const u8*, u64, u64, Pad*);
}

constexpr u64 KIND = 0x67707563432b2b00ul;   // "gpucC++"
struct Exception {   // in front of the thrown object
    Exception* primary;               // of the same object, if std::rethrow_exception has thrown it again
    long count;                       // of those that hold the object
    const std::type_info* type;
    void (*destroy)(void*);
    std::terminate_handler on_terminate;
    Exception* next;                  // caught before this one and not finished
    int handlers;                     // that have it; negative while it is thrown again
    int value;                        // what the personality routine has found: the number of the type,
    u64 pad;                          // the place to go on, 0 for std::terminate,
    void* object;                     // and the object as the handler sees it, such as a base
    _Unwind_Exception unwind;
};
struct Globals { Exception* caught; unsigned uncaught; };
static __thread Globals globals;
static bool own(const _Unwind_Exception* u) { return u->kind == KIND; }
static Exception* of(_Unwind_Exception* u) { return reinterpret_cast<Exception*>(reinterpret_cast<char*>(u) + sizeof(_Unwind_Exception)) - 1; }
static Exception* of_object(void* object) { return static_cast<Exception*>(object) - 1; }

// Memory for a few exceptions if there is no more, so that std::bad_alloc can be thrown
constexpr int SPARE = 16, SPARE_SIZE = 1024;
struct alignas(16) Spare { char bytes[SPARE_SIZE]; };
static Spare spare[SPARE];
static char spare_used[SPARE];
static void* exception_memory(size_t n) {
    void* p = malloc(n);
    if (!p && n <= SPARE_SIZE) for (int i = 0; i < SPARE && !p; i++) if (!__atomic_exchange_n(&spare_used[i], 1, __ATOMIC_ACQUIRE)) p = &spare[i];
    if (!p) std::terminate();
    memset(p, 0, sizeof(Exception));
    return p;
}
static void exception_free(void* p) {
    const u64 at = static_cast<char*>(p) - spare[0].bytes;
    if (at < sizeof spare) __atomic_store_n(&spare_used[at / SPARE_SIZE], 0, __ATOMIC_RELEASE);
    else free(p);
}
static void hold(Exception* e) { __atomic_add_fetch(&e->count, 1, __ATOMIC_ACQ_REL); }
static void release(Exception* e) {
    if (__atomic_sub_fetch(&e->count, 1, __ATOMIC_ACQ_REL)) return;
    if (e->destroy) e->destroy(e + 1);
    exception_free(e);
}
static void clean_up(Reason why, _Unwind_Exception* u) {
    if (why != FOREIGN_CAUGHT && why != NO_REASON) std::terminate();
    Exception* e = of(u);
    if (!e->primary) { release(e); return; }
    release(e->primary);
    exception_free(e);
}

namespace std {
static void say(const char* s) { if (write(2, s, strlen(s)) < 0) { } }
// Readable names of simple types; others are printed as they are
static bool say_name(const char* s) {
    bool nested = false, first = true;
    if (*s == 'P') { const bool is_const = s[1] == 'K'; if (!say_name(s + 1 + is_const)) return false; say(is_const ? " const*" : "*"); return true; }
    static const char* const simple[] = {"vvoid", "bbool", "cchar", "asigned char", "hunsigned char", "sshort", "tunsigned short", "iint", "junsigned int", "llong", "munsigned long", "xlong long", "yunsigned long long", "ffloat", "ddouble", "elong double", "wwchar_t"};
    if (s[0] && !s[1]) for (const char* n : simple) if (n[0] == s[0]) { say(n + 1); return true; }
    const char* t = s;
    if (*t == 'N') { nested = true; t++; }
    for (int writes = 0; writes < 2; writes++) {
        const char* q = t;
        if (q[0] == 'S' && q[1] == 't') { q += 2; first = false; if (writes) say("std"); }
        int parts = 0;
        while (*q >= '1' && *q <= '9') {
            size_t n = 0;
            while (*q >= '0' && *q <= '9') n = n * 10 + (*q++ - '0');
            if (n > strlen(q)) return false;
            if (writes) { if (!first) say("::"); if (write(2, q, n) < 0) return true; }
            first = false; q += n; parts++;
        }
        if (!parts || (nested ? *q != 'E' || q[1] : *q != 0)) return false;
        first = true;
    }
    return true;
}
[[noreturn]] static void say_and_abort() {
    static char active;
    if (__atomic_exchange_n(&active, 1, __ATOMIC_ACQ_REL)) { say("terminate called recursively\n"); abort(); }
    Exception* e = globals.caught;
    if (e && own(&e->unwind)) {
        const char* name = (e->primary ? e->primary : e)->type->name();
        say("terminate called after throwing an instance of '");
        if (!say_name(name)) say(name);
        say("'\n");
        try { throw; }
        catch (const exception& x) { say("  what():  "); say(x.what()); say("\n"); }
        catch (...) { }
    } else say("terminate called without an active exception\n");
    abort();
}
static terminate_handler on_terminate = say_and_abort;
[[noreturn]] static void terminate_by(terminate_handler f) noexcept {
    try { f(); } catch (...) { }
    abort();
}
void terminate() noexcept { terminate_by(get_terminate()); }
terminate_handler set_terminate(terminate_handler f) noexcept { return __atomic_exchange_n(&on_terminate, f ? f : say_and_abort, __ATOMIC_ACQ_REL); }
terminate_handler get_terminate() noexcept { return __atomic_load_n(&on_terminate, __ATOMIC_ACQUIRE); }
int uncaught_exceptions() noexcept { return globals.uncaught; }
bool uncaught_exception() noexcept { return globals.uncaught != 0; }
}

SUPPORT Globals* __cxa_get_globals() { return &globals; }
SUPPORT Globals* __cxa_get_globals_fast() { return &globals; }
SUPPORT void* __cxa_allocate_exception(size_t n) noexcept { return static_cast<Exception*>(exception_memory(n + sizeof(Exception))) + 1; }
SUPPORT void __cxa_free_exception(void* object) noexcept { exception_free(of_object(object)); }
SUPPORT void* __cxa_begin_catch(void* unwind) noexcept {
    _Unwind_Exception* u = static_cast<_Unwind_Exception*>(unwind);
    Exception* e = of(u);
    if (!own(u)) {   // of another language: only its _Unwind_Exception is there
        if (globals.caught) std::terminate();
        globals.caught = e;
        return nullptr;
    }
    e->handlers = (e->handlers < 0 ? -e->handlers : e->handlers) + 1;
    globals.uncaught--;
    if (globals.caught != e) { e->next = globals.caught; globals.caught = e; }
    return e->object;
}
SUPPORT void* __cxa_get_exception_ptr(void* unwind) noexcept { return of(static_cast<_Unwind_Exception*>(unwind))->object; }
SUPPORT void __cxa_end_catch() {
    Exception* e = globals.caught;
    if (!e) return;
    if (!own(&e->unwind)) { globals.caught = nullptr; _Unwind_DeleteException(&e->unwind); return; }
    if (e->handlers < 0) { if (++e->handlers == 0) globals.caught = e->next; return; }   // it is on its way again
    if (--e->handlers == 0) { globals.caught = e->next; _Unwind_DeleteException(&e->unwind); }
}
SUPPORT std::type_info* __cxa_current_exception_type() noexcept {
    Exception* e = globals.caught;
    return e && own(&e->unwind) ? const_cast<std::type_info*>((e->primary ? e->primary : e)->type) : nullptr;
}
[[noreturn]] static void raise(Exception* e) {
    e->on_terminate = std::get_terminate();
    e->unwind.kind = KIND;
    e->unwind.cleanup = clean_up;
    globals.uncaught++;
    _Unwind_RaiseException(&e->unwind);
    __cxa_begin_catch(&e->unwind);   // nobody catches it
    std::terminate_by(e->on_terminate);
}
SUPPORT void* __cxa_init_primary_exception(void* object, std::type_info* type, void (*destroy)(void*)) noexcept {
    Exception* e = of_object(object);
    e->type = type; e->destroy = destroy; e->object = object;
    e->unwind.kind = KIND; e->unwind.cleanup = clean_up;
    return e;
}
SUPPORT [[noreturn]] void __cxa_throw(void* object, std::type_info* type, void (*destroy)(void*)) {
    __cxa_init_primary_exception(object, type, destroy);
    Exception* e = of_object(object);
    e->count = 1;
    raise(e);
}
SUPPORT [[noreturn]] void __cxa_rethrow() {
    Exception* e = globals.caught;
    if (e) {
        if (own(&e->unwind)) { e->handlers = -e->handlers; globals.uncaught++; }
        else globals.caught = nullptr;
        _Unwind_Resume_or_Rethrow(&e->unwind);
        __cxa_begin_catch(&e->unwind);
    }
    std::terminate();
}
SUPPORT [[noreturn]] void __cxa_call_terminate(void* unwind) noexcept {
    if (unwind) {
        __cxa_begin_catch(unwind);
        if (own(static_cast<_Unwind_Exception*>(unwind))) std::terminate_by(of(static_cast<_Unwind_Exception*>(unwind))->on_terminate);
    }
    std::terminate();
}
SUPPORT [[noreturn]] void __cxa_call_unexpected(void* unwind) { __cxa_call_terminate(unwind); }
SUPPORT [[noreturn]] void __cxa_bad_cast() { throw std::bad_cast(); }
SUPPORT [[noreturn]] void __cxa_bad_typeid() { throw std::bad_typeid(); }
SUPPORT [[noreturn]] void __cxa_throw_bad_array_new_length() { throw std::bad_array_new_length(); }
SUPPORT [[noreturn]] void __cxa_throw_bad_array_length() { throw std::bad_array_new_length(); }
SUPPORT [[noreturn]] void __cxa_pure_virtual() { std::say("pure virtual method called\n"); std::terminate(); }
SUPPORT [[noreturn]] void __cxa_deleted_virtual() { std::say("deleted virtual method called\n"); std::terminate(); }

// What a function does with an exception that comes from one of its calls
static long signed_leb(const u8*& p) {
    u64 v = 0;
    for (unsigned shift = 0;;) {
        const u8 b = *p++;
        if (shift < 64) v |= static_cast<u64>(b & 127) << shift;
        shift += 7;
        if (b < 128) return static_cast<long>(shift < 64 && (b & 64) ? v | -1ul << shift : v);
    }
}
static const std::type_info* type_at(const Pad& q, u64 number) {
    static const u8 sizes[16] = {8, 0, 2, 4, 8, 0, 0, 0, 0, 0, 2, 4, 8, 0, 0, 0};
    const u8* p = reinterpret_cast<const u8*>(q.types - number * sizes[q.types_how & 15]);
    return reinterpret_cast<const std::type_info*>(__gpucc_eh_pointer(q.types_how, &p, 0, 0));
}
static bool catches(const std::type_info* type, const std::type_info* thrown, void*& object) {
    void* p = object;
    if (thrown->__is_pointer_p()) p = *static_cast<void**>(p);
    if (!type->__do_catch(thrown, &p, 1)) return false;
    object = p;
    return true;
}
SUPPORT Reason __gxx_personality_v0(int version, int actions, u64 kind, _Unwind_Exception* u, _Unwind_Context* c) {
    if (version != 1) return FATAL_1;
    const bool ours = kind == KIND;
    Exception* e = ours ? of(u) : nullptr;
    u64 pad = 0;
    int value = 0;
    if (actions == (CLEANUP | HANDLER_FRAME) && ours) {   // found in the search
        if (!e->pad) __cxa_call_terminate(u);
        pad = e->pad; value = e->value;
    } else {
        const u8* table = reinterpret_cast<const u8*>(_Unwind_GetLanguageSpecificData(c));
        if (!table) return CONTINUE;
        int before = 0;
        u64 pc = _Unwind_GetIPInfo(c, &before);
        if (!before) pc--;
        Pad q;
        bool handler = false, cleanup = false;
        const std::type_info* thrown = ours && !(actions & FORCED) ? (e->primary ? e->primary : e)->type : nullptr;
        void* object = ours ? (e->primary ? e->primary : e) + 1 : nullptr;
        if (__gpucc_eh_pad(table, _Unwind_GetRegionStart(c), pc, &q)) {
            if (!q.pad) return CONTINUE;
            pad = q.pad;
            if (!q.action) cleanup = true;
            else for (const u8* p = q.actions + q.action - 1;;) {
                const long number = signed_leb(p);
                const u8* from = p;
                const long next = signed_leb(p);
                if (!number) cleanup = true;
                else if (number > 0) {
                    const std::type_info* type = type_at(q, number);
                    handler = !type || (thrown && catches(type, thrown, object));   // no type: catch (...)
                } else {   // throw(types): caught if it is none of them
                    const u8* list = reinterpret_cast<const u8*>(q.types) - number - 1;
                    handler = true;
                    if (actions & FORCED) handler = false;
                    for (;;) {
                        u64 n = 0;
                        for (unsigned shift = 0;; shift += 7) { const u8 b = *list++; n |= static_cast<u64>(b & 127) << shift; if (b < 128) break; }
                        if (!n) break;
                        void* as = object;
                        if (thrown && catches(type_at(q, n), thrown, as)) handler = false;
                    }
                }
                if (handler) { value = static_cast<int>(number); break; }
                if (!next) break;
                p = from + next;
            }
            if (!handler && !cleanup) return CONTINUE;
        } else handler = true;   // nothing may leave the function here, pad is 0
        if (actions & SEARCH) {
            if (!handler) return CONTINUE;
            if (ours) { e->value = value; e->pad = pad; e->object = object; }
            return HANDLER_FOUND;
        }
        if (!pad) __cxa_call_terminate(u);
    }
    _Unwind_SetGR(c, 0, reinterpret_cast<u64>(u));
    _Unwind_SetGR(c, 1, static_cast<u64>(static_cast<long>(value)));
    _Unwind_SetIP(c, pad);
    return INSTALL;
}

namespace std {
namespace __exception_ptr {
exception_ptr::exception_ptr(const exception_ptr& o) noexcept : _M_exception_object(o._M_exception_object) { if (_M_exception_object) hold(of_object(_M_exception_object)); }
exception_ptr& exception_ptr::operator=(const exception_ptr& o) noexcept {
    void* was = _M_exception_object;
    if (o._M_exception_object) hold(of_object(o._M_exception_object));
    _M_exception_object = o._M_exception_object;
    if (was) release(of_object(was));
    return *this;
}
exception_ptr::~exception_ptr() noexcept { if (_M_exception_object) release(of_object(_M_exception_object)); }
}
exception_ptr current_exception() noexcept {
    exception_ptr p;
    Exception* e = globals.caught;
    if (e && own(&e->unwind)) {
        if (e->primary) e = e->primary;
        hold(e);
        *reinterpret_cast<void**>(&p) = e + 1;
    }
    return p;
}
void rethrow_exception(exception_ptr p) {
    void* object = *reinterpret_cast<void**>(&p);
    Exception* e = static_cast<Exception*>(exception_memory(sizeof(Exception)));
    e->primary = of_object(object);
    hold(e->primary);
    raise(e);
}
}
// What newer headers of g++ call for std::exception_ptr
SUPPORT void _ZNSt15__exception_ptr13exception_ptr9_M_addrefEv(void** p) { if (*p) hold(of_object(*p)); }
SUPPORT void _ZNSt15__exception_ptr13exception_ptr10_M_releaseEv(void** p) { if (*p) { release(of_object(*p)); *p = nullptr; } }
SUPPORT void _ZNSt15__exception_ptr13exception_ptrC1EPv(void** p, void* object) { *p = object; if (object) hold(of_object(object)); }

// ---------------------------------------------------------------- static variables in functions
// The first byte of the guard says that the variable is there, the second half who works on it: 0 nobody, 1 a thread,
// 2 a thread for which others wait.
static u32* guard_state(long* guard) { return reinterpret_cast<u32*>(guard) + 1; }
static void guard_leave(long* guard) {
    if (__atomic_exchange_n(guard_state(guard), 0u, __ATOMIC_ACQ_REL) == 2) syscall(202, guard_state(guard), 128 | 1, 0x7fffffff, nullptr, nullptr, 0);   // futex: wake all
}
static bool guard_done(long* guard) { return __atomic_load_n(reinterpret_cast<char*>(guard), __ATOMIC_ACQUIRE) != 0; }
SUPPORT int __cxa_guard_acquire(long* guard) {
    for (;;) {
        if (guard_done(guard)) return 0;
        u32 was = 0;
        if (__atomic_compare_exchange_n(guard_state(guard), &was, 1u, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
            if (!guard_done(guard)) return 1;
            guard_leave(guard);
            return 0;
        }
        if (was == 1 && !__atomic_compare_exchange_n(guard_state(guard), &was, 2u, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) continue;
        syscall(202, guard_state(guard), 128 | 0, 2, nullptr, nullptr, 0);   // futex: wait
    }
}
SUPPORT void __cxa_guard_release(long* guard) { __atomic_store_n(reinterpret_cast<char*>(guard), 1, __ATOMIC_RELEASE); guard_leave(guard); }
SUPPORT void __cxa_guard_abort(long* guard) { guard_leave(guard); }

// ---------------------------------------------------------------- destructors of thread_local variables
struct Last { void (*destroy)(void*); void* object; Last* next; };
static __thread Last* last;
static void run_last(void*) { while (Last* l = last) { last = l->next; l->destroy(l->object); free(l); } }
static void run_last_of_main() { run_last(nullptr); }
extern "C" __attribute__((weak)) int __cxa_thread_atexit_impl(void (*)(void*), void*, void*);   // glibc has it
SUPPORT int __cxa_thread_atexit(void (*destroy)(void*), void* object, void* dso) noexcept {
    if (__cxa_thread_atexit_impl) return __cxa_thread_atexit_impl(destroy, object, dso);
    static long guard;
    static unsigned key;
    if (!guard_done(&guard) && __cxa_guard_acquire(&guard)) {
        pthread_key_create(&key, run_last);
        atexit(run_last_of_main);
        __cxa_guard_release(&guard);
    }
    Last* l = static_cast<Last*>(malloc(sizeof(Last)));
    if (!l) return -1;
    l->destroy = destroy; l->object = object; l->next = last;
    last = l;
    pthread_setspecific(key, l);   // anything but null: run_last is called at the end of the thread
    return 0;
}
