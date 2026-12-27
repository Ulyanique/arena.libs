/* Minimal C smoke test: compiler, linker, libc, libm. */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(void) {
    const char *lang = "C";
    char buf[64];
    snprintf(buf, sizeof buf, "%s works", lang);
    double s = 0.0;
    for (int i = 1; i <= 100; ++i) s += sqrt((double)i);
    if (strlen(buf) == 0 || s <= 0.0) {
        fprintf(stderr, "unexpected result\n");
        return 1;
    }
    printf("%s, __STDC_VERSION__=%ld, sum(sqrt 1..100)=%.2f\n",
           buf, (long)__STDC_VERSION__, s);
    return 0;
}
