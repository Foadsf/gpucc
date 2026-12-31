// ERROR: syntax
struct node { int key; struct node *left, *right; };
static struct node .*insert(struct node *n, int key)
{
}
int main(void) { return insert(0, 1) != 0; }
