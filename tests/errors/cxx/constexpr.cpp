// ERROR: a function that is not constexpr is called for the value of 'value'
int g();
constexpr int value = g();
