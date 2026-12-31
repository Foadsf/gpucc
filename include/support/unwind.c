// Leaves functions when an exception is thrown: the _Unwind functions of the Itanium C++ ABI, for x86-64 with the ABI of
// System V. gpucc's linker compiles this file when a program refers to one of them and no library has it (libgcc_eh does).
//
// The registers of a function that has made a call are in a Context. .eh_frame says how to get from there to the registers
// of its caller. A throw goes through the callers twice: first it only asks the personality routine of each function
// whether it catches the exception, then it runs the destructors on the way there.
typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
typedef unsigned long u64;
typedef unsigned long size_t;

#define SUPPORT __attribute__((weak))
#define INSIDE __attribute__((weak, visibility("hidden")))

typedef enum { NO_REASON = 0, FOREIGN_CAUGHT = 1, FATAL_2 = 2, FATAL_1 = 3, NORMAL_STOP = 4, END_OF_STACK = 5, HANDLER_FOUND = 6, INSTALL = 7, CONTINUE = 8 } Reason;
enum { SEARCH = 1, CLEANUP = 2, HANDLER_FRAME = 4, FORCED = 8, LAST = 16 };
enum { RAX, RDX, RCX, RBX, RSI, RDI, RBP, RSP, RIP = 16, NREGS };   // as DWARF counts them

struct _Unwind_Exception;
struct _Unwind_Context;
typedef Reason (*Personality)(int, int, u64, struct _Unwind_Exception *, struct _Unwind_Context *);
typedef Reason (*Stop)(int, int, u64, struct _Unwind_Exception *, struct _Unwind_Context *, void *);
struct _Unwind_Exception {
    u64 class;
    void (*cleanup)(Reason, struct _Unwind_Exception *);
    u64 private_1, private_2;   // the stop function of a forced unwinding, or 0; the frame that catches, or the argument
} __attribute__((aligned(16)));

typedef struct { u64 from, to, hdr; } Segment;   // of code, and .eh_frame_hdr of its file
struct _Unwind_Context {
    u64 reg[NREGS];   // the asm below knows these places
    u64 start, lsda, args;   // of the function that reg[RIP] is in
    Personality personality;
    Segment near;     // the last one, in which the next function often is too
    u8 signal;        // reg[RIP] is not behind a call, but where a signal came
};
typedef struct _Unwind_Context Context;

struct dl_phdr_info { u64 base; const char *name; const struct { u32 type, flags; u64 offset, vaddr, paddr, filesz, memsz, align; } *phdr; u16 phnum; };
int dl_iterate_phdr(int (*)(struct dl_phdr_info *, size_t, void *), void *);
void abort(void) __attribute__((noreturn));

// ---- numbers in the tables

#define READ(T, p) ({ T v_; __builtin_memcpy(&v_, p, sizeof v_); v_; })
static u64 uleb(const u8 **p) {
    u64 v = 0;
    for (u32 shift = 0;; shift += 7) { const u8 b = *(*p)++; if (shift < 64) v |= (u64)(b & 127) << shift; if (b < 128) return v; }
}
static long sleb(const u8 **p) {
    u64 v = 0;
    for (u32 shift = 0;;) {
        const u8 b = *(*p)++;
        if (shift < 64) v |= (u64)(b & 127) << shift;
        shift += 7;
        if (b < 128) return shift < 64 && b & 64 ? (long)(v | -1ul << shift) : (long)v;
    }
}
// A pointer as the byte `how` says (DW_EH_PE)
INSIDE u64 __gpucc_eh_pointer(u8 how, const u8 **p, u64 function, u64 data) {
    if (how == 0xff) return 0;
    if (how == 0x50) { *p = (const u8 *)((u64)(*p + 7) & -8ul); const u64 v = READ(u64, *p); *p += 8; return v; }
    const u8 *at = *p;
    u64 v;
    switch (how & 15) {
    case 1: v = uleb(p); break;
    case 2: v = READ(u16, at); *p += 2; break;
    case 3: v = READ(u32, at); *p += 4; break;
    case 9: v = (u64)sleb(p); break;
    case 10: v = (u64)(long)READ(short, at); *p += 2; break;
    case 11: v = (u64)(long)READ(int, at); *p += 4; break;
    case 0: case 4: case 12: v = READ(u64, at); *p += 8; break;
    default: abort();
    }
    if (!v) return 0;
    switch (how & 0x70) {
    case 0: case 0x20: break;
    case 0x10: v += (u64)at; break;
    case 0x30: v += data; break;
    case 0x40: v += function; break;
    default: abort();
    }
    return how & 0x80 ? *(const u64 *)v : v;
}

// ---- the entry in .eh_frame

typedef struct { u64 pc; Segment *out; } Find;
typedef struct {
    const u8 *cie_code, *cie_end, *code, *end;
    u64 start, size, lsda, code_align, ra;
    long data_align;
    Personality personality;
    u8 pointers, lsda_how, signal;
} Entry;

// Length and end of an entry; 0 for the end of the section
static const u8 *entry_body(const u8 *e, const u8 **end) {
    u64 n = READ(u32, e);
    e += 4;
    if (n == 0xffffffff) { n = READ(u64, e); e += 8; }
    *end = e + n;
    return n ? e : 0;
}
static int read_entry(const u8 *fde, Entry *t) {
    const u8 *p = entry_body(fde, &t->end), *cie, *c, *text;
    if (!p) return 0;
    const u32 back = READ(u32, p);
    if (!back) return 0;   // a CIE
    cie = p - back;
    p += 4;
    c = entry_body(cie, &t->cie_end) + 4;
    const u8 version = *c++;
    text = c;
    while (*c++) { }
    if (version >= 4) c += 2;
    t->code_align = uleb(&c); t->data_align = sleb(&c);
    t->ra = version == 1 ? *c++ : uleb(&c);
    t->personality = 0; t->pointers = 0; t->lsda_how = 0xff; t->signal = 0; t->lsda = 0;
    if (*text == 'z') {
        const u64 n = uleb(&c);
        const u8 *const code = c + n;
        for (text++; *text; text++) {
            if (*text == 'R') t->pointers = *c++;
            else if (*text == 'L') t->lsda_how = *c++;
            else if (*text == 'P') { const u8 how = *c++; t->personality = (Personality)__gpucc_eh_pointer(how, &c, 0, 0); }
            else if (*text == 'S') t->signal = 1;
            else if (*text != 'B') break;
        }
        t->cie_code = code;
    } else {
        if (*text) return 0;
        t->cie_code = c;
    }
    t->start = __gpucc_eh_pointer(t->pointers, &p, 0, 0);
    t->size = __gpucc_eh_pointer(t->pointers & 15, &p, 0, 0);
    if (t->cie_code != c || t->lsda_how != 0xff) {
        const u64 n = uleb(&p);
        const u8 *const code = p + n;
        if (t->lsda_how != 0xff) t->lsda = __gpucc_eh_pointer(t->lsda_how, &p, t->start, 0);
        p = code;
    }
    t->code = p;
    return 1;
}
static int find_segment(struct dl_phdr_info *info, size_t size, void *arg) {
    const Find *f = arg;
    int here = 0;
    f->out->hdr = 0;
    for (u32 i = 0; i < info->phnum; i++) {
        const u64 at = info->base + info->phdr[i].vaddr, n = info->phdr[i].memsz;
        if (info->phdr[i].type == 1) { if (f->pc >= at && f->pc - at < n) { here = 1; f->out->from = at; f->out->to = at + n; } }
        else if (info->phdr[i].type == 0x6474e550) f->out->hdr = at;
    }
    return here;
}
static int find_entry(u64 pc, Entry *t, Segment *near) {
    Find f = { pc, near };
    if (!(pc >= near->from && pc < near->to) && !dl_iterate_phdr(find_segment, &f)) { near->to = 0; return 0; }
    const u64 hdr = near->hdr;
    if (!hdr) return 0;
    const u8 *p = (const u8 *)hdr;
    if (*p != 1) return 0;
    const u8 frames_how = p[1], count_how = p[2], table_how = p[3];
    p += 4;
    const u64 frames = __gpucc_eh_pointer(frames_how, &p, 0, hdr), n = count_how == 0xff ? 0 : __gpucc_eh_pointer(count_how, &p, 0, hdr);
    if (table_how == 0x3b && n) {   // pairs of 32-bit numbers relative to the header, in order
        const int *table = (const int *)p;
        const long want = (long)(pc - hdr);
        u64 lo = 0, hi = n;
        if (want < table[0]) return 0;
        while (hi - lo > 1) { const u64 mid = lo + (hi - lo) / 2; if (table[2 * mid] <= want) lo = mid; else hi = mid; }
        return read_entry((const u8 *)(hdr + (long)table[2 * lo + 1]), t) && pc - t->start < t->size;
    }
    if (!frames) return 0;
    for (const u8 *e = (const u8 *)frames, *end; entry_body(e, &end); e = end) if (read_entry(e, t) && pc - t->start < t->size) return 1;
    return 0;
}

// ---- from a function to its caller

enum { SAME, UNDEFINED, OFFSET, VALUE, REGISTER, EXPRESSION, VALUE_EXPRESSION };
typedef struct { u8 how; long v; } Rule;
typedef struct { Rule reg[NREGS]; Rule cfa; long cfa_offset; } Rules;   // cfa: REGISTER + offset, or EXPRESSION

static u64 expression(const u8 *p, const Context *c, u64 first, int has_first) {
    u64 stack[64];
    u32 n = 0;
    const u64 size = uleb(&p);
    const u8 *const end = p + size;
    if (has_first) stack[n++] = first;
    while (p < end) {
        const u8 op = *p++;
        if (n > 60) abort();
        if (op >= 0x30 && op <= 0x4f) { stack[n++] = op - 0x30; continue; }                                                     // lit
        if (op >= 0x50 && op <= 0x6f) { if (op - 0x50 >= NREGS) abort(); stack[n++] = c->reg[op - 0x50]; continue; }            // reg
        if (op >= 0x70 && op <= 0x8f) { if (op - 0x70 >= NREGS) abort(); stack[n++] = c->reg[op - 0x70] + (u64)sleb(&p); continue; }   // breg
        switch (op) {
        case 0x03: case 0x0e: case 0x0f: stack[n++] = READ(u64, p); p += 8; continue;   // addr, const8
        case 0x08: stack[n++] = *p++; continue;
        case 0x09: stack[n++] = (u64)(long)(signed char)*p++; continue;
        case 0x0a: stack[n++] = READ(u16, p); p += 2; continue;
        case 0x0b: stack[n++] = (u64)(long)READ(short, p); p += 2; continue;
        case 0x0c: stack[n++] = READ(u32, p); p += 4; continue;
        case 0x0d: stack[n++] = (u64)(long)READ(int, p); p += 4; continue;
        case 0x10: stack[n++] = uleb(&p); continue;
        case 0x11: stack[n++] = (u64)sleb(&p); continue;
        case 0x2f: p += 2 + READ(short, p); continue;                                    // skip
        case 0x90: { const u64 r = uleb(&p); if (r >= NREGS) abort(); stack[n++] = c->reg[r]; continue; }
        case 0x92: { const u64 r = uleb(&p); if (r >= NREGS) abort(); stack[n++] = c->reg[r] + (u64)sleb(&p); continue; }
        case 0x96: continue;
        }
        if (!n) abort();
        u64 *const top = &stack[n - 1];
        switch (op) {
        case 0x06: *top = *(const u64 *)*top; continue;                                  // deref
        case 0x12: stack[n++] = *top; continue;                                          // dup
        case 0x13: n--; continue;                                                        // drop
        case 0x15: { const u8 i = *p++; if (i >= n) abort(); stack[n] = stack[n - 1 - i]; n++; continue; }   // pick
        case 0x19: if ((long)*top < 0) *top = -*top; continue;
        case 0x1f: *top = -*top; continue;
        case 0x20: *top = ~*top; continue;
        case 0x23: *top += uleb(&p); continue;
        case 0x28: { const short by = READ(short, p); p += 2; n--; if (*top) p += by; continue; }   // bra
        case 0x94: { const u8 bytes = *p++; const u8 *at = (const u8 *)*top; *top = bytes == 1 ? *at : bytes == 2 ? READ(u16, at) : bytes == 4 ? READ(u32, at) : READ(u64, at); continue; }
        }
        if (n < 2) abort();
        const u64 b = *top, a = top[-1];
        if (op == 0x14) { stack[n++] = a; continue; }                                    // over
        if (op == 0x16) { top[0] = a; top[-1] = b; continue; }                           // swap
        n--;
        switch (op) {
        case 0x1a: top[-1] = a & b; break;
        case 0x1b: top[-1] = (u64)((long)a / (long)b); break;
        case 0x1c: top[-1] = a - b; break;
        case 0x1d: top[-1] = a % b; break;
        case 0x1e: top[-1] = a * b; break;
        case 0x21: top[-1] = a | b; break;
        case 0x22: top[-1] = a + b; break;
        case 0x24: top[-1] = a << b; break;
        case 0x25: top[-1] = a >> b; break;
        case 0x26: top[-1] = (u64)((long)a >> b); break;
        case 0x27: top[-1] = a ^ b; break;
        case 0x29: top[-1] = a == b; break;
        case 0x2a: top[-1] = (long)a >= (long)b; break;
        case 0x2b: top[-1] = (long)a > (long)b; break;
        case 0x2c: top[-1] = (long)a <= (long)b; break;
        case 0x2d: top[-1] = (long)a < (long)b; break;
        case 0x2e: top[-1] = a != b; break;
        default: abort();
        }
    }
    if (!n) abort();
    return stack[n - 1];
}

// Runs the instructions for all places up to pc
static void run(const u8 *p, const u8 *end, const Entry *t, u64 pc, Rules *now, const Rules *first, u64 *args) {
    Rules kept[8];
    u32 nkept = 0;
    u64 at = t->start;
    while (p < end && at < pc) {   // pc is one behind the place in question
        const u8 op = *p++, low = op & 63;
        u64 r = low;
        Rule rule = { SAME, 0 };
        switch (op >> 6) {
        case 1: at += low * t->code_align; continue;
        case 2: rule.how = OFFSET; rule.v = (long)uleb(&p) * t->data_align; if (r < NREGS) now->reg[r] = rule; continue;
        case 3: if (r < NREGS) now->reg[r] = first->reg[r]; continue;
        }
        switch (op) {
        case 0x00: continue;
        case 0x01: at = __gpucc_eh_pointer(t->pointers, &p, 0, 0); continue;
        case 0x02: at += *p++ * t->code_align; continue;
        case 0x03: at += READ(u16, p) * t->code_align; p += 2; continue;
        case 0x04: at += READ(u32, p) * t->code_align; p += 4; continue;
        case 0x0a: if (nkept == 8) abort(); kept[nkept++] = *now; continue;
        case 0x0b: if (!nkept) abort(); *now = kept[--nkept]; continue;
        case 0x0c: now->cfa.how = REGISTER; now->cfa.v = (long)uleb(&p); now->cfa_offset = (long)uleb(&p); continue;
        case 0x0d: now->cfa.how = REGISTER; now->cfa.v = (long)uleb(&p); continue;
        case 0x0e: now->cfa_offset = (long)uleb(&p); continue;
        case 0x0f: { now->cfa.how = EXPRESSION; now->cfa.v = (long)p; const u64 n = uleb(&p); p += n; continue; }
        case 0x12: now->cfa.how = REGISTER; now->cfa.v = (long)uleb(&p); now->cfa_offset = sleb(&p) * t->data_align; continue;
        case 0x13: now->cfa_offset = sleb(&p) * t->data_align; continue;
        case 0x2e: *args = uleb(&p); continue;
        }
        r = uleb(&p);
        switch (op) {
        case 0x05: rule.how = OFFSET; rule.v = (long)uleb(&p) * t->data_align; break;
        case 0x06: if (r < NREGS) rule = first->reg[r]; break;
        case 0x07: rule.how = UNDEFINED; break;
        case 0x08: break;
        case 0x09: rule.how = REGISTER; rule.v = (long)uleb(&p); if (rule.v >= NREGS) abort(); break;
        case 0x10: case 0x16: { rule.how = op == 0x10 ? EXPRESSION : VALUE_EXPRESSION; rule.v = (long)p; const u64 n = uleb(&p); p += n; break; }
        case 0x11: rule.how = OFFSET; rule.v = sleb(&p) * t->data_align; break;
        case 0x14: rule.how = VALUE; rule.v = (long)uleb(&p) * t->data_align; break;
        case 0x15: rule.how = VALUE; rule.v = sleb(&p) * t->data_align; break;
        case 0x2f: rule.how = OFFSET; rule.v = -(long)uleb(&p) * t->data_align; break;
        default: abort();
        }
        if (r < NREGS) now->reg[r] = rule;
    }
}

// What the tables say about the function that c is in; 0 at the end
static int describe(Context *c, Entry *t, Rules *rules) {
    if (!c->reg[RIP]) return 0;
    const u64 pc = c->reg[RIP] - !c->signal;   // a call can be the last instruction
    if (!find_entry(pc, t, &c->near)) return 0;
    c->start = t->start; c->lsda = t->lsda; c->personality = t->personality; c->args = 0;
    __builtin_memset(rules, 0, sizeof *rules);
    const u64 behind = c->signal || t->signal ? c->reg[RIP] + 1 : c->reg[RIP];
    run(t->cie_code, t->cie_end, t, -1ul, rules, rules, &c->args);
    const Rules first = *rules;
    run(t->code, t->end, t, behind, rules, &first, &c->args);
    return 1;
}
// The end of the function's frame, by which it can be told from all others
static u64 frame_of(const Context *c, const Rules *rules) {
    if (rules->cfa.how == EXPRESSION) return expression((const u8 *)rules->cfa.v, c, 0, 0);
    if (rules->cfa.v >= NREGS) abort();
    return c->reg[rules->cfa.v] + (u64)rules->cfa_offset;
}
static void step(Context *c, const Entry *t, const Rules *rules) {
    const Context was = *c;
    const u64 cfa = frame_of(c, rules);
    c->reg[RSP] = cfa;
    for (u32 r = 0; r < NREGS; r++) {
        const Rule *q = &rules->reg[r];
        switch (q->how) {
        case OFFSET: c->reg[r] = *(const u64 *)(cfa + (u64)q->v); break;
        case VALUE: c->reg[r] = cfa + (u64)q->v; break;
        case REGISTER: c->reg[r] = was.reg[q->v]; break;
        case EXPRESSION: c->reg[r] = *(const u64 *)expression((const u8 *)q->v, &was, cfa, 1); break;
        case VALUE_EXPRESSION: c->reg[r] = expression((const u8 *)q->v, &was, cfa, 1); break;
        case UNDEFINED: if (r == t->ra) c->reg[r] = 0; break;   // the first function of a thread
        }
    }
    if (t->ra != RIP && t->ra < NREGS) c->reg[RIP] = c->reg[t->ra];
    if (rules->reg[t->ra < NREGS ? t->ra : RIP].how == SAME) c->reg[RIP] = 0;
    c->signal = t->signal;
}

// ---- throwing

void __gpucc_eh_install(const u64 *reg) __attribute__((noreturn, visibility("hidden")));
static void install(Context *c) __attribute__((noreturn));
static void install(Context *c) {
    c->reg[RSP] += c->args;   // what the function has pushed for the call
    __gpucc_eh_install(c->reg);
}
static Reason unwind_to(struct _Unwind_Exception *e, Context *c) {
    for (;;) {
        Entry t;
        Rules rules;
        if (!describe(c, &t, &rules)) return FATAL_2;
        const int here = frame_of(c, &rules) == e->private_2;
        if (c->personality) {
            const Reason r = c->personality(1, CLEANUP | (here ? HANDLER_FRAME : 0), e->class, e, c);
            if (r == INSTALL) install(c);
            if (r != CONTINUE) return FATAL_2;
        }
        if (here) abort();   // it has said that it would catch
        step(c, &t, &rules);
    }
}
static Reason force(struct _Unwind_Exception *e, Context *c) {
    const Stop stop = (Stop)e->private_1;
    for (;;) {
        Entry t;
        Rules rules;
        const int more = describe(c, &t, &rules);
        if (stop(1, FORCED | CLEANUP | (more ? 0 : LAST), e->class, e, c, (void *)e->private_2) != NO_REASON) return FATAL_2;
        if (!more) return END_OF_STACK;
        if (c->personality) {
            const Reason r = c->personality(1, FORCED | CLEANUP, e->class, e, c);
            if (r == INSTALL) install(c);
            if (r != CONTINUE) return FATAL_2;
        }
        step(c, &t, &rules);
    }
}
static void start(Context *c, const u64 *reg) {
    __builtin_memset(c, 0, sizeof *c);
    __builtin_memcpy(c->reg, reg, sizeof c->reg);
}

// The functions behind the asm below. reg: the registers of the caller
__attribute__((used, visibility("hidden"))) Reason __gpucc_eh_raise(struct _Unwind_Exception *e, void *unused1, void *unused2, const u64 *reg) {
    Context c;
    start(&c, reg);
    for (;;) {
        Entry t;
        Rules rules;
        if (!describe(&c, &t, &rules)) return END_OF_STACK;
        if (c.personality) {
            const Reason r = c.personality(1, SEARCH, e->class, e, &c);
            if (r == HANDLER_FOUND) { e->private_1 = 0; e->private_2 = frame_of(&c, &rules); break; }
            if (r != CONTINUE) return FATAL_1;
        }
        step(&c, &t, &rules);
    }
    start(&c, reg);
    return unwind_to(e, &c);
}
__attribute__((used, visibility("hidden"))) Reason __gpucc_eh_force(struct _Unwind_Exception *e, Stop stop, void *arg, const u64 *reg) {
    Context c;
    start(&c, reg);
    e->private_1 = (u64)stop;
    e->private_2 = (u64)arg;
    return force(e, &c);
}
__attribute__((used, visibility("hidden"))) Reason __gpucc_eh_resume(struct _Unwind_Exception *e, void *unused1, void *unused2, const u64 *reg) {
    Context c;
    start(&c, reg);
    if (e->private_1) force(e, &c); else unwind_to(e, &c);
    abort();
}
__attribute__((used, visibility("hidden"))) Reason __gpucc_eh_rethrow(struct _Unwind_Exception *e, void *unused1, void *unused2, const u64 *reg) {
    if (!e->private_1) return __gpucc_eh_raise(e, 0, 0, reg);
    Context c;
    start(&c, reg);
    force(e, &c);
    abort();
}
__attribute__((used, visibility("hidden"))) Reason __gpucc_eh_trace(Reason (*see)(Context *, void *), void *arg, void *unused, const u64 *reg) {
    Context c;
    start(&c, reg);
    for (;;) {
        Entry t;
        Rules rules;
        const int more = describe(&c, &t, &rules);
        if (see(&c, arg) != NO_REASON) return FATAL_1;
        if (!more) return END_OF_STACK;
        step(&c, &t, &rules);
    }
}

// Saves the registers that a function has to keep, the caller's rsp and the return address as Context.reg has them, and
// passes their address as the fourth argument.
#define ENTRY(name, function) \
    asm(".text\n.weak " #name "\n.type " #name ", @function\n" #name ":\n" \
        "    leaq 8(%rsp), %rax\n    movq (%rsp), %rcx\n    subq $152, %rsp\n" \
        "    movq %rbx, 24(%rsp)\n    movq %rbp, 48(%rsp)\n    movq %rax, 56(%rsp)\n    movq %r12, 96(%rsp)\n    movq %r13, 104(%rsp)\n" \
        "    movq %r14, 112(%rsp)\n    movq %r15, 120(%rsp)\n    movq %rcx, 128(%rsp)\n    movq %rsp, %rcx\n" \
        "    call " #function "\n    addq $152, %rsp\n    ret\n.size " #name ", .-" #name "\n")
ENTRY(_Unwind_RaiseException, __gpucc_eh_raise);
ENTRY(_Unwind_ForcedUnwind, __gpucc_eh_force);
ENTRY(_Unwind_Resume, __gpucc_eh_resume);
ENTRY(_Unwind_Resume_or_Rethrow, __gpucc_eh_rethrow);
ENTRY(_Unwind_Backtrace, __gpucc_eh_trace);

// Goes on in another function. What is below its rsp can be overwritten at any time, so rsp comes last.
asm(".text\n.globl __gpucc_eh_install\n.hidden __gpucc_eh_install\n.type __gpucc_eh_install, @function\n__gpucc_eh_install:\n"
    "    movq (%rdi), %rax\n    movq 8(%rdi), %rdx\n    movq 24(%rdi), %rbx\n    movq 48(%rdi), %rbp\n    movq 96(%rdi), %r12\n"
    "    movq 104(%rdi), %r13\n    movq 112(%rdi), %r14\n    movq 120(%rdi), %r15\n    movq 128(%rdi), %rcx\n    movq 56(%rdi), %rsp\n"
    "    jmp *%rcx\n.size __gpucc_eh_install, .-__gpucc_eh_install\n");

SUPPORT void _Unwind_DeleteException(struct _Unwind_Exception *e) { if (e->cleanup) e->cleanup(FOREIGN_CAUGHT, e); }

// ---- for personality routines

SUPPORT u64 _Unwind_GetGR(Context *c, int r) { return c->reg[r]; }
SUPPORT void _Unwind_SetGR(Context *c, int r, u64 v) { c->reg[r] = v; }
SUPPORT u64 _Unwind_GetIP(Context *c) { return c->reg[RIP]; }
SUPPORT u64 _Unwind_GetIPInfo(Context *c, int *before) { *before = c->signal; return c->reg[RIP]; }
SUPPORT void _Unwind_SetIP(Context *c, u64 v) { c->reg[RIP] = v; }
SUPPORT u64 _Unwind_GetCFA(Context *c) { return c->reg[RSP]; }
SUPPORT u64 _Unwind_GetLanguageSpecificData(Context *c) { return c->lsda; }
SUPPORT u64 _Unwind_GetRegionStart(Context *c) { return c->start; }
SUPPORT u64 _Unwind_GetTextRelBase(Context *c) { return 0; }
SUPPORT u64 _Unwind_GetDataRelBase(Context *c) { return 0; }
SUPPORT void *_Unwind_FindEnclosingFunction(void *pc) { Entry t; Segment s = { 0, 0, 0 }; return find_entry((u64)pc - 1, &t, &s) ? (void *)t.start : 0; }

// The tables of a function in .gcc_except_table, and where it goes on for a call at pc. Returns 0 if the table does not
// know the place: nothing may leave the function there. pad is 0 if there is nothing to do.
typedef struct { u64 pad, types; const u8 *actions; long action; u8 types_how; } Pad;
INSIDE int __gpucc_eh_pad(const u8 *p, u64 start, u64 pc, Pad *out) {
    const u8 base_how = *p++;
    const u64 base = base_how == 0xff ? start : __gpucc_eh_pointer(base_how, &p, start, 0);
    out->types_how = *p++;
    out->types = 0;
    if (out->types_how != 0xff) { const u64 n = uleb(&p); out->types = (u64)p + n; }
    const u8 how = *p++;
    const u64 size = uleb(&p);
    out->actions = p + size;
    while (p < out->actions) {
        const u64 from = __gpucc_eh_pointer(how, &p, 0, 0), n = __gpucc_eh_pointer(how, &p, 0, 0), pad = __gpucc_eh_pointer(how, &p, 0, 0), action = uleb(&p);
        if (pc - start < from) return 0;
        if (pc - start >= from + n) continue;
        out->pad = pad ? base + pad : 0;
        out->action = (long)action;   // 0, or 1 + its place
        return 1;
    }
    return 0;
}

// Functions in C with __attribute__((cleanup))
SUPPORT Reason __gcc_personality_v0(int version, int actions, u64 class, struct _Unwind_Exception *e, Context *c) {
    Pad q;
    if (version != 1) return FATAL_1;
    if (!(actions & CLEANUP) || !c->lsda || !__gpucc_eh_pad((const u8 *)c->lsda, c->start, c->reg[RIP] - !c->signal, &q) || !q.pad) return CONTINUE;
    c->reg[RAX] = (u64)e;
    c->reg[RDX] = 0;
    c->reg[RIP] = q.pad;
    return INSTALL;
}
