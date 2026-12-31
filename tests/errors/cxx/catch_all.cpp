// ERROR: 'catch (...)' has to be the last one
int f(); int g() { try { return f(); } catch (...) { return 1; } catch (int) { return 2; } }
