#!/usr/bin/env python3
"""OpenCL C kernels: as SPIR-V by gpucc they have to compute what the driver's own compiler makes of the source.
usage: fuzz_kernels.py GPUCC HOST builtins DIR        every built-in function, operator and conversion
       fuzz_kernels.py GPUCC HOST SEED COUNT DIR      COUNT files with random kernels, from SEED on
HOST is tests/hpc/kernels.c. Every module goes through spirv-val if it is installed."""
import os, random, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

rnd = random.Random()
TARGETS = {'opencl': 'opencl1.2', 'vulkan': 'vulkan1.1', 'opengl': 'opengl4.5'}


def builtin_kernels(opencl):
    k = []
    def kern(body, args): k.append(f'kernel void t{len(k) + 1}({args}) {{ size_t i = get_global_id(0); {body} }}')
    def simple(fn, T, ar, R=None):
        names = 'abc'[:ar]
        kern(f'o[i] = {fn}({", ".join(x + "[i]" for x in names)});', ', '.join([f'global {R or T} *o'] + [f'global const {T} *{x}' for x in names]))
    f1='ceil fabs floor rint round trunc sqrt exp sin cos sign degrees radians exp2 atan tanh sinh cosh native_sin half_cos'.split()
    f1cl='acospi cbrt cospi erf erfc expm1 sinpi tgamma lgamma logb exp10 atanpi asinpi tanpi'.split()
    f1pos='log log2 log10 rsqrt native_sqrt half_rsqrt native_recip'.split()
    f2='fmax fmin copysign fmod hypot step fdim atan2 maxmag minmag'.split()
    f3='mad mix smoothstep clamp fma'.split()
    for T in ('float','float4','float2','float3'):
        for f in f1: simple(f,T,1)
        for f in f1pos: kern(f'o[i] = {f}(fabs(a[i]) + 0.5f);', f'global {T} *o, global const {T} *a')
        for f in f2:
            if not opencl and f in ('maxmag', 'minmag'): continue
            simple(f,T,2)
        kern('o[i] = pow(fabs(a[i]) + 0.25f, b[i] * 0.25f);', f'global {T} *o, global const {T} *a, global const {T} *b')
        kern('o[i] = clamp(a[i], -1.0f, 1.0f) + mix(a[i], b[i], 0.25f) + fmax(a[i], 0.5f);', f'global {T} *o, global const {T} *a, global const {T} *b')
        kern('o[i] = mad(a[i], b[i], a[i]) + smoothstep(-2.0f, 2.0f, b[i]) + step(0.0f, a[i]);', f'global {T} *o, global const {T} *a, global const {T} *b')
        kern(f'{T} t; o[i] = sincos(a[i], &t); p[i] = t; {T} w; q[i] = fract(b[i], &w) + modf(a[i], &t) + w + t;', f'global {T} *o, global {T} *p, global {T} *q, global const {T} *a, global const {T} *b')
        kern(f'o[i] = length(a[i]) + distance(a[i], b[i]) + dot(a[i], b[i]) + fast_length(b[i]);', f'global float *o, global const {T} *a, global const {T} *b')
        kern(f'o[i] = normalize(a[i] + 0.0625f);', f'global {T} *o, global const {T} *a')
        m=T.replace('float','int')
        for r in 'isnan isinf isfinite signbit'.split(): kern(f'o[i] = {r}(a[i] / b[i]);', f'global {m} *o, global const {T} *a, global const {T} *b')
        for r in 'isequal isnotequal isgreater isgreaterequal isless islessequal islessgreater isordered isunordered'.split(): kern(f'o[i] = {r}(a[i], b[i] * 0.25f);', f'global {m} *o, global const {T} *a, global const {T} *b')
        kern(f'{m} e; o[i] = frexp(a[i], &e); p[i] = e; q[i] = ldexp(a[i], e);', f'global {T} *o, global {m} *p, global {T} *q, global const {T} *a')
        kern(f'o[i] = bitselect(a[i], b[i], as_{T}(c[i])) + select(a[i], b[i], c[i]);', f'global {T} *o, global const {T} *a, global const {T} *b, global const {m} *c')
        if opencl:
            for f in f1cl: simple(f,T,1)
            kern(f'o[i] = pown(a[i], b[i] & 3) + rootn(fabs(a[i]) + 1.0f, (b[i] & 3) + 1); p[i] = ilogb(a[i] + 9.0f);', f'global {T} *o, global {m} *p, global const {T} *a, global const {m} *b')
            kern(f'o[i] = asin(a[i] * 0.1f) + acos(a[i] * 0.1f) + nextafter(a[i], b[i]) + remainder(a[i], b[i]) + powr(fabs(a[i]) + 1.0f, b[i] * 0.125f);', f'global {T} *o, global const {T} *a, global const {T} *b')
    for T in ('float3','float4'): kern('o[i] = cross(a[i], b[i]);', f'global {T} *o, global const {T} *a, global const {T} *b')
    ints=['int','uint','int4','uint2','uint3']
    if opencl: ints+=['char','uchar','short4','ushort','long','ulong2','char8','uchar16','int8']
    for T in ints:
        U=T if T[0]=='u' else 'u'+T
        lane=T.rstrip('0123456789')
        w={'char':8,'uchar':8,'short':16,'ushort':16,'int':32,'uint':32,'long':64,'ulong':64}[lane]
        for f in 'max min rotate'.split(): simple(f,T,2)
        for f in 'mul_hi'.split(): simple(f,T,2)
        simple('mad_hi',T,3)
        simple('clz',T,1); simple('popcount',T,1); simple('abs',T,1,U); simple('abs_diff',T,2,U)
        kern(f'o[i] = clamp(a[i], ({T})(3), ({T})(50)) + max(a[i], b[i]);', f'global {T} *o, global const {T} *a, global const {T} *b')
        if lane in('int','uint'): kern(f'o[i] = mul24(a[i] & 0xffff, b[i] & 0x3f) + mad24(a[i] & 0xfff, b[i] & 0xff, c[i]);', f'global {T} *o, global const {T} *a, global const {T} *b, global const {T} *c')
        if opencl:
            for f in 'add_sat sub_sat hadd rhadd'.split(): simple(f,T,2)
            simple('mad_sat',T,3)
        for op in '+ - * & | ^'.split(): kern(f'o[i] = a[i] {op} b[i];', f'global {T} *o, global const {T} *a, global const {T} *b')
        one=f'({T})(1)' if T!=lane else '1'
        kern(f'{T} d = (b[i] & ({T})(63)) + {one}; o[i] = a[i] / d; p[i] = a[i] % d;', f'global {T} *o, global {T} *p, global const {T} *a, global const {T} *b')
        kern(f'o[i] = (a[i] << b[i]) + (a[i] >> b[i]) - ~a[i] + -b[i];', f'global {T} *o, global const {T} *a, global const {T} *b')
        M={'uint':'int','uchar':'char','ushort':'short','ulong':'long'}.get(lane,lane)+T[len(lane):]
        cast=f'convert_{T}' if T!=lane else f'({T})'
        kern(f'o[i] = {cast}(a[i] < b[i]) + {cast}(a[i] == b[i]) * {cast}(a[i] >= b[i]) + {cast}(!a[i]) + {cast}(a[i] && b[i]) + {cast}(a[i] || b[i]);', f'global {T} *o, global const {T} *a, global const {T} *b')
        if T!=lane: kern(f'o[i] = select(a[i], b[i], c[i]) + (c[i] ? a[i] : b[i]); p[i] = any(c[i]) + 2 * all(c[i] < ({M})(0));', f'global {T} *o, global int *p, global const {T} *a, global const {T} *b, global const {M} *c')
    base=['int','uint','float'] + (['char','uchar','short','ushort','long','ulong'] if opencl else [])
    for A in base:
        for B in base:
            for v in ('','4','3'):
                if A=='float' and B!='float': e='fmin(fabs(a[i]), 100.0f)' if B[0]=='u' else 'a[i]'
                else: e='a[i]'
                kern(f'o[i] = convert_{B}{v}({e}); p[i] = '+(f'vload{v}(i, (global const {A} *)a);' if opencl else 'a[i];') if v!='' else f'o[i] = convert_{B}({e}); p[i] = ({A})(({B}){e});', f'global {B}{v} *o, global {A}{v} *p, global const {A}{v} *a')
                if (opencl or A!='float') and B!='float':
                    kern(f'o[i] = convert_{B}{v}_sat(a[i] * ({A})3);', f'global {B}{v} *o, global const {A}{v} *a')
                    if A=='float':
                        for r in ('rte','rtz','rtp','rtn'): kern(f'o[i] = convert_{B}{v}_sat_{r}(a[i] * 1.3f);', f'global {B}{v} *o, global const {A}{v} *a')
    kern('o[i] = as_float(a[i]); p[i] = as_int(o[i]); q[i] = as_uint(p[i]);','global float *o, global int *p, global uint *q, global const int *a')
    kern('vstore3(vload3(i, a), i, o); vstore4(vload4(i, b).wzyx, i, p);','global float *o, global int *p, global const float *a, global const int *b')
    kern('o[i] = get_local_id(0) + 100 * get_group_id(0) + 10000 * get_local_size(0) + get_global_size(0) * get_num_groups(0) + get_global_offset(0) + get_global_size(1);','global uint *o')
    kern('uint d = a[i] & 3; o[i] = get_local_id(d) + 100 * get_group_id(d) + 10000 * get_local_size(d) + get_global_size(d) * get_num_groups(d);','global uint *o, global const uint *a')
    if opencl:
        for T in('double','double4'):
            for f in 'sqrt fabs floor sin exp round'.split(): simple(f,T,1)
            kern('o[i] = a[i] * 1.1 + 1.0 / (fabs(b[i]) + 0.1) - fmax(a[i], b[i]);', f'global {T} *o, global const {T} *a, global const {T} *b')
        kern('o[i] = shuffle(a[i], b[i]); p[i] = shuffle2(a[i], c[i], b[i]);','global float4 *o, global float4 *p, global const float4 *a, global const uint4 *b, global const float4 *c')
        kern('o[i] = as_uchar4(a[i]).zyxw; p[i] = as_ushort2(a[i]).yx; q[i] = as_long(b[i]);','global uchar4 *o, global ushort2 *p, global long *q, global const int *a, global const float2 *b')
    return k


I=['int','uint']; VT=['int4','uint4','int2','uint3','float4']
def ri(a,b): return rnd.randint(a,b)
class G:
    def __init__(s): s.v=[]; s.n=0; s.d=0; s.loop=0; s.sw=0; s.ind=1; s.out=[]; s.funcs=[]; s.ro=set()
    def nm(s,p='v'): s.n+=1; return f'{p}{s.n}'
    def of(s,t): return [n for n,x in s.v if x==t]
    def pick(s,t):
        c=s.of(t); return rnd.choice(c) if c else None
    def ex(s,t,d=0):
        if t=='float': return s.fl(d)
        if t in VT: return s.vec(t,d)
        c=rnd.random()
        if d>3 or c<.18:
            v=s.pick(t) if rnd.random()<.75 else None
            if v: return v
            v=s.pick('uint' if t=='int' else 'int')
            if v and rnd.random()<.5: return f'({t}){v}' if rnd.random()<.5 else f'as_{t}({v})'
            return str(ri(-9,30)) if t=='int' else f'{ri(0,99)}u'
        if c<.5:
            o=rnd.choice("+-*&|^+-"); x=s.ex(t,d+1); y=s.ex(rnd.choice([t,t,"int"]) if t=="uint" else t,d+1)
            return f'as_int(as_uint({x}) {o} as_uint({y}))' if t=='int' and o in '+-*' else f'({x} {o} {y})'
        if c<.56: return f'({s.ex(t,d+1)} {rnd.choice(["<<",">>"])} ({s.ex("int",d+1)} & 15))'
        if c<.62:
            if t=='uint': return f'({s.ex(t,d+1)} {rnd.choice("/%")} (({s.ex("uint",d+1)} & 31u) + 1u))'
            return f'(({s.ex(t,d+1)} & 0xffff) {rnd.choice("/%")} (({s.ex("int",d+1)} & 31) + 1))'
        if c<.70: return f'({s.cond(d+1)} ? {s.ex(t,d+1)} : {s.ex(t,d+1)})'
        if c<.74: return f'~({s.ex(t,d+1)})' if t=='int' else f'{rnd.choice("~-")}({s.ex(t,d+1)})'
        if c<.80: return f'{rnd.choice(["max","min"])}({s.ex(t,d+1)}, {s.ex(t,d+1)})' if rnd.random()<.7 else f'abs_diff({s.ex(t,d+1)}, {s.ex(t,d+1)})' if t=='uint' else f'clamp({s.ex(t,d+1)}, -50, 77)'
        if c<.88:
            vs=[x for x in s.v if x[1] in VT and x[1].startswith(t)]
            if vs: n,vt=rnd.choice(vs); w=int(vt[-1]); return f'{n}.{rnd.choice("xyzw"[:w])}'
        if c<.93:
            a=s.pick('A'+t)
            if a: return f'{a}[({s.ex("int",d+1)}) & 7]'
        if c<.96 and s.pick('S'): return f'{s.pick("S")}.{"i" if t=="int" else "u"}' if rnd.random()<.6 else (f'{s.pick("S")}.a[({s.ex("int",d+1)}) & 3]' if t=='int' else f'{s.pick("S")}.v.{rnd.choice("xy")}')
        pure=[f for f in s.funcs if not any(p[0]=='*' for p in f[2])]
        if pure: return s.call(rnd.choice(pure),t,d)
        return f'(({t})({s.cond(d+1)}))'
    def call(s,f,t,d):
        n,rt,ps=f; a=[]
        for p in ps:
            if p[0]=='*':
                c=[n for n in s.of('A'+p[1:]) if n not in ('tab','utab')]; v=rnd.choice(c) if c else None
                if not v: return '3' if t=='int' else '3u'
                a.append(v)
            else: a.append(s.ex(p,d+2))
        c=f'{n}({", ".join(a)})'
        return c if rt==t else f'({t}){c}'
    def fl(s,d):
        c=rnd.random()
        if d>3 or c<.3:
            v=s.pick('float'); return v if v and rnd.random()<.8 else f'{ri(-20,20)}.0f'
        if c<.5: return f'({s.fl(d+1)} {rnd.choice("+-")} {s.fl(d+1)})'
        if c<.6: return f'({s.fl(d+1)} * {ri(-3,3)}.0f)'
        if c<.7: return f'({s.cond(d+1)} ? {s.fl(d+1)} : {s.fl(d+1)})'
        if c<.8: return f'(float)({s.ex("int",d+1)} & 255)'
        if c<.9: return f'{rnd.choice(["fmax","fmin"])}({s.fl(d+1)}, {s.fl(d+1)})'
        v=s.pick('float4')
        return f'{v}.{rnd.choice("xyzw")}' if v else f'fabs({s.fl(d+1)})'
    def vec(s,t,d):
        b=t[:-1]; w=int(t[-1]); c=rnd.random()
        if b=='float':
            if d>2 or c<.4: v=s.pick(t); return v if v and rnd.random()<.7 else f'(float4)({", ".join(s.fl(d+2) for _ in range(4))})'
            if c<.6: return f'({s.vec(t,d+1)} {rnd.choice("+-")} {s.vec(t,d+1) if rnd.random()<.7 else s.fl(d+1)})'
            if c<.7: return f'({s.vec(t,d+1)} * {ri(-3,3)}.0f)'
            v=s.pick(t); return f'{v}.{"".join(rnd.choice("xyzw") for _ in range(4))}' if v else f'fabs({s.vec(t,d+1)})'
        if d>2 or c<.35:
            v=s.pick(t)
            if v and rnd.random()<.7: return v if rnd.random()<.5 else f'{v}.{"".join(rnd.choice("xyzw"[:w]) for _ in range(w))}'
            return f'({t})({", ".join(s.ex(b,d+2) for _ in range(w if rnd.random()<.8 else 1))})'
        if c<.7:
            o=rnd.choice("+-*&|^"); x=s.vec(t,d+1); sc=rnd.random()>.7; y=s.vec(t,d+1) if not sc else "("+b+")("+s.ex(b,d+1)+")"
            return f'as_{t}(as_u{t}({x}) {o} as_u{b if sc else t}({y}))' if b=='int' and o in '+-*' else f'({x} {o} {y})'
        if c<.8: return f'({s.vec(t,d+1)} {rnd.choice(["<<",">>"])} ({s.vec(t,d+1)} & ({t})(15)))'
        if c<.9: return f'convert_{t}({s.vec(t,d+1)} {rnd.choice(["<",">","==","!=","<=",">="])} {s.vec(t,d+1)})'
        return f'{rnd.choice(["max","min"])}({s.vec(t,d+1)}, {s.vec(t,d+1)})'
    def cond(s,d=0):
        c=rnd.random()
        if c<.55 or d>3: t=rnd.choice(I+['float']); return f'({s.ex(t,d+1)} {rnd.choice(["<",">","==","!=","<=",">="])} {s.ex(t,d+1)})'
        if c<.8: return f'({s.cond(d+1)} {rnd.choice(["&&","||"])} {s.cond(d+1)})'
        if c<.9: return f'!{s.cond(d+1)}'
        return s.ex('int',d+1)
    def lv(s,t):
        c=[n for n,x in s.v if x==t and n not in s.ro]; return rnd.choice(c) if c else None
    def w(s,x): s.out.append('    '*s.ind+x)
    def decl(s):
        t=rnd.choice(I+I+VT+['float','Aint','Auint','S']); n=s.nm()
        if t[0]=='A': b=t[1:]; s.w(f'{b} {n}[8] = {{ {", ".join(s.ex(b,2) for _ in range(ri(1,8)))} }};')
        elif t=='S': s.w(f'S {n} = {{ {s.ex("int",2)}, {{ {s.ex("int",2)}, {s.ex("int",2)} }}, {s.ex("uint",2)}, {s.vec("uint2",9) if 0 else "(uint2)("+s.ex("uint",2)+", "+s.ex("uint",2)+")"} }};')
        elif t=='float': s.w(f'float {n} = floor(clamp({s.fl(0)}, -1000.0f, 1000.0f));')
        elif t=='float4': s.w(f'float4 {n} = floor(clamp({s.vec(t,0)}, -1000.0f, 1000.0f));')
        else: s.w(f'{t} {n} = {s.ex(t)};')
        s.v.append((n,t))
    def assign(s):
        t=rnd.choice(I+I+VT+['float','Aint','Auint','S']); n=s.lv(t)
        if not n: return s.decl()
        op=rnd.choice(['=','=','+=','-=','^=','|=','&=','*=']) if 'uint' in t else rnd.choice(['=','=','^=','|=','&='])
        if t in I:
            s.w(f'{n} {op} {s.ex(t)};' if rnd.random()<.85 or t=='int' else f'{n}{rnd.choice(["++","--"])};' if rnd.random()<.5 else f'{rnd.choice(["++","--"])}{n};')
        elif t in('float','float4'): s.w(f'{n} = floor(clamp({s.ex(t)}, -1000.0f, 1000.0f));')
        elif t in VT:
            if rnd.random()<.5: s.w(f'{n} {op} {s.vec(t,0)};')
            else:
                w=int(t[-1]); c=rnd.sample('xyzw'[:w],ri(1,min(2,w))); b=t[:-1]
                s.w(f'{n}.{"".join(c)} {op} {s.ex(b,1) if len(c)==1 else "("+b+"2)("+s.ex(b,2)+", "+s.ex(b,2)+")"};')
        elif t[0]=='A': s.w(f'{n}[({s.ex("int",2)}) & 7] {op} {s.ex(t[1:],1)};')
        else: s.w(rnd.choice([f'{n}.i {op} {s.ex("int")};',f'{n}.a[({s.ex("int",2)}) & 1] {op} {s.ex("int")};',f'{n}.v.y += {s.ex("uint")};',f'{n}.u *= {s.ex("uint")};']))
    def block(s,k):
        m=len(s.v); s.ind+=1; s.d+=1
        for _ in range(k): s.stmt()
        s.ind-=1; s.d-=1; del s.v[m:]
    def stmt(s):
        c=rnd.random()
        if s.d>4: c*=.5
        if c<.18: s.decl()
        elif c<.5: s.assign()
        elif c<.64:
            u=s.lv('uint'); s.w(f'if ((({u}{rnd.choice(["++","--"])} & 3u) == 1u) {rnd.choice(["&&","||"])} {s.cond()}) {{' if u and rnd.random()<.3 else f'if ({s.cond()}) {{'); s.block(ri(1,3))
            if rnd.random()<.5: s.w('} else {'); s.block(ri(1,3))
            s.w('}')
        elif c<.80:
            i=s.nm('i'); n=ri(1,6); k=rnd.random(); L=s.loop; W=s.sw
            if s.loop>=3: return s.assign()
            s.loop+=1; s.sw=0
            if k<.6:
                s.v.append((i,'int')); s.ro.add(i); s.w(f'for (int {i} = 0; {i} < {n}; {rnd.choice([i+"++","++"+i,i+" += 2"])}) {{'); s.block(ri(1,4)); s.w('}'); s.v.pop()
            else:
                s.w(f'int {i} = {n};'); s.v.append((i,'int')); s.ro.add(i)
                if k<.8: s.w(f'while ({i}-- > 0 && {s.cond(2)}) {{'); s.block(ri(1,3)); s.w('}')
                else: s.w('do {'); s.block(ri(1,3)); s.w(f'}} while (--{i} > 0 || ({i} > -2 && {s.cond(3)}));')
            s.loop=L; s.sw=W
        elif c<.88:
            W=s.sw; s.sw=1; s.w(f'switch ({s.ex(rnd.choice(I))} & 7) {{'); ks=rnd.sample(range(8),ri(1,5)); dflt=ri(-1,len(ks))
            for j,k in enumerate(ks):
                if j==dflt: s.w('default:'); s.block(ri(1,2)); s.w('    break;') if rnd.random()<.6 else 0
                s.w(f'case {k}: {{'); s.block(ri(0,2)); s.w('}')
                if rnd.random()<.7: s.w('    break;')
            s.w('}'); s.sw=W
        elif c<.93 and (s.loop or s.sw):
            s.w(f'if ({s.cond(1)}) {rnd.choice(["break","continue"]) if s.loop else "break"};')
        elif c<.95 and s.ret: s.w(f'if ({s.cond(1)}) return {s.ret()};')
        elif s.funcs and rnd.random()<.7: f=rnd.choice(s.funcs); s.w(s.call(f,f[1],0)+';')
        else: s.assign()

TY='typedef struct { int i; int a[4]; uint u; uint2 v; } S;\nconstant int tab[8] = { 3, -1, 4, 1, -5, 9, 2, 6 };\nconstant uint utab[8] = { 1, 2, 4, 8, 16, 32 };\n'

def random_file(seed, kernels):
    rnd.seed(seed)
    out = [TY]
    for k in range(kernels):
        mine=[]
        for q in range(ri(0,3)):
            g=G(); g.funcs=list(mine); rt=rnd.choice(I); ps=[]; sig=[]
            for z in range(ri(1,4)):
                t=rnd.choice(I+['int4','float','*int','*uint']); n=g.nm('p'); ps.append(t)
                if t[0]=='*': sig.append(f'{t[1:]} *{n}'); g.v.append((n,'A'+t[1:]))
                else: sig.append(f'{t} {n}'); g.v.append((n,t))
            g.v+=[('tab','Aint'),('utab','Auint')]; g.ro|={'tab','utab'}
            g.ret=lambda g=g,rt=rt: g.ex(rt,2)
            for _ in range(ri(1,5)): g.stmt()
            nm=f'f{k}_{q}'; out.append(f'static {rt} {nm}({", ".join(sig)}) {{\n'+'\n'.join(g.out)+f'\n    return {g.ex(rt)};\n}}'); mine.append((nm,rt,ps))
        g=G(); g.funcs=mine; g.ret=lambda: ''
        g.v=[('n','int'),('m','uint'),('x','int'),('y','uint'),('z','float'),('tab','Aint'),('utab','Auint')]; g.ro={'tab','utab','n'}
        loc=rnd.random()<.4
        if loc: g.ret=None
        for _ in range(ri(4,10)): g.stmt()
        ends=[]
        for n,t in g.v:
            if t=='int': ends.append(f'h = h * 31 + (uint){n};')
            elif t=='uint': ends.append(f'h = h * 31 + {n};')
            elif t=='float': ends.append(f'h = h * 31 + (uint)(int){n};')
            elif t in VT: ends.append(f'h = h * 31 + '+' * 7 + '.join((f'(uint){n}.{c}' if t!='float4' else f'(uint)(int){n}.{c}') for c in 'xyzw'[:int(t[-1])])+';')
            elif t[0]=='A': ends.append(f'for (int q = 0; q < 8; q++) h = h * 31 + (uint){n}[q];')
            elif t=='S': ends.append(f'h = h * 31 + (uint){n}.i + {n}.u * 5 + (uint){n}.a[0] * 7 + (uint){n}.a[1] * 11 + {n}.v.x * 13 + {n}.v.y;')
        pre=['int x = a[i];','uint y = b[i];','float z = floor(c[i] * 8.0f);']
        lp=''
        if loc:
            lp=', local uint *t'; ends.append('int l = get_local_id(0); t[l] = h; barrier(CLK_LOCAL_MEM_FENCE); h += t[(l + 5) % (int)get_local_size(0)] * 3; barrier(CLK_LOCAL_MEM_FENCE); t[l ^ 1] = h; barrier(CLK_LOCAL_MEM_FENCE); h ^= t[l];')
        out.append(f'kernel void k{k}(global uint *o, global const int *a, global const uint *b, global const float *c{lp}, int n, uint m) {{\n    int i = get_global_id(0); uint h = 0;\n    '+'\n    '.join(pre)+'\n'+'\n'.join(x for x in g.out)+'\n    '+'\n    '.join(ends)+'\n    o[i] = h;\n}')
    return '\n'.join(out) + '\n'


left_out = []


def run(gpucc, host, base, targets):
    """Compiles, checks and runs one file. Returns what is wrong, or None."""
    for t in TARGETS:
        if os.path.exists(f'{base}.{t}.spv'): os.remove(f'{base}.{t}.spv')
    for t in targets:
        spv = f'{base}.{t}.spv'
        p = subprocess.run([gpucc, f'--target=spirv-{t}', base + '.cl', '-o', spv], capture_output=True, text=True, timeout=60)
        if p.returncode: return f'{t}: does not compile\n{p.stderr[:1500]}'
        if shutil.which('spirv-val'):
            p = subprocess.run(['spirv-val', '--target-env', TARGETS[t], spv], capture_output=True, text=True)
            if p.returncode: return f'{t}: not valid\n{p.stderr[:1500]}'
    try: p = subprocess.run([host, base + '.cl', base], capture_output=True, text=True, errors='replace', timeout=600)
    except subprocess.TimeoutExpired: return 'the host takes more than ten minutes'
    if p.returncode < 0:
        alone = subprocess.run([host, base + '.cl', base + '.nothing'], capture_output=True, timeout=600)
        if alone.returncode < 0 and ('fragile' in base or 'random' in base):
            print(f'{base}: left out, the driver crashes on the source, without gpucc')
            left_out.append(base)
            return None
        return f'the host crashes with signal {-p.returncode}' + (', also without the modules of gpucc' if alone.returncode < 0 else '')
    if p.returncode == 77: sys.exit('no OpenCL device to compare with')
    if p.returncode: return p.stdout[-3000:] + p.stderr[-1000:]
    print(f'{base}: {p.stdout.strip().splitlines()[-1]}')


def main():
    if len(sys.argv) not in (5, 6): sys.exit(__doc__)
    gpucc, host, d = sys.argv[1], sys.argv[2], sys.argv[-1]
    os.makedirs(d, exist_ok=True)
    files = []
    def add(name, text, targets):
        open(f'{d}/{name}.cl', 'w').write(text)
        files.append((f'{d}/{name}', targets))
    if sys.argv[3] == 'builtins':
        # Mesa 25.2 on the processor crashes when it compiles these itself, so they have files of their own.
        fragile = ('sin(', 'cos(', 'half_cos(', 'sincos(', 'exp10(', 'frexp(')
        for kind, targets in (('cl', ['opencl']), ('all', ['vulkan', 'opengl'])):
            all_of_them = builtin_kernels(kind == 'cl')
            groups = {'double': [k for k in all_of_them if 'double' in k]}
            rest = [k for k in all_of_them if 'double' not in k]
            groups['fragile'] = [k for k in rest if any(' ' + f in k or '=' + f in k for f in fragile)]
            rest = [k for k in rest if k not in groups['fragile']]
            for i in range(0, len(rest), 90): groups[f'{i // 90:02d}'] = rest[i:i + 90]
            for name, k in groups.items():
                if k: add(f'{kind}_{name}', '\n'.join(k) + '\n', targets)
    else:
        for seed in range(int(sys.argv[3]), int(sys.argv[3]) + int(sys.argv[4])): add(f'random{seed}', random_file(seed, 4), list(TARGETS))
    with ThreadPoolExecutor(os.cpu_count() or 1) as pool: wrong = list(pool.map(lambda f: (f[0], run(gpucc, host, *f)), files))
    wrong = [w for w in wrong if w[1]]
    for name, text in wrong: print(f'\n{name}: {text}')
    print(f'{len(files)} files, {len(wrong)} wrong, {len(left_out)} left out')
    sys.exit(bool(wrong) or len(left_out) > max(1, len(files) // 4))


if __name__ == '__main__': main()
