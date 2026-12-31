#ifndef _GPUCC_TABLE
#define _GPUCC_TABLE
#include <cstddef>
#include <cstdint>
#include <functional>
#include <initializer_list>
#include <iterator>
#include <new>
#include <utility>

// The hash table of <unordered_map> and <unordered_set>. All elements are in one list, those of a bucket side by side, and
// a bucket points to what is in front of its first one.
namespace std {
struct __link { __link* next; };
template <class V> struct __table_node : __link { size_t h; V v; template <class... A> explicit __table_node(A&&... a) : __link(), h(0), v(std::forward<A>(a)...) {} };

inline namespace __gpucc {
template <class V, class T> class __table_iterator {
public:
    __link* n;
    typedef ptrdiff_t difference_type;
    typedef V value_type;
    typedef T* pointer;
    typedef T& reference;
    typedef forward_iterator_tag iterator_category;
    __table_iterator() : n(nullptr) {}
    explicit __table_iterator(__link* m) : n(m) {}
    operator __table_iterator<V, const V>() const { return __table_iterator<V, const V>(n); }
    T& operator*() const { return ((__table_node<V>*)n)->v; }
    T* operator->() const { return &((__table_node<V>*)n)->v; }
    __table_iterator& operator++() { n = n->next; return *this; }
    __table_iterator operator++(int) { __table_iterator r = *this; n = n->next; return r; }
};
template <class V, class T, class U> bool operator==(const __table_iterator<V, T>& a, const __table_iterator<V, U>& b) { return a.n == b.n; }
template <class V, class T, class U> bool operator!=(const __table_iterator<V, T>& a, const __table_iterator<V, U>& b) { return a.n != b.n; }

struct __key_first { template <class P> const auto& operator()(const P& p) const { return p.first; } };
struct __key_itself { template <class P> const P& operator()(const P& p) const { return p; } };

template <class K, class V, class Get, class Hash, class Same, bool Many, bool Fixed> class __table {
    typedef __table_node<V> node;
    __link   front;         // front.next: the first element
    __link** b;
    size_t   n;
    unsigned bits;          // 1 << bits buckets, 0: none yet
    Hash     hash_;
    Same     same;
    static const K& key(const __link* m) { return Get()(((const node*)m)->v); }
    size_t mixed(const K& k) const { return (size_t)((uint64_t)hash_(k) * 0x9e3779b97f4a7c15u); }
    size_t bucket_of(size_t h) const { return h >> (64 - bits); }
    size_t bucket_of(const __link* m) const { return bucket_of(((const node*)m)->h); }
    void start() { front.next = nullptr; b = nullptr; n = 0; bits = 0; }
    void take(__table& o) { front = o.front; b = o.b; n = o.n; bits = o.bits; if (front.next) b[bucket_of(front.next)] = &front; o.start(); }
    void hang(node* m) {        // in the list, behind an equal one or at the front of its bucket
        const size_t i = bucket_of(m->h);
        if (!b[i]) { m->next = front.next; front.next = m; if (m->next) b[bucket_of(m->next)] = m; b[i] = &front; return; }
        __link* q = b[i];
        if (Many) for (__link* e = q->next; e && bucket_of(e) == i; e = e->next) if (((node*)e)->h == m->h && same(key(e), key(m))) { q = e; break; }
        m->next = q->next; q->next = m;
        if (m->next && q != b[i] && bucket_of(m->next) != i) b[bucket_of(m->next)] = m;
    }
    void resize_to(unsigned to) {
        __link** a = new __link*[(size_t)1 << to]();
        delete[] b;
        b = a; bits = to;
        __link* m = front.next;
        front.next = nullptr;
        while (m) { __link* q = m->next; hang((node*)m); m = q; }
    }
    node* add(node* m, size_t h) {
        m->h = h;
        if (!bits || n >= (size_t)1 << bits) resize_to(bits ? bits + 1 : 3);
        hang(m);
        n++;
        return m;
    }
    __link* look(const K& k, size_t h) const {
        if (!n) return nullptr;
        const size_t i = bucket_of(h);
        if (!b[i]) return nullptr;
        for (__link* m = b[i]->next; m && bucket_of(m) == i; m = m->next) if (((node*)m)->h == h && same(key(m), k)) return m;
        return nullptr;
    }
    void copy(const __table& o) { reserve(o.n); __link* last = &front; for (__link* m = o.front.next; m; m = m->next) { node* c = new node(((node*)m)->v); c->h = ((node*)m)->h; c->next = nullptr; last->next = c; if (!b[bucket_of(c)]) b[bucket_of(c)] = last; last = c; n++; } }
public:
    typedef K key_type;
    typedef V value_type;
    typedef size_t size_type;
    typedef ptrdiff_t difference_type;
    typedef Hash hasher;
    typedef V& reference;
    typedef const V& const_reference;
    typedef __table_iterator<V, const V> const_iterator;
    typedef __table_iterator<V, typename conditional<Fixed, const V, V>::type> iterator;
    __table() : hash_(), same() { start(); }
    __table(const __table& o) : hash_(o.hash_), same(o.same) { start(); __table t; if (o.n) { t.bits_from(o); t.copy(o); take(t); } }
    __table(__table&& o) noexcept : hash_(o.hash_), same(o.same) { start(); take(o); }
    ~__table() { clear(); delete[] b; }
    __table& operator=(const __table& o) { if (this != &o) { __table t(o); *this = std::move(t); } return *this; }
    __table& operator=(__table&& o) noexcept { if (this != &o) { clear(); delete[] b; take(o); } return *this; }
    void bits_from(const __table& o) { resize_to(o.bits); }
    void swap(__table& o) noexcept { __table t(std::move(o)); o = std::move(*this); *this = std::move(t); }
    void clear() noexcept { __link* m = front.next; while (m) { __link* q = m->next; delete (node*)m; m = q; } front.next = nullptr; n = 0; for (size_t i = 0; bits && i < (size_t)1 << bits; i++) b[i] = nullptr; }
    void reserve(size_t k) { unsigned to = 3; while (((size_t)1 << to) < k) to++; if (to > bits) resize_to(to); }
    void rehash(size_t k) { reserve(k); }
    size_t bucket_count() const noexcept { return bits ? (size_t)1 << bits : 0; }
    size_t size() const noexcept { return n; }
    bool empty() const noexcept { return n == 0; }
    iterator begin() noexcept { return iterator(front.next); }
    iterator end() noexcept { return iterator(nullptr); }
    const_iterator begin() const noexcept { return const_iterator(front.next); }
    const_iterator end() const noexcept { return const_iterator(nullptr); }
    const_iterator cbegin() const noexcept { return begin(); }
    const_iterator cend() const noexcept { return end(); }
    iterator find(const K& k) { return iterator(n ? look(k, mixed(k)) : nullptr); }
    const_iterator find(const K& k) const { return const_iterator(n ? look(k, mixed(k)) : nullptr); }
    size_t count(const K& k) const { size_t c = 0; for (__link* m = n ? look(k, mixed(k)) : nullptr; m && same(key(m), k); m = m->next) { c++; if (!Many) break; } return c; }
    __link* __behind(__link* m) const { const K& k = key(m); do m = m->next; while (Many && m && same(key(m), k)); return m; }
    pair<iterator, iterator> equal_range(const K& k) { __link* m = n ? look(k, mixed(k)) : nullptr; return pair<iterator, iterator>(iterator(m), iterator(m ? __behind(m) : nullptr)); }
    pair<const_iterator, const_iterator> equal_range(const K& k) const { __link* m = n ? look(k, mixed(k)) : nullptr; return pair<const_iterator, const_iterator>(const_iterator(m), const_iterator(m ? __behind(m) : nullptr)); }
    template <class... A> pair<iterator, bool> __emplace(A&&... a) {
        node* m = new node(std::forward<A>(a)...);
        const size_t h = mixed(key(m));
        if (__link* q = Many ? nullptr : look(key(m), h)) { delete m; return pair<iterator, bool>(iterator(q), false); }
        return pair<iterator, bool>(iterator(add(m, h)), true);
    }
    template <class... A> pair<iterator, bool> __with_key(const K& k, A&&... a) {     // makes something only if the key is new
        const size_t h = mixed(k);
        if (__link* q = Many ? nullptr : look(k, h)) return pair<iterator, bool>(iterator(q), false);
        return pair<iterator, bool>(iterator(add(new node(std::forward<A>(a)...), h)), true);
    }
    iterator erase(const_iterator at) {
        __link* m = at.n;
        const size_t i = bucket_of(m);
        __link* q = b[i];
        while (q->next != m) q = q->next;
        __link* after = m->next;
        q->next = after;
        const bool last = !after || bucket_of(after) != i;
        if (last && after) b[bucket_of(after)] = q;
        if (last && b[i] == q) b[i] = nullptr;
        delete (node*)m;
        n--;
        return iterator(after);
    }
    size_t erase(const K& k) { __link* m = n ? look(k, mixed(k)) : nullptr; if (!m) return 0; __link* e = __behind(m); size_t c = 0; while (m != e) { m = erase(const_iterator(m)).n; c++; } return c; }
};
}
}
#endif
