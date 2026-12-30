// ERROR: an exception cannot be caught by an rvalue reference
int f(); int g() { try { return f(); } catch (int&& x) { return x; } }
