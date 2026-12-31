#ifndef _GPUCC_TREE
#define _GPUCC_TREE
#include <cstddef>
#include <functional>
#include <initializer_list>
#include <iterator>
#include <new>
#include <utility>

// The search tree of <map> and <set>: a treap, that is a tree in the order of the keys whose nodes have random priorities
// that get smaller on the way down. This keeps it flat.
namespace std {
struct __node { __node *left, *right, *up; unsigned rank; };
inline __node* __first(__node* n) { while (n->left) n = n->left; return n; }
// The end of the tree is a node whose left child is the root.
inline __node* __next(__node* n) { if (n->right) return __first(n->right); while (n == n->up->right) n = n->up; return n->up; }
inline __node* __prev(__node* n) { if (n->left) { n = n->left; while (n->right) n = n->right; return n; } while (n == n->up->left) n = n->up; return n->up; }
inline void __lift(__node* n) {     // in the place of its parent
    __node *q = n->up, *top = q->up;
    if (q->left == n) { q->left = n->right; if (n->right) n->right->up = q; n->right = q; }
    else { q->right = n->left; if (n->left) n->left->up = q; n->left = q; }
    q->up = n; n->up = top;
    if (top->left == q) top->left = n; else top->right = n;
}
template <class V> struct __tree_node : __node { V v; template <class... A> explicit __tree_node(A&&... a) : __node(), v(std::forward<A>(a)...) {} };

inline namespace __gpucc {
template <class V, class T> class __tree_iterator {     // T: V or const V
public:
    __node* n;
    typedef ptrdiff_t difference_type;
    typedef V value_type;
    typedef T* pointer;
    typedef T& reference;
    typedef bidirectional_iterator_tag iterator_category;
    __tree_iterator() : n(nullptr) {}
    explicit __tree_iterator(__node* m) : n(m) {}
    operator __tree_iterator<V, const V>() const { return __tree_iterator<V, const V>(n); }
    T& operator*() const { return ((__tree_node<V>*)n)->v; }
    T* operator->() const { return &((__tree_node<V>*)n)->v; }
    __tree_iterator& operator++() { n = __next(n); return *this; }
    __tree_iterator operator++(int) { __tree_iterator r = *this; n = __next(n); return r; }
    __tree_iterator& operator--() { n = __prev(n); return *this; }
    __tree_iterator operator--(int) { __tree_iterator r = *this; n = __prev(n); return r; }
};
template <class V, class T, class U> bool operator==(const __tree_iterator<V, T>& a, const __tree_iterator<V, U>& b) { return a.n == b.n; }
template <class V, class T, class U> bool operator!=(const __tree_iterator<V, T>& a, const __tree_iterator<V, U>& b) { return a.n != b.n; }

struct __first_of { template <class P> const auto& operator()(const P& p) const { return p.first; } };
struct __itself { template <class P> const P& operator()(const P& p) const { return p; } };

// Many: equal keys are allowed. Fixed: the elements cannot be changed through an iterator.
template <class K, class V, class Get, class Less, bool Many, bool Fixed> class __tree {
    typedef __tree_node<V> node;
    __node   top;
    size_t   n;
    unsigned seed;
    Less     less;
    static const K& key(const __node* m) { return Get()(((const node*)m)->v); }
    void start() { top.left = top.right = top.up = nullptr; top.rank = ~0u; n = 0; seed = 2463534242u; }
    static void end_of(__node* m) { while (m) { end_of(m->right); __node* l = m->left; delete (node*)m; m = l; } }
    static __node* copy_of(const __node* m, __node* up) {
        if (!m) return nullptr;
        node* c = new node(((const node*)m)->v);
        c->rank = m->rank; c->up = up;
        c->left = copy_of(m->left, c);
        c->right = copy_of(m->right, c);
        return c;
    }
    void take(__tree& o) { top.left = o.top.left; if (top.left) top.left->up = &top; n = o.n; seed = o.seed; less = o.less; o.start(); }
    // Where a new key goes: a node, and which side of it. False if the key is there already, then `up` is its node.
    bool place(const K& k, __node*& up, bool& left) {
        __node *m = top.left, *below = nullptr;     // below: the last one that is not greater
        up = &top; left = true;
        while (m) { up = m; left = less(k, key(m)); if (!left) below = m; m = left ? m->left : m->right; }
        if (!Many && below && !less(key(below), k)) { up = below; return false; }
        return true;
    }
    __node* hang(node* m, __node* up, bool left) {
        seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5;
        m->rank = seed >> 1; m->left = m->right = nullptr; m->up = up;
        if (left) up->left = m; else up->right = m;
        while (m->up != &top && m->up->rank < m->rank) __lift(m);
        n++;
        return m;
    }
public:
    typedef K key_type;
    typedef V value_type;
    typedef size_t size_type;
    typedef ptrdiff_t difference_type;
    typedef Less key_compare;
    typedef V& reference;
    typedef const V& const_reference;
    typedef __tree_iterator<V, const V> const_iterator;
    typedef __tree_iterator<V, typename conditional<Fixed, const V, V>::type> iterator;
    typedef std::reverse_iterator<iterator> reverse_iterator;
    typedef std::reverse_iterator<const_iterator> const_reverse_iterator;
    __tree() : less() { start(); }
    explicit __tree(const Less& l) : less(l) { start(); }
    __tree(const __tree& o) : less(o.less) { start(); top.left = copy_of(o.top.left, &top); n = o.n; seed = o.seed; }
    __tree(__tree&& o) noexcept : less(o.less) { take(o); }
    ~__tree() { end_of(top.left); }
    __tree& operator=(const __tree& o) { if (this != &o) { __tree t(o); clear(); take(t); } return *this; }
    __tree& operator=(__tree&& o) noexcept { if (this != &o) { clear(); take(o); } return *this; }
    void swap(__tree& o) noexcept { __tree t(std::move(o)); o = std::move(*this); *this = std::move(t); }
    void clear() noexcept { end_of(top.left); start(); }
    size_t size() const noexcept { return n; }
    bool empty() const noexcept { return n == 0; }
    iterator begin() noexcept { return iterator(__first(&top)); }
    iterator end() noexcept { return iterator(&top); }
    const_iterator begin() const noexcept { return const_iterator(__first((__node*)&top)); }
    const_iterator end() const noexcept { return const_iterator((__node*)&top); }
    const_iterator cbegin() const noexcept { return begin(); }
    const_iterator cend() const noexcept { return end(); }
    reverse_iterator rbegin() { return reverse_iterator(end()); }
    reverse_iterator rend() { return reverse_iterator(begin()); }
    const_reverse_iterator rbegin() const { return const_reverse_iterator(end()); }
    const_reverse_iterator rend() const { return const_reverse_iterator(begin()); }
    __node* __lower(const K& k) const { __node *m = top.left, *r = (__node*)&top; while (m) if (less(key(m), k)) m = m->right; else { r = m; m = m->left; } return r; }
    __node* __upper(const K& k) const { __node *m = top.left, *r = (__node*)&top; while (m) if (less(k, key(m))) { r = m; m = m->left; } else m = m->right; return r; }
    __node* __find(const K& k) const { __node* m = __lower(k); return m == &top || less(k, key(m)) ? (__node*)&top : m; }
    iterator lower_bound(const K& k) { return iterator(__lower(k)); }
    iterator upper_bound(const K& k) { return iterator(__upper(k)); }
    iterator find(const K& k) { return iterator(__find(k)); }
    const_iterator lower_bound(const K& k) const { return const_iterator(__lower(k)); }
    const_iterator upper_bound(const K& k) const { return const_iterator(__upper(k)); }
    const_iterator find(const K& k) const { return const_iterator(__find(k)); }
    pair<iterator, iterator> equal_range(const K& k) { return pair<iterator, iterator>(lower_bound(k), upper_bound(k)); }
    pair<const_iterator, const_iterator> equal_range(const K& k) const { return pair<const_iterator, const_iterator>(lower_bound(k), upper_bound(k)); }
    size_t count(const K& k) const { if (!Many) return __find(k) != &top; size_t c = 0; for (__node *m = __lower(k), *e = __upper(k); m != e; m = __next(m)) c++; return c; }
    template <class... A> pair<iterator, bool> __emplace(A&&... a) {
        node* m = new node(std::forward<A>(a)...);
        __node* up; bool left;
        if (!place(key(m), up, left)) { delete m; return pair<iterator, bool>(iterator(up), false); }
        return pair<iterator, bool>(iterator(hang(m, up, left)), true);
    }
    template <class W> pair<iterator, bool> __insert(const K& k, W&& v) {     // k is the key of v
        __node* up; bool left;
        if (!place(k, up, left)) return pair<iterator, bool>(iterator(up), false);
        return pair<iterator, bool>(iterator(hang(new node(std::forward<W>(v)), up, left)), true);
    }
    template <class... A> pair<iterator, bool> __with_key(const K& k, A&&... a) {     // makes something only if the key is new
        __node* up; bool left;
        if (!place(k, up, left)) return pair<iterator, bool>(iterator(up), false);
        return pair<iterator, bool>(iterator(hang(new node(std::forward<A>(a)...), up, left)), true);
    }
    iterator erase(const_iterator i) {
        __node *m = i.n, *after = __next(m);
        while (m->left || m->right) __lift(!m->right || (m->left && m->left->rank > m->right->rank) ? m->left : m->right);
        if (m->up->left == m) m->up->left = nullptr; else m->up->right = nullptr;
        delete (node*)m;
        n--;
        return iterator(after);
    }
    iterator erase(const_iterator b, const_iterator e) { while (b != e) b = erase(b); return iterator(e.n); }
    size_t erase(const K& k) { const size_t was = n; __node *m = __lower(k), *e = __upper(k); while (m != e) { __node* q = __next(m); erase(const_iterator(m)); m = q; } return was - n; }
};
template <class K, class V, class G, class L, bool M, bool F> bool operator==(const __tree<K, V, G, L, M, F>& a, const __tree<K, V, G, L, M, F>& b) { if (a.size() != b.size()) return false; for (auto i = a.begin(), j = b.begin(); i != a.end(); ++i, ++j) if (!(*i == *j)) return false; return true; }
template <class K, class V, class G, class L, bool M, bool F> bool operator!=(const __tree<K, V, G, L, M, F>& a, const __tree<K, V, G, L, M, F>& b) { return !(a == b); }
}
}
#endif
