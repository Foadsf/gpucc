// ERROR: the left side of an assignment is not a variable
int f(int a, int b, int c)
{
    return a ? b : c = 1;
}
