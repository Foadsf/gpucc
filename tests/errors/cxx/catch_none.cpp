// ERROR: expected 'catch'
int f(); int g() { try { return f(); } return 1; }
