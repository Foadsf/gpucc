// ERROR: an array is larger than 2 GB
int a[1 << 30];
int main(void) { return sizeof a != 4294967296; }
