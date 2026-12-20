/*
 * File purpose: Regression fixture for omit fp defs in the codegen test group.
 */
int callee(int);
int calls(int x) { return callee(x); }
int loop(int n) { int s = 0; for (int i = 0; i < n; ++i) s += i; return s; }
int array(int x) { int a[4]; a[0] = x; return a[0]; }
int leaf(void) { return 4; }
int vol(void) { volatile int v = 3; v = v + 1; return v; }
