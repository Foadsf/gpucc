#ifndef _GPUCC_STREAMS
#define _GPUCC_STREAMS
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iterator>
#include <string>
#include <string_view>

// Small streams of char on top of <cstdio>: a file or a string. There are no formats except the usual ones, and no locales.
namespace std {
typedef ptrdiff_t streamsize;
typedef ptrdiff_t streamoff;
typedef ptrdiff_t streampos;
inline namespace __gpucc {
class ios_base {
public:
    typedef unsigned openmode;
    typedef unsigned iostate;
    enum seekdir { beg = SEEK_SET, cur = SEEK_CUR, end = SEEK_END };
    static constexpr openmode in = 1, out = 2, binary = 4, trunc = 8, app = 16, ate = 32;
    static constexpr iostate goodbit = 0, eofbit = 1, failbit = 2, badbit = 4;
};
class ios : public ios_base {
protected:
    FILE*    f;
    string   s;             // without a file: the text
    size_t   at;            // and where to read
    iostate  st;
    bool     own;
    ios() : f(nullptr), at(0), st(goodbit), own(false) {}
    void open_as(const char* name, openmode m) {
        const char* how = m & in ? (m & trunc ? "w+b" : m & app ? "a+b" : m & out ? "r+b" : "rb") : m & app ? "ab" : "wb";
        close();
        f = fopen(name, how);
        own = f != nullptr;
        if (f && (m & ate)) fseek(f, 0, SEEK_END);
        st = f ? goodbit : failbit;
    }
    ~ios() { close(); }
public:
    ios(const ios&) = delete;
    ios& operator=(const ios&) = delete;
    void close() { if (own && f && fclose(f) != 0) st |= failbit; f = nullptr; own = false; }
    bool good() const { return st == goodbit; }
    bool eof() const { return (st & eofbit) != 0; }
    bool fail() const { return (st & (failbit | badbit)) != 0; }
    bool bad() const { return (st & badbit) != 0; }
    iostate rdstate() const { return st; }
    void clear(iostate to = goodbit) { st = to; }
    void setstate(iostate more) { st |= more; }
    explicit operator bool() const { return !fail(); }
    bool operator!() const { return fail(); }
};

class istream : public ios {
    streamsize got;
protected:
    istream() : got(0) {}
public:
    int __next() { if (f) return getc(f); return at < s.size() ? (unsigned char)s[at++] : EOF; }
    int peek() { if (!good()) return EOF; if (f) { const int c = getc(f); if (c != EOF) ungetc(c, f); else st |= eofbit; return c; } if (at < s.size()) return (unsigned char)s[at]; st |= eofbit; return EOF; }
    int get() { const int c = good() ? __next() : EOF; got = c != EOF; if (c == EOF) st |= eofbit | failbit; return c; }
    istream& get(char& c) { const int x = get(); if (x != EOF) c = (char)x; return *this; }
    istream& unget() { st &= ~eofbit; if (f) fseek(f, -1, SEEK_CUR); else if (at) at--; return *this; }
    istream& ignore(streamsize n = 1, int until = EOF) { while (n-- > 0) { const int c = __next(); if (c == EOF) { st |= eofbit; break; } if (c == until) break; } return *this; }
    istream& read(char* p, streamsize n) {
        got = 0;
        if (!good()) { st |= failbit; return *this; }
        if (f) got = (streamsize)fread(p, 1, (size_t)n, f);
        else { got = n < (streamsize)(s.size() - at) ? n : (streamsize)(s.size() - at); memcpy(p, s.data() + at, (size_t)got); at += (size_t)got; }
        if (got < n) st |= eofbit | failbit;
        return *this;
    }
    streamsize gcount() const { return got; }
    streampos tellg() { return fail() ? -1 : f ? ftell(f) : (streampos)at; }
    istream& seekg(streamoff to, seekdir from = beg) {
        st &= ~eofbit;
        if (fail()) return *this;
        if (f) { if (fseek(f, to, (int)from) != 0) st |= failbit; return *this; }
        const streamoff p = (from == beg ? 0 : from == cur ? (streamoff)at : (streamoff)s.size()) + to;
        if (p < 0 || p > (streamoff)s.size()) st |= failbit; else at = (size_t)p;
        return *this;
    }
    // The next word, without the white space in front of it
    bool __word(string& w) {
        w.clear();
        if (!good()) { st |= failbit; return false; }
        int c;
        do c = __next(); while (c == ' ' || (c >= '\t' && c <= '\r'));
        for (; c != EOF && c != ' ' && !(c >= '\t' && c <= '\r'); c = __next()) w.push_back((char)c);
        if (c == EOF) st |= eofbit; else if (f) ungetc(c, f); else at--;
        if (w.empty()) st |= failbit;
        return !w.empty();
    }
    // The characters that can belong to a number
    bool __digits(string& w, bool real) {
        w.clear();
        if (!good()) { st |= failbit; return false; }
        int c;
        do c = __next(); while (c == ' ' || (c >= '\t' && c <= '\r'));
        for (; (c >= '0' && c <= '9') || ((c == '-' || c == '+') && (w.empty() || (real && (w.back() | 32) == 'e'))) || (real && (c == '.' || ((c | 32) == 'e' && !w.empty()))); c = __next()) w.push_back((char)c);
        if (c == EOF) st |= eofbit; else if (f) ungetc(c, f); else at--;
        if (w.empty()) st |= failbit;
        return !w.empty();
    }
    istream& operator>>(string& w) { __word(w); return *this; }
    istream& operator>>(char& c) { int x; do x = good() ? __next() : EOF; while (x == ' ' || (x >= '\t' && x <= '\r')); if (x == EOF) st |= eofbit | failbit; else c = (char)x; return *this; }
    template <class T> istream& __integer(T& v) {
        string w;
        if (!__digits(w, false)) { v = 0; return *this; }
        errno = 0;
        char* e;
        if constexpr (is_signed<T>::value) { const long long x = strtoll(w.c_str(), &e, 10); v = (T)x; if (errno || (long long)v != x) st |= failbit; }
        else { const unsigned long long x = strtoull(w.c_str(), &e, 10); v = (T)x; if (errno || (unsigned long long)v != x) st |= failbit; }
        if (e == w.c_str()) st |= failbit;
        return *this;
    }
    istream& operator>>(short& v) { return __integer(v); }
    istream& operator>>(unsigned short& v) { return __integer(v); }
    istream& operator>>(int& v) { return __integer(v); }
    istream& operator>>(unsigned& v) { return __integer(v); }
    istream& operator>>(long& v) { return __integer(v); }
    istream& operator>>(unsigned long& v) { return __integer(v); }
    istream& operator>>(long long& v) { return __integer(v); }
    istream& operator>>(unsigned long long& v) { return __integer(v); }
    istream& operator>>(double& v) { string w; v = 0; if (__digits(w, true)) { char* e; v = strtod(w.c_str(), &e); if (e == w.c_str()) st |= failbit; } return *this; }
    istream& operator>>(float& v) { double d; *this >> d; v = (float)d; return *this; }
};
inline istream& getline(istream& in, string& line, char until = '\n') {
    line.clear();
    if (!in.good()) { in.setstate(ios::failbit); return in; }
    int c;
    bool any = false;
    while ((c = in.__next()) != EOF) { any = true; if (c == (unsigned char)until) return in; line.push_back((char)c); }
    in.setstate(any ? ios::eofbit : ios::eofbit | ios::failbit);
    return in;
}

class ostream : public ios {
protected:
    ostream() {}
public:
    ostream& write(const char* p, streamsize n) { if (fail()) return *this; if (!f) s.append(p, (size_t)n); else if (fwrite(p, 1, (size_t)n, f) != (size_t)n) st |= badbit; return *this; }
    ostream& put(char c) { return write(&c, 1); }
    ostream& flush() { if (f && fflush(f) != 0) st |= badbit; return *this; }
    streampos tellp() { return fail() ? -1 : f ? ftell(f) : (streampos)s.size(); }
    ostream& operator<<(const char* p) { return write(p, (streamsize)strlen(p)); }
    ostream& operator<<(const string& v) { return write(v.data(), (streamsize)v.size()); }
    ostream& operator<<(string_view v) { return write(v.data(), (streamsize)v.size()); }
    ostream& operator<<(char c) { return put(c); }
    ostream& operator<<(bool v) { return put(v ? '1' : '0'); }
    ostream& operator<<(int v) { return *this << to_string(v); }
    ostream& operator<<(unsigned v) { return *this << to_string(v); }
    ostream& operator<<(long v) { return *this << to_string(v); }
    ostream& operator<<(unsigned long v) { return *this << to_string(v); }
    ostream& operator<<(long long v) { return *this << to_string(v); }
    ostream& operator<<(unsigned long long v) { return *this << to_string(v); }
    ostream& operator<<(double v) { char t[40]; snprintf(t, sizeof t, "%g", v); return *this << (const char*)t; }
    ostream& operator<<(const void* p) { char t[24]; snprintf(t, sizeof t, "%p", p); return *this << (const char*)t; }
    ostream& operator<<(ostream& (*how)(ostream&)) { return how(*this); }
};
inline ostream& endl(ostream& o) { o.put('\n'); return o.flush(); }
inline ostream& flush(ostream& o) { return o.flush(); }

template <class T> class istreambuf_iterator {
    istream* in;
    int      c;
public:
    typedef input_iterator_tag iterator_category;
    typedef T value_type;
    typedef ptrdiff_t difference_type;
    typedef T* pointer;
    typedef T reference;
    istreambuf_iterator() noexcept : in(nullptr), c(EOF) {}
    istreambuf_iterator(istream& i) : in(&i), c(i.fail() ? EOF : i.__next()) {}
    T operator*() const { return (T)c; }
    istreambuf_iterator& operator++() { c = in->__next(); return *this; }
    bool operator==(const istreambuf_iterator& o) const { return (c == EOF) == (o.c == EOF); }
    bool operator!=(const istreambuf_iterator& o) const { return !(*this == o); }
};
}
}
#endif
