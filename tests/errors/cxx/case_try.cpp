// ERROR: this jumps into a 'try' block
int f(); int g(int x) { switch (x) { case 0: try { case 1: return f(); } catch (int) { } } return 1; }
