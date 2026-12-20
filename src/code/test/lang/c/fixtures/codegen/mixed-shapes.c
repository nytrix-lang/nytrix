/*
 * File purpose: Regression fixture for mixed shapes in the codegen test group.
 */
#include <stdio.h>
struct P { int x; short y; };
struct P make(int a, int b) { struct P p; p.x = a; p.y = (short)b; return p; }
int sumP(struct P p) { int *q = &p.x; *q += 3; return p.x + (int)p.y; }
int loops(int n) {
  int s = 0;
  for (int i = 0; i < n; ++i) { if (i == 3) continue; s += i * 3; }
  int j = 0;
  while (j < n) { ++j; if (j > 7) break; s += 1; }
  switch (n % 3) { case 0: s += 2; break; case 1: s -= 1; break; default: s += 5; }
  return s;
}
int array_sum(int a) {
  int arr[5];
  for (int i = 0; i < 5; ++i) arr[i] = i * a;
  int s = 0;
  for (int i = 0; i < 5; ++i) s += arr[i];
  return s;
}
int main(void) {
  int A = 17, B = 23;
  double D = A * 1.25 + B * 0.5;
  double E = D / 2.0;
  float F = (float)(D * 0.5f);
  int I = (int)(E * 4.0);
  struct P p = make(A + 1, B - 2);
  printf("%d %d %.4f %.4f %.4f %d %d %d\n", sumP(p), loops(A % 9), D, E,
         (double)F, I, array_sum(B), A < B);
  return 0;
}
