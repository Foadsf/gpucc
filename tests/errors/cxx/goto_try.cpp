// ERROR: this jumps into a 'try' block: 'in'
int f(); int g(int x) { if (x) goto in; try { in: return f(); } catch (int) { return 1; } }
