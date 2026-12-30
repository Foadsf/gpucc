// ERROR: this name is declared twice: 'e'
int f(); int g() { try { return f(); } catch (int e) { int e = 1; return e; } }
